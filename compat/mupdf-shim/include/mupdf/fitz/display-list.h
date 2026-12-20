/*
 * Minimal display-list subset for AquaTeX.
 *
 * The Puma-native renderer rasterizes XDV pages directly to CoreGraphics and
 * never uses MuPDF display lists, but TeXpresso's generic engine interface
 * links against these entry points.  They allocate no-op objects so that
 * engine_render_page() links cleanly.
 */
#ifndef AQX_MUPDF_FITZ_DISPLAY_LIST_H
#define AQX_MUPDF_FITZ_DISPLAY_LIST_H

#include <mupdf/fitz.h>

typedef struct fz_display_list fz_display_list;

fz_display_list *fz_new_display_list(fz_context *ctx, fz_rect mediabox);
void fz_drop_display_list(fz_context *ctx, fz_display_list *list);
fz_device *fz_new_list_device(fz_context *ctx, fz_display_list *list);
void fz_close_device(fz_context *ctx, fz_device *dev);

#endif
