/*
 * Minimal MuPDF-compatible subset for AquaTeX's Puma native backend.
 *
 * Only the types and functions used by TeXpresso's src/dvi interpreter
 * (plus a CoreGraphics output device) are provided. This is not MuPDF;
 * it is an independent, small compatibility layer built on FreeType and
 * Mac OS X 10.1 CoreGraphics.
 */
#ifndef AQX_MUPDF_FITZ_H
#define AQX_MUPDF_FITZ_H

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <setjmp.h>

#define FZ_VERSION_MAJOR 1
#define FZ_VERSION_MINOR 24
#define FZ_VERSION_PATCH 0

#ifndef NAN
#define NAN (0.0f/0.0f)
#endif
#ifndef INFINITY
#define INFINITY (1.0f/0.0f)
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct fz_context fz_context;
typedef struct fz_buffer fz_buffer;
typedef struct fz_stream fz_stream;
typedef struct fz_font fz_font;
typedef struct fz_path fz_path;
typedef struct fz_text fz_text;
typedef struct fz_device fz_device;
typedef struct fz_image fz_image;
typedef struct fz_colorspace fz_colorspace;

typedef struct fz_matrix
{
  float a, b, c, d, e, f;
} fz_matrix;

typedef struct fz_rect
{
  float x0, y0, x1, y1;
} fz_rect;

typedef struct fz_irect
{
  int x0, y0, x1, y1;
} fz_irect;

typedef struct fz_point
{
  float x, y;
} fz_point;

typedef struct fz_color_params
{
  unsigned char ri, bp, op, opm;
} fz_color_params;

typedef struct fz_stroke_state
{
  int start_cap, dash_cap, end_cap;
  int linejoin;
  float linewidth;
  float miterlimit;
  float dash_phase;
  int dash_len;
  float dash_list[32];
} fz_stroke_state;

/* Streams and buffers (fields are used directly by tex_dvi sources). */
struct fz_buffer
{
  unsigned char *data;
  size_t len;
  size_t cap;
  int refs;
};

/* Public buffer/stream API. */
fz_buffer *fz_new_buffer(fz_context *ctx, size_t capacity);
void fz_drop_buffer(fz_context *ctx, fz_buffer *buf);
void fz_append_byte(fz_context *ctx, fz_buffer *buf, int byte);
void fz_resize_buffer(fz_context *ctx, fz_buffer *buf, size_t size);
void fz_trim_buffer(fz_context *ctx, fz_buffer *buf);
fz_stream *fz_open_file(fz_context *ctx, const char *filename);
fz_stream *fz_open_leecher(fz_context *ctx, fz_stream *stream, fz_buffer *buf);
void fz_drop_stream(fz_context *ctx, fz_stream *stm);
size_t fz_read(fz_context *ctx, fz_stream *stm, unsigned char *data, size_t len);
fz_buffer *fz_read_all(fz_context *ctx, fz_stream *stm, size_t initial);
size_t fz_skip(fz_context *ctx, fz_stream *stm, size_t len);

/* Memory, errors, logging. */
void *fz_malloc(fz_context *ctx, size_t size);
void *fz_calloc(fz_context *ctx, size_t count, size_t size);
void *fz_realloc(fz_context *ctx, void *ptr, size_t size);
void fz_free(fz_context *ctx, void *ptr);
char *fz_strdup(fz_context *ctx, const char *s);
void fz_warn(fz_context *ctx, const char *fmt, ...);
void fz_throw(fz_context *ctx, int code, const char *fmt, ...);
void fz_rethrow(fz_context *ctx);
const char *fz_caught_message(fz_context *ctx);
fz_context *fz_new_context(void);
void fz_drop_context(fz_context *ctx);

#define fz_malloc_struct(CTX, TYPE) ((TYPE *)fz_calloc((CTX), 1, sizeof(TYPE)))
#define fz_malloc_struct_array(CTX, N, TYPE) \
  ((TYPE *)fz_calloc((CTX), (size_t)(N), sizeof(TYPE)))
#define fz_malloc_array(CTX, N, TYPE) \
  ((TYPE *)fz_malloc((CTX), (size_t)(N) * sizeof(TYPE)))

#define fz_var(x)

/*
 * Error handling macros.  fz_try_push pushes a jmp_buf on the context and
 * returns it; setjmp is executed in the macro so the caller's stack frame
 * remains valid for longjmp.
 */
typedef struct fz_try_frame fz_try_frame;
void *fz_try_push(fz_context *ctx);
int fz_try_always(fz_context *ctx);
int fz_try_catch(fz_context *ctx);

#define fz_try(ctx) \
  if (setjmp(*(jmp_buf *)fz_try_push(ctx)) != 0) {} else
#define fz_always(ctx) \
  if (fz_try_always(ctx))
#define fz_catch(ctx) \
  if (fz_try_catch(ctx))

/* Geometry. */
extern const fz_matrix fz_identity;
extern const fz_rect fz_infinite_rect;
extern const fz_rect fz_empty_rect;
extern const fz_stroke_state fz_default_stroke_state;
extern const fz_color_params fz_default_color_params;

