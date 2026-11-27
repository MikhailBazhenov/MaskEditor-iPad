/*
 * Minimal lossless PNG 8-bit pixel decoder/encoder for segmentation masks.
 * Supported PNG color types: Gray, RGB, Gray+Alpha and RGBA, noninterlaced.
 * Decoding retains original channel bytes (unlike color-managed UI image paths).
 * Uses Apple's system libz; no third-party libraries are bundled.
 * Every unmodified pixel retains exactly the same channel values on re-encode.
 */
#include "MaskPNG.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <limits.h>
#include <zlib.h>

#define MAX_PIXELS 45000000u
#define MAX_PNG_BYTES (256u * 1024u * 1024u)

static void report_error(char **err, const char *msg) {
    if (err && !*err) {
        size_t n = strlen(msg) + 1;
        *err = (char *)malloc(n);
        if (*err) memcpy(*err, msg, n);
    }
}
void mask_png_free(void *p) { free(p); }
static uint32_t be32(const uint8_t *p) {
    return ((uint32_t)p[0]<<24)|((uint32_t)p[1]<<16)|((uint32_t)p[2]<<8)|p[3];
}
static void put32(uint8_t *p, uint32_t v) {
    p[0]=(uint8_t)(v>>24); p[1]=(uint8_t)(v>>16);
    p[2]=(uint8_t)(v>>8); p[3]=(uint8_t)v;
}
static uint8_t count_channels(uint8_t type) {
    switch (type) {case 0:return 1;case 2:return 3;case 4:return 2;case 6:return 4;default:return 0;}
}
static int paeth(int a, int b, int c) {
    int p=a+b-c, pa=abs(p-a), pb=abs(p-b), pc=abs(p-c);
    return (pa<=pb && pa<=pc)?a:(pb<=pc?b:c);
}

bool mask_png_decode(const uint8_t *bytes, size_t length,
                      MaskPNGImage *out, char **error_message) {
    if (error_message) *error_message=NULL;
    if (!out) {report_error(error_message,"Invalid output pointer");return false;}
    memset(out,0,sizeof(*out));
    const uint8_t signature[]={137,80,78,71,13,10,26,10};
    if (!bytes || length<33 || memcmp(bytes,signature,8)!=0) {
        report_error(error_message,"Not a PNG file");return false;
    }
    size_t pos=8, compressed_len=0, compressed_cap=0;
    uint8_t *compressed=NULL; bool seen_ihdr=false,seen_iend=false;
    uint32_t width=0,height=0; uint8_t type=0,channels=0;
    while (pos+12<=length) {
        uint32_t chunk_len=be32(bytes+pos); pos+=4;
        if ((size_t)chunk_len>length-pos-8) {report_error(error_message,"Corrupted PNG chunk length");goto fail;}
        const uint8_t *tag=bytes+pos; pos+=4;
        const uint8_t *payload=bytes+pos; pos+=chunk_len;
        uint32_t expected_crc=be32(bytes+pos); pos+=4;
        uLong crc=crc32(0,Z_NULL,0);
        crc=crc32(crc,tag,4); crc=crc32(crc,payload,chunk_len);
        if ((uint32_t)crc!=expected_crc) {report_error(error_message,"PNG checksum mismatch");goto fail;}
        if (memcmp(tag,"IHDR",4)==0) {
            if (seen_ihdr || chunk_len!=13) {report_error(error_message,"Bad IHDR");goto fail;}
            seen_ihdr=true; width=be32(payload);height=be32(payload+4);
            type=payload[9];channels=count_channels(type);
            if (!width||!height||!channels||payload[8]!=8||payload[10]!=0||payload[11]!=0||payload[12]!=0) {
                report_error(error_message,"Only 8-bit, noninterlaced Gray/RGB/Gray+Alpha/RGBA PNGs are supported");goto fail;
            }
            if ((uint64_t)width*height>MAX_PIXELS) {
                report_error(error_message,"PNG exceeds 45 million pixels");goto fail;
            }
        } else if (memcmp(tag,"IDAT",4)==0) {
            if (!seen_ihdr || (size_t)chunk_len>MAX_PNG_BYTES-compressed_len) {
                report_error(error_message,"Invalid or oversized PNG image data");goto fail;
            }
            size_t needed=compressed_len+chunk_len;
            if (needed>compressed_cap) {
                size_t cap=needed+needed/4+4096;
                if (cap>MAX_PNG_BYTES) cap=MAX_PNG_BYTES;
                uint8_t *next=(uint8_t *)realloc(compressed,cap);
                if(!next){report_error(error_message,"Out of memory");goto fail;}
                compressed=next;compressed_cap=cap;
            }
            memcpy(compressed+compressed_len,payload,chunk_len);
            compressed_len=needed;
        } else if (memcmp(tag,"IEND",4)==0) {seen_iend=true;break;}
        /* Ignore ancillary chunks; no color transformation is applied. */
    }
    if (!seen_ihdr || !seen_iend || !compressed_len) {
        report_error(error_message,"PNG is missing IHDR, IDAT or IEND");goto fail;
    }
    size_t stride=(size_t)width*channels;
    size_t raw_size=(stride+1)*(size_t)height;
    size_t pixel_size=stride*(size_t)height;
    if (raw_size>ULONG_MAX || compressed_len>ULONG_MAX) {
        report_error(error_message,"Image is too large for zlib");goto fail;
    }
    uint8_t *raw=(uint8_t *)malloc(raw_size);
    uint8_t *pix=(uint8_t *)malloc(pixel_size);
    if(!raw||!pix){free(raw);free(pix);report_error(error_message,"Out of memory");goto fail;}
    uLongf inflated=(uLongf)raw_size;
    int status=uncompress(raw,&inflated,compressed,(uLong)compressed_len);
    free(compressed);compressed=NULL;
    if(status!=Z_OK || (size_t)inflated!=raw_size) {
        free(raw);free(pix);report_error(error_message,"Cannot decompress PNG scanlines");return false;
    }
    for(uint32_t y=0;y<height;y++) {
        uint8_t filter=raw[y*(stride+1)];
        if(filter>4){free(raw);free(pix);report_error(error_message,"Invalid PNG scanline filter");return false;}
        uint8_t *dst=pix+(size_t)y*stride;
        const uint8_t *src=raw+(size_t)y*(stride+1)+1;
        const uint8_t *prev=y?pix+((size_t)y-1)*stride:NULL;
        for(size_t x=0;x<stride;x++) {
            int a=x>=channels?dst[x-channels]:0;
            int b=prev?prev[x]:0;
            int c=prev&&x>=channels?prev[x-channels]:0;
            int prediction=filter==1?a:filter==2?b:filter==3?(a+b)/2:filter==4?paeth(a,b,c):0;
            dst[x]=(uint8_t)(src[x]+prediction);
        }
    }
    free(raw);
    out->width=width;out->height=height;out->color_type=type;
    out->channels=channels;out->pixels=pix;
    return true;
fail:
    free(compressed);return false;
}

