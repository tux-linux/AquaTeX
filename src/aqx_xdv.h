/*
 * aqx_xdv.h -- reusable Puma-native XDV renderer API.
 *
 * The implementation uses AquaTeX's minimal MuPDF compatibility layer,
 * FreeType and CoreGraphics.  The header is C89-clean so the Cocoa shell
 * (compiled with Puma's stock GCC 2.95 Objective-C compiler) can include it.
 */
#ifndef AQX_XDV_H
#define AQX_XDV_H

#include <stddef.h>

typedef struct aqx_xdv aqx_xdv;

typedef struct
{
  int width;
  int height;
  unsigned char *pixels; /* 4 bytes per pixel: R, G, B, X; top row first */
} aqx_page_bitmap;

/* Open an in-memory XDV document.  texmf_root is the TeX data tree root
   (for example ~/Development/aqx/texmf).  Returns NULL on failure. */
aqx_xdv *aqx_xdv_open(const unsigned char *xdv, size_t len,
                      const char *texmf_root);

/* Set the stroke width added to glyph outlines for subsequent renders
   (0 = plain fill, typical emphasis 0.2-0.5).  Values >= 0 override the
   original TeXpresso fork's TEXT_THICKNESS environment variable; a negative
   value restores the environment-variable fallback. */
void aqx_xdv_set_text_thickness(float thickness);
/* Replace the document bytes while keeping the renderer context and cached
   fonts/resources alive.  Returns 1 on success. */
int aqx_xdv_reopen(aqx_xdv *doc, const unsigned char *xdv, size_t len);
void aqx_xdv_close(aqx_xdv *doc);

int aqx_xdv_page_count(aqx_xdv *doc);

/* page is zero-based. Dimensions are in TeX points at 72 dpi. */
int aqx_xdv_page_size(aqx_xdv *doc, int page, float *width, float *height,
                      int *landscape);

/* Render a page to an RGBX bitmap. zoom is pixels per point (1.0 = 72 dpi).
   On success returns 1 and fills bmp; the caller frees it with
   aqx_page_bitmap_free. Returns 0 on failure. */
int aqx_xdv_render_page(aqx_xdv *doc, int page, float zoom,
                        aqx_page_bitmap *bmp);

/* Render a rectangular region of a page.  Coordinates are in page points,
   with (0,0) at the top-left corner.  The bitmap is rasterized at exactly
   `zoom` pixels per point, so drawing it 1:1 gives sharp text even when the
   page is zoomed in and only a crop is visible. */
/* Bounding box of drawn content on a page, in page points.  Returns 0 if
   the page is empty.  Coordinates use the same system as SyncTeX / page
   points accepted by aqx_xdv_render_page_region. */
int aqx_xdv_page_content_bbox(aqx_xdv *doc, int page,
                              float *x0, float *y0, float *x1, float *y1);

int aqx_xdv_render_page_region(aqx_xdv *doc, int page, float zoom,
                               float x0, float y0, float x1, float y1,
                               aqx_page_bitmap *bmp);
void aqx_page_bitmap_free(aqx_page_bitmap *bmp);

#endif /* AQX_XDV_H */