fz_matrix fz_concat(fz_matrix one, fz_matrix two);
fz_matrix fz_pre_scale(fz_matrix m, float sx, float sy);
fz_matrix fz_pre_translate(fz_matrix m, float tx, float ty);
fz_matrix fz_pre_rotate(fz_matrix m, float degrees);
fz_matrix fz_rotate(float degrees);
fz_matrix fz_scale(float sx, float sy);
fz_matrix fz_translate(float tx, float ty);
int fz_is_empty_rect(fz_rect r);
fz_rect fz_intersect_rect(fz_rect a, fz_rect b);

/* Ensure geometry.h also works when included directly. */
#define AQX_FITZ_BODY_DEFINED 1

/* Colorspace: only DeviceRGB is needed. */
fz_colorspace *fz_device_rgb(fz_context *ctx);

/* Paths. */
fz_path *fz_new_path(fz_context *ctx);
void fz_drop_path(fz_context *ctx, fz_path *path);
void fz_moveto(fz_context *ctx, fz_path *path, float x, float y);
void fz_lineto(fz_context *ctx, fz_path *path, float x, float y);
void fz_curveto(fz_context *ctx, fz_path *path,
                float x1, float y1, float x2, float y2, float x3, float y3);
void fz_closepath(fz_context *ctx, fz_path *path);
void fz_rectto(fz_context *ctx, fz_path *path, float x0, float y0, float x1, float y1);

/* Fonts (FreeType backed). */
fz_font *fz_new_font_from_buffer(fz_context *ctx, const char *name,
                                 fz_buffer *buf, int index, int use_glyph_bbox);
fz_font *fz_keep_font(fz_context *ctx, fz_font *font);
void fz_drop_font(fz_context *ctx, fz_font *font);
void *fz_font_ft_face(fz_context *ctx, fz_font *font);
int fz_encode_character(fz_context *ctx, fz_font *font, int unicode);
int fz_encode_character_by_glyph_name(fz_context *ctx, fz_font *font,
                                      const char *name);

/* Text and graphics device. */
fz_text *fz_new_text(fz_context *ctx);
void fz_drop_text(fz_context *ctx, fz_text *text);

#define FZ_BIDI_LTR 0
#define FZ_BIDI_RTL 1
#define FZ_LANG_UNSET 0

void fz_show_glyph(fz_context *ctx, fz_text *text, fz_font *font,
                   fz_matrix trm, int glyph, int unicode, int wmode,
                   int bidi, int lang, int extra);

#define FZ_LINECAP_BUTT 0
#define FZ_LINECAP_ROUND 1
#define FZ_LINECAP_SQUARE 2
#define FZ_LINEJOIN_MITER 0
#define FZ_LINEJOIN_ROUND 1
#define FZ_LINEJOIN_BEVEL 2

void fz_set_aa_level(fz_context *ctx, int level);
void fz_fill_path(fz_context *ctx, fz_device *dev, fz_path *path,
                  int even_odd, fz_matrix ctm, fz_colorspace *cs,
                  const float color[3], float alpha, fz_color_params params);
void fz_stroke_path(fz_context *ctx, fz_device *dev, fz_path *path,
                    const fz_stroke_state *stroke, fz_matrix ctm,
                    fz_colorspace *cs, const float color[3], float alpha,
                    fz_color_params params);
void fz_clip_path(fz_context *ctx, fz_device *dev, fz_path *path,
                  int even_odd, fz_matrix ctm, fz_rect scissor);
void fz_pop_clip(fz_context *ctx, fz_device *dev);
void fz_fill_text(fz_context *ctx, fz_device *dev, fz_text *text,
                  fz_matrix ctm, fz_colorspace *cs, const float color[3],
                  float alpha, fz_color_params params);
void fz_stroke_text(fz_context *ctx, fz_device *dev, fz_text *text,
                    const fz_stroke_state *stroke, fz_matrix ctm,
                    fz_colorspace *cs, const float color[3], float alpha,
                    fz_color_params params);

struct fz_image
{
  int w, h;
  void *cg_image; /* CGImageRef when loaded */
};

fz_image *fz_new_image_from_file(fz_context *ctx, const char *filename);
void fz_drop_image(fz_context *ctx, fz_image *image);
void fz_fill_image(fz_context *ctx, fz_device *dev, fz_image *image,
                   fz_matrix ctm, float alpha, fz_color_params params);

/* Additional MuPDF APIs used by TeXpresso's headless engine driver. */
void fz_append_data(fz_context *ctx, fz_buffer *buf, const void *data, size_t len);
fz_buffer *fz_keep_buffer(fz_context *ctx, fz_buffer *buf);
fz_buffer *fz_new_buffer_from_copied_data(fz_context *ctx,
                                          const unsigned char *data, size_t len);
fz_buffer *fz_read_file(fz_context *ctx, const char *filename);
int fz_is_point_inside_irect(int x, int y, fz_irect r);
fz_rect fz_make_rect(float x0, float y0, float x1, float y1);

#ifndef fz_maxi
#define fz_maxi(a, b) ((a) > (b) ? (a) : (b))
#endif
#ifndef fz_mini
#define fz_mini(a, b) ((a) < (b) ? (a) : (b))
#endif

/* Device lifetime and CoreGraphics bridge. */
fz_device *fz_new_cg_device(fz_context *ctx, void *cg_context);
fz_device *fz_new_bbox_device(fz_context *ctx, float *bbox);
fz_device *fz_keep_device(fz_context *ctx, fz_device *dev);
void fz_drop_device(fz_context *ctx, fz_device *dev);

#ifdef __cplusplus
}
#endif

#endif /* AQX_MUPDF_FITZ_H */