static bool write_chunk(uint8_t *dest,size_t capacity,size_t *position,
                        const char type[4],const uint8_t *src,uint32_t length) {
    if (capacity-*position<(size_t)length+12) return false;
    uint8_t *out=dest+*position;
    put32(out,length); memcpy(out+4,type,4);
    if(length) memcpy(out+8,src,length);
    uLong crc=crc32(0,Z_NULL,0);
    crc=crc32(crc,(const Bytef *)(out+4),(uInt)length+4);
    put32(out+8+length,(uint32_t)crc);
    *position+=(size_t)length+12;return true;
}

bool mask_png_encode(const MaskPNGImage *image, uint8_t **out_data,
                      size_t *out_length, char **error_message) {
    if(error_message)*error_message=NULL;
    if(out_data)*out_data=NULL;
    if(out_length)*out_length=0;
    if(!image||!out_data||!out_length||!image->pixels||!image->width||!image->height||
       image->channels!=count_channels(image->color_type)||
       (uint64_t)image->width*image->height>MAX_PIXELS) {
        report_error(error_message,"Invalid PNG image");return false;
    }
    size_t stride=(size_t)image->width*image->channels;
    size_t raw_size=(stride+1)*(size_t)image->height;
    if(raw_size>ULONG_MAX){report_error(error_message,"Image too large");return false;}
    uint8_t *raw=(uint8_t *)malloc(raw_size);
    if(!raw){report_error(error_message,"Out of memory");return false;}
    for(uint32_t y=0;y<image->height;y++) {
        size_t row=(size_t)y*(stride+1);
        raw[row]=0;memcpy(raw+row+1,image->pixels+(size_t)y*stride,stride);
    }
    uLongf max_compressed=compressBound((uLong)raw_size);
    uint8_t *compressed=(uint8_t *)malloc((size_t)max_compressed);
    if(!compressed){free(raw);report_error(error_message,"Out of memory");return false;}
    int zresult=compress2(compressed,&max_compressed,raw,(uLong)raw_size,Z_BEST_SPEED);
    free(raw);
    if(zresult!=Z_OK || max_compressed>UINT32_MAX){
        free(compressed);report_error(error_message,"Cannot compress PNG");return false;
    }
    size_t total=8+25+12+(size_t)max_compressed+12;
    uint8_t *encoded=(uint8_t *)malloc(total);
    if(!encoded){free(compressed);report_error(error_message,"Out of memory");return false;}
    const uint8_t signature[]={137,80,78,71,13,10,26,10};
    memcpy(encoded,signature,8);size_t p=8;
    uint8_t ihdr[13]={0};
    put32(ihdr,image->width);put32(ihdr+4,image->height);
    ihdr[8]=8;ihdr[9]=image->color_type;
    bool success=write_chunk(encoded,total,&p,"IHDR",ihdr,13) &&
        write_chunk(encoded,total,&p,"IDAT",compressed,(uint32_t)max_compressed) &&
        write_chunk(encoded,total,&p,"IEND",NULL,0);
    free(compressed);
    if(!success) {free(encoded);report_error(error_message,"Cannot assemble PNG");return false;}
    *out_data=encoded;*out_length=p;return true;
}
