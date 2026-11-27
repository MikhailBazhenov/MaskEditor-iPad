#ifndef MaskPNG_h
#define MaskPNG_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint32_t width;
    uint32_t height;
    uint8_t color_type; /* PNG 0=Gray, 2=RGB, 4=Gray+Alpha, 6=RGBA */
    uint8_t channels;   /* 1, 3, 2 or 4; 8-bit only */
    uint8_t *pixels;    /* Original, unmodified 8-bit channel values, top-to-bottom */
} MaskPNGImage;

/* Allocates out->pixels. Call mask_png_free(out->pixels). */
bool mask_png_decode(const uint8_t *data, size_t length,
                      MaskPNGImage *out, char **error_message);

/* Allocates *out_data. Call mask_png_free(*out_data). */
bool mask_png_encode(const MaskPNGImage *image, uint8_t **out_data,
                      size_t *out_length, char **error_message);

void mask_png_free(void *pointer);

#endif
