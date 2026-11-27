#include "../MaskEditor/Sources/MaskPNG.h"
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>

static uint8_t *load(const char *path,size_t *n) {
    FILE *f=fopen(path,"rb");if(!f)return NULL;
    fseek(f,0,SEEK_END);long size=ftell(f);rewind(f);
    if(size<0){fclose(f);return NULL;}
    uint8_t *s=malloc((size_t)size);if(!s){fclose(f);return NULL;}
    if(fread(s,1,(size_t)size,f)!=(size_t)size){free(s);fclose(f);return NULL;}
    fclose(f);*n=(size_t)size;return s;
}
int main(int argc,char **argv) {
    if(argc<3){fprintf(stderr,"Usage: %s original.png output.png\n",argv[0]);return 2;}
    size_t n=0;uint8_t *bytes=load(argv[1],&n);
    if(!bytes)return 3;
    MaskPNGImage png={0};char *error=NULL;
    if(!mask_png_decode(bytes,n,&png,&error)){fprintf(stderr,"Decode: %s\n",error?error:"unknown");return 4;}
    uint8_t *encoded=NULL;size_t len=0;
    if(!mask_png_encode(&png,&encoded,&len,&error)){fprintf(stderr,"Encode: %s\n",error?error:"unknown");return 5;}
    MaskPNGImage roundtrip={0};
    if(!mask_png_decode(encoded,len,&roundtrip,&error)){fprintf(stderr,"Roundtrip: %s\n",error?error:"unknown");return 6;}
    size_t pixel_bytes=(size_t)png.width*png.height*png.channels;
    if(png.width!=roundtrip.width || png.height!=roundtrip.height ||
       png.color_type!=roundtrip.color_type || png.channels!=roundtrip.channels ||
       memcmp(png.pixels,roundtrip.pixels,pixel_bytes)!=0){
        fprintf(stderr,"Pixel mismatch after roundtrip\n");return 7;
    }
    FILE *f=fopen(argv[2],"wb");if(!f)return 8;
    fwrite(encoded,1,len,f);fclose(f);
    printf("PASS %ux%u type=%u pixels=%zu\n",png.width,png.height,png.color_type,pixel_bytes);
    mask_png_free(bytes);mask_png_free(png.pixels);mask_png_free(roundtrip.pixels);mask_png_free(encoded);mask_png_free(error);
    return 0;
}
