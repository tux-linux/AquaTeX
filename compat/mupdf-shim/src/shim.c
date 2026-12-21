/*
 * AquaTeX minimal MuPDF compatibility layer: memory/errors, streams,
 * buffers, geometry, FreeType-backed fonts, and a CoreGraphics device.
 */
#include <mupdf/fitz.h>
#include <mupdf/fitz/display-list.h>
#include <mupdf/pdf.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <setjmp.h>
#include <math.h>

#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_OUTLINE_H

#include <CoreGraphics/CGContext.h>
#include <CoreFoundation/CFBase.h>

typedef struct
{
  jmp_buf buf;
  int failed;
  char message[256];
} aqx_try_frame;

struct fz_context
{
  aqx_try_frame try_stack[64];
  int try_depth;
  char caught[256];
  int aa_level;
};

const fz_matrix fz_identity = {1, 0, 0, 1, 0, 0};
const fz_rect fz_infinite_rect = {-1e9f, -1e9f, 1e9f, 1e9f};
const fz_rect fz_empty_rect = {0, 0, 0, 0};
const fz_stroke_state fz_default_stroke_state = {
  0, 0, 0, 0, 1.0f, 10.0f, 0.0f, 0, {0}
};
const fz_color_params fz_default_color_params = {1, 1, 1, 0};

/* ---------- context and error handling ---------- */

fz_context *fz_new_context(void)
{
  fz_context *ctx = (fz_context *)calloc(1, sizeof(fz_context));
  if (!ctx) { fprintf(stderr, "aquatex: out of memory\n"); abort(); }
  ctx->aa_level = 8;
  return ctx;
}

void fz_drop_context(fz_context *ctx)
{
  if (ctx) free(ctx);
}

void *fz_malloc(fz_context *ctx, size_t size)
{
  void *p;
  (void)ctx;
  if (size == 0) size = 1;
  p = malloc(size);
  if (!p) { fprintf(stderr, "aquatex: out of memory\n"); abort(); }
  return p;
}

void *fz_calloc(fz_context *ctx, size_t count, size_t size)
{
  void *p;
  (void)ctx;
  if (count == 0) count = 1;
  if (size == 0) size = 1;
  p = calloc(count, size);
  if (!p) { fprintf(stderr, "aquatex: out of memory\n"); abort(); }
  return p;
}

void *fz_realloc(fz_context *ctx, void *ptr, size_t size)
{
  void *p;
  (void)ctx;
  if (size == 0) size = 1;
  p = realloc(ptr, size);
  if (!p) { fprintf(stderr, "aquatex: out of memory\n"); abort(); }
  return p;
}

void fz_free(fz_context *ctx, void *ptr)
{
  (void)ctx;
  free(ptr);
}

char *fz_strdup(fz_context *ctx, const char *s)
{
  size_t n;
  char *p;
  (void)ctx;
  if (!s) s = "";
  n = strlen(s) + 1;
  p = (char *)malloc(n);
  if (!p) { fprintf(stderr, "aquatex: out of memory\n"); abort(); }
  memcpy(p, s, n);
  return p;
}

void *fz_try_push(fz_context *ctx)
{
  if (!ctx) { fprintf(stderr, "fz_try: null context\n"); abort(); }
  if (ctx->try_depth >= 64)
  {
    fprintf(stderr, "fz_try: exception stack overflow\n");
    abort();
  }
  ctx->try_stack[ctx->try_depth].failed = 0;
  ctx->try_stack[ctx->try_depth].message[0] = 0;
  return (void *)&ctx->try_stack[ctx->try_depth++];
}

int fz_try_always(fz_context *ctx)
{
  (void)ctx;
  return 1;
}

int fz_try_catch(fz_context *ctx)
{
  aqx_try_frame *f;
  int failed;
  if (!ctx || ctx->try_depth <= 0)
  {
    fprintf(stderr, "fz_catch: no matching try\n");
    return 0;
  }
  f = &ctx->try_stack[--ctx->try_depth];
  failed = f->failed;
  if (failed)
  {
    strncpy(ctx->caught, f->message, sizeof(ctx->caught) - 1);
    ctx->caught[sizeof(ctx->caught) - 1] = 0;
  }
  return failed;
}

void fz_throw(fz_context *ctx, int code, const char *fmt, ...)
{
  char buf[256];
  va_list ap;
  aqx_try_frame *f;
  (void)code;

  va_start(ap, fmt);
  vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);

  if (!ctx || ctx->try_depth <= 0)
  {
    fprintf(stderr, "aquatex: fatal error: %s\n", buf);
    abort();
  }
  f = &ctx->try_stack[ctx->try_depth - 1];
  f->failed = 1;
  strncpy(f->message, buf, sizeof(f->message) - 1);
  f->message[sizeof(f->message) - 1] = 0;
  longjmp(f->buf, 1);
}

void fz_rethrow(fz_context *ctx)
{
  char msg[256];
  if (!ctx || !ctx->caught[0])
    fz_throw(ctx, 0, "rethrow without caught error");
  strncpy(msg, ctx->caught, sizeof(msg) - 1);
  msg[sizeof(msg) - 1] = 0;
  fz_throw(ctx, 0, "%s", msg);
}

const char *fz_caught_message(fz_context *ctx)
{
  if (ctx && ctx->caught[0])
    return ctx->caught;
  return "";
}

void fz_warn(fz_context *ctx, const char *fmt, ...)
{
  va_list ap;
  char buf[512];
  (void)ctx;
  va_start(ap, fmt);
  vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  fprintf(stderr, "warning: %s\n", buf);
}

/* ---------- geometry ---------- */

fz_matrix fz_concat(fz_matrix one, fz_matrix two)
{
  fz_matrix r;
  r.a = one.a * two.a + one.b * two.c;
  r.b = one.a * two.b + one.b * two.d;
  r.c = one.c * two.a + one.d * two.c;
  r.d = one.c * two.b + one.d * two.d;
  r.e = one.e * two.a + one.f * two.c + two.e;
  r.f = one.e * two.b + one.f * two.d + two.f;
  return r;
}

fz_matrix fz_pre_scale(fz_matrix m, float sx, float sy)
{
  m.a *= sx;
  m.b *= sx;
  m.c *= sy;
  m.d *= sy;
  return m;
}

fz_matrix fz_pre_translate(fz_matrix m, float tx, float ty)
{
  m.e += tx * m.a + ty * m.c;
  m.f += tx * m.b + ty * m.d;
  return m;
}

fz_matrix fz_rotate(float degrees)
{
  float s = (float)sin((double)degrees * 3.14159265358979323846 / 180.0);
  float c = (float)cos((double)degrees * 3.14159265358979323846 / 180.0);
  fz_matrix m;
  m.a = c;  m.b = s;
  m.c = -s; m.d = c;
  m.e = 0;  m.f = 0;
  return m;
}

fz_matrix fz_pre_rotate(fz_matrix m, float degrees)
{
  return fz_concat(fz_rotate(degrees), m);
}

fz_matrix fz_scale(float sx, float sy)
{
  fz_matrix m;
  m.a = sx; m.b = 0;
  m.c = 0;  m.d = sy;
  m.e = 0;  m.f = 0;
  return m;
}

fz_matrix fz_translate(float tx, float ty)
{
  fz_matrix m;
  m.a = 1; m.b = 0;
  m.c = 0; m.d = 1;
  m.e = tx; m.f = ty;
  return m;
}

fz_matrix fz_flip_vertically(fz_matrix ctm)
{
  ctm.b = -ctm.b;
  ctm.d = -ctm.d;
  ctm.f = ctm.f;
  return ctm;
}

int fz_is_empty_rect(fz_rect r)
{
  return r.x0 >= r.x1 || r.y0 >= r.y1;
}

fz_rect fz_intersect_rect(fz_rect a, fz_rect b)
{
  fz_rect r;
  r.x0 = a.x0 > b.x0 ? a.x0 : b.x0;
  r.y0 = a.y0 > b.y0 ? a.y0 : b.y0;
  r.x1 = a.x1 < b.x1 ? a.x1 : b.x1;
  r.y1 = a.y1 < b.y1 ? a.y1 : b.y1;
  return r;
}

/* ---------- buffer ---------- */

fz_buffer *fz_new_buffer(fz_context *ctx, size_t capacity)
{
  fz_buffer *b = (fz_buffer *)fz_calloc(ctx, 1, sizeof(fz_buffer));
  if (capacity < 16) capacity = 16;
  b->data = (unsigned char *)fz_malloc(ctx, capacity + 1);
  b->data[0] = 0;
  b->cap = capacity;
  b->len = 0;
  b->refs = 1;
  return b;
}

void fz_drop_buffer(fz_context *ctx, fz_buffer *buf)
{
  if (!buf) return;
  if (--buf->refs > 0) return;
  fz_free(ctx, buf->data);
  fz_free(ctx, buf);
}

static void buffer_grow(fz_context *ctx, fz_buffer *buf, size_t need)
{
  size_t cap = buf->cap ? buf->cap : 16;
  while (cap < need) cap = cap * 2;
  if (cap > buf->cap)
  {
    buf->data = (unsigned char *)fz_realloc(ctx, buf->data, cap + 1);
    buf->cap = cap;
  }
}

void fz_append_byte(fz_context *ctx, fz_buffer *buf, int byte)
{
  buffer_grow(ctx, buf, buf->len + 2);
  buf->data[buf->len++] = (unsigned char)byte;
  buf->data[buf->len] = 0;
}

void fz_resize_buffer(fz_context *ctx, fz_buffer *buf, size_t size)
{
  buffer_grow(ctx, buf, size + 1);
  if (size > buf->len)
    memset(buf->data + buf->len, 0, size - buf->len);
  buf->len = size;
  buf->data[size] = 0;
}

void fz_trim_buffer(fz_context *ctx, fz_buffer *buf)
{
  if (buf->len < buf->cap)
  {
    buf->data = (unsigned char *)fz_realloc(ctx, buf->data, buf->len + 1);
    buf->cap = buf->len;
    if (buf->cap > 0)
      buf->data[buf->cap] = 0;
  }
}

fz_buffer *fz_keep_buffer(fz_context *ctx, fz_buffer *buf)
{
  (void)ctx;
  if (buf) buf->refs++;
  return buf;
}

void fz_append_data(fz_context *ctx, fz_buffer *buf, const void *data, size_t len)
{
  if (!buf || !data || len == 0) return;
  buffer_grow(ctx, buf, buf->len + len + 1);
  memcpy(buf->data + buf->len, data, len);
  buf->len += len;
  buf->data[buf->len] = 0;
}

fz_buffer *fz_new_buffer_from_copied_data(fz_context *ctx,
                                          const unsigned char *data,
                                          size_t len)
{
  fz_buffer *buf = fz_new_buffer(ctx, len + 1);
  if (data && len > 0)
  {
    memcpy(buf->data, data, len);
    buf->len = len;
    buf->data[len] = 0;
  }
  return buf;
}

fz_buffer *fz_read_file(fz_context *ctx, const char *filename)
{
  fz_stream *stm = fz_open_file(ctx, filename);
  fz_buffer *buf;
  if (!stm)
    fz_throw(ctx, 0, "cannot open file: %s", filename);
  buf = fz_read_all(ctx, stm, 4096);
  fz_drop_stream(ctx, stm);
  return buf;
}

/* ---------- streams ---------- */

enum { STREAM_FILE, STREAM_LEECH };

struct fz_stream
{
  int kind;
  FILE *file;
  fz_stream *source;
  fz_buffer *buffer;
};

fz_stream *fz_open_file(fz_context *ctx, const char *filename)
{
  FILE *f = fopen(filename, "rb");
  fz_stream *stm;
  if (!f) return NULL;
  stm = (fz_stream *)fz_calloc(ctx, 1, sizeof(fz_stream));
  stm->kind = STREAM_FILE;
  stm->file = f;
  return stm;
}

fz_stream *fz_open_leecher(fz_context *ctx, fz_stream *stream, fz_buffer *buf)
{
  fz_stream *stm = (fz_stream *)fz_calloc(ctx, 1, sizeof(fz_stream));
  stm->kind = STREAM_LEECH;
  stm->source = stream;
  stm->buffer = buf;
  return stm;
}

void fz_drop_stream(fz_context *ctx, fz_stream *stm)
{
  if (!stm) return;
  if (stm->kind == STREAM_FILE && stm->file)
    fclose(stm->file);
  fz_free(ctx, stm);
}

static int stream_next(fz_context *ctx, fz_stream *stm)
{
  int c;
  if (stm->kind == STREAM_FILE)
    return fgetc(stm->file);
  c = stream_next(ctx, stm->source);
  if (c != EOF)
    fz_append_byte(ctx, stm->buffer, c);
  return c;
}

size_t fz_read(fz_context *ctx, fz_stream *stm, unsigned char *data, size_t len)
{
  size_t n = 0;
  while (n < len)
  {
    int c = stream_next(ctx, stm);
    if (c == EOF) break;
    data[n++] = (unsigned char)c;
  }
  return n;
}

fz_buffer *fz_read_all(fz_context *ctx, fz_stream *stm, size_t initial)
{
  fz_buffer *buf = fz_new_buffer(ctx, initial);
  for (;;)
  {
    int c = stream_next(ctx, stm);
    if (c == EOF) break;
    fz_append_byte(ctx, buf, c);
  }
  return buf;
}

size_t fz_skip(fz_context *ctx, fz_stream *stm, size_t len)
{
  size_t n = 0;
  while (n < len)
  {
    int c = stream_next(ctx, stm);
    if (c == EOF) break;
    n++;
  }
  return n;
}

fz_rect fz_make_rect(float x0, float y0, float x1, float y1)
{
  fz_rect r;
  r.x0 = x0;
  r.y0 = y0;
  r.x1 = x1;
  r.y1 = y1;
  return r;
}

int fz_is_point_inside_irect(int x, int y, fz_irect r)
{
  return x >= r.x0 && x < r.x1 && y >= r.y0 && y < r.y1;
}

/* ---------- paths ---------- */

enum path_op { PATH_MOVE, PATH_LINE, PATH_CURVE, PATH_CLOSE };

typedef struct
{
  int op;
  float x1, y1, x2, y2, x3, y3;
} path_item;

struct fz_path
{
  path_item *items;
  int len, cap;
  int refs;
};

fz_path *fz_new_path(fz_context *ctx)
{
  fz_path *p = (fz_path *)fz_calloc(ctx, 1, sizeof(fz_path));
  p->refs = 1;
  return p;
}

void fz_drop_path(fz_context *ctx, fz_path *path)
{
  if (!path) return;
  if (--path->refs > 0) return;
  fz_free(ctx, path->items);
  fz_free(ctx, path);
}

static path_item *path_alloc(fz_context *ctx, fz_path *p)
{
  path_item *it;
  if (p->len == p->cap)
  {
    int cap = p->cap ? p->cap * 2 : 32;
    p->items = (path_item *)fz_realloc(ctx, p->items,
                                       (size_t)cap * sizeof(path_item));
    p->cap = cap;
  }
  it = &p->items[p->len++];
  memset(it, 0, sizeof(*it));
  return it;
}

void fz_moveto(fz_context *ctx, fz_path *path, float x, float y)
{
  path_item *it = path_alloc(ctx, path);
  it->op = PATH_MOVE; it->x1 = x; it->y1 = y;
}

void fz_lineto(fz_context *ctx, fz_path *path, float x, float y)
{
  path_item *it = path_alloc(ctx, path);
  it->op = PATH_LINE; it->x1 = x; it->y1 = y;
}

void fz_curveto(fz_context *ctx, fz_path *path,
                float x1, float y1, float x2, float y2, float x3, float y3)
{
  path_item *it = path_alloc(ctx, path);
  it->op = PATH_CURVE;
  it->x1 = x1; it->y1 = y1;
  it->x2 = x2; it->y2 = y2;
  it->x3 = x3; it->y3 = y3;
}

void fz_closepath(fz_context *ctx, fz_path *path)
{
  path_item *it = path_alloc(ctx, path);
  it->op = PATH_CLOSE;
}

void fz_rectto(fz_context *ctx, fz_path *path, float x0, float y0, float x1, float y1)
{
  fz_moveto(ctx, path, x0, y0);
  fz_lineto(ctx, path, x1, y0);
  fz_lineto(ctx, path, x1, y1);
  fz_lineto(ctx, path, x0, y1);
  fz_closepath(ctx, path);
}

/* ---------- fonts ---------- */

static FT_Library aqx_ft_library;

typedef struct
{
  unsigned char op; /* 0 = move, 1 = line, 2 = cubic curve */
  float p[6];
} glyph_cmd;

typedef struct glyph_outline
{
  int gid;
  int count, cap;
  glyph_cmd *cmds;
  struct glyph_outline *next;
} glyph_outline;

#define AQX_GLYPH_BUCKETS 128

struct fz_font
{
  int refs;
  unsigned char *data;
  size_t len;
  FT_Face face;
  int em;
  glyph_outline *glyph_cache[AQX_GLYPH_BUCKETS];
};

static FT_Library get_ft_library(fz_context *ctx)
{
  if (!aqx_ft_library)
  {
    if (FT_Init_FreeType(&aqx_ft_library) != 0)
      fz_throw(ctx, 0, "FreeType initialization failed");
  }
  return aqx_ft_library;
}

fz_font *fz_new_font_from_buffer(fz_context *ctx, const char *name,
                                 fz_buffer *buf, int index, int use_glyph_bbox)
{
  fz_font *font;
  FT_Face face = NULL;
  FT_Error err;
  (void)name;
  (void)use_glyph_bbox;

  if (!buf || buf->len == 0)
    fz_throw(ctx, 0, "empty font buffer");

  font = (fz_font *)fz_calloc(ctx, 1, sizeof(fz_font));
  font->refs = 1;
  font->len = buf->len;
  font->data = (unsigned char *)fz_malloc(ctx, buf->len);
  memcpy(font->data, buf->data, buf->len);

  err = FT_New_Memory_Face(get_ft_library(ctx), font->data,
                           (FT_Long)font->len, (FT_Long)index, &face);
  if (err != 0)
  {
    fz_free(ctx, font->data);
    fz_free(ctx, font);
    fz_throw(ctx, 0, "FreeType cannot load font (error %d)", (int)err);
  }
  font->face = face;
  font->em = face->units_per_EM ? (int)face->units_per_EM : 1000;
  return font;
}

fz_font *fz_keep_font(fz_context *ctx, fz_font *font)
{
  (void)ctx;
  if (font) font->refs++;
  return font;
}

void fz_drop_font(fz_context *ctx, fz_font *font)
{
  int b;
  if (!font) return;
  if (--font->refs > 0) return;
  for (b = 0; b < AQX_GLYPH_BUCKETS; ++b)
  {
    glyph_outline *g = font->glyph_cache[b];
    while (g)
    {
      glyph_outline *next = g->next;
      free(g->cmds);
      free(g);
      g = next;
    }
  }
  if (font->face)
    FT_Done_Face(font->face);
  fz_free(ctx, font->data);
  fz_free(ctx, font);
}

void *fz_font_ft_face(fz_context *ctx, fz_font *font)
{
  (void)ctx;
  return font ? (void *)font->face : NULL;
}

int fz_encode_character(fz_context *ctx, fz_font *font, int unicode)
{
  (void)ctx;
  if (!font || !font->face) return 0;
  return (int)FT_Get_Char_Index(font->face, (FT_ULong)unicode);
}

int fz_encode_character_by_glyph_name(fz_context *ctx, fz_font *font,
                                      const char *name)
{
  (void)ctx;
  if (!font || !font->face || !name) return 0;
  return (int)FT_Get_Name_Index(font->face, (FT_String *)name);
}

/* ---------- text ---------- */

typedef struct
{
  fz_font *font;
  fz_matrix trm;
  int gid;
} glyph_item;

struct fz_text
{
  glyph_item *glyphs;
  int len, cap;
  int refs;
};

fz_text *fz_new_text(fz_context *ctx)
{
  fz_text *t = (fz_text *)fz_calloc(ctx, 1, sizeof(fz_text));
  t->refs = 1;
  return t;
}

void fz_drop_text(fz_context *ctx, fz_text *text)
{
  int i;
  if (!text) return;
  if (--text->refs > 0) return;
  for (i = 0; i < text->len; ++i)
    fz_drop_font(ctx, text->glyphs[i].font);
  fz_free(ctx, text->glyphs);
  fz_free(ctx, text);
}

void fz_show_glyph(fz_context *ctx, fz_text *text, fz_font *font,
                   fz_matrix trm, int glyph, int unicode, int wmode,
                   int bidi, int lang, int extra)
{
  glyph_item *g;
  (void)unicode; (void)wmode; (void)bidi; (void)lang; (void)extra;
  if (text->len == text->cap)
  {
    int cap = text->cap ? text->cap * 2 : 32;
    text->glyphs = (glyph_item *)fz_realloc(ctx, text->glyphs,
                                            (size_t)cap * sizeof(glyph_item));
    text->cap = cap;
  }
  g = &text->glyphs[text->len++];
  g->font = fz_keep_font(ctx, font);
  g->trm = trm;
  g->gid = glyph;
}

/* ---------- CoreGraphics device ---------- */

struct fz_device
{
  int refs;
  CGContextRef cg;
  float *bbox; /* optional content-bounds sink (cg == NULL) */
};

fz_colorspace *fz_device_rgb(fz_context *ctx)
{
  (void)ctx;
  return (fz_colorspace *)1;
}

void fz_set_aa_level(fz_context *ctx, int level)
{
  if (ctx) ctx->aa_level = level;
}

fz_device *fz_new_cg_device(fz_context *ctx, void *cg_context)
{
  fz_device *dev = (fz_device *)fz_calloc(ctx, 1, sizeof(fz_device));
  dev->refs = 1;
  dev->cg = (CGContextRef)cg_context;
  return dev;
}

fz_device *fz_new_bbox_device(fz_context *ctx, float *bbox)
{
  fz_device *dev = (fz_device *)fz_calloc(ctx, 1, sizeof(fz_device));
  dev->refs = 1;
  dev->cg = NULL;
  dev->bbox = bbox;
  return dev;
}

static void bbox_add_point(float *bb, float x, float y)
{
  if (x < bb[0]) bb[0] = x;
  if (y < bb[1]) bb[1] = y;
  if (x > bb[2]) bb[2] = x;
  if (y > bb[3]) bb[3] = y;
}

static void bbox_add_path(float *bb, fz_path *path, fz_matrix m, float lw)
{
  int i;
  float sx, sy, ex, ey;
  for (i = 0; i < path->len; ++i)
  {
    path_item *it = &path->items[i];
    float x, y;
    if (it->op == PATH_CLOSE) continue;
    x = m.a * it->x1 + m.c * it->y1 + m.e;
    y = m.b * it->x1 + m.d * it->y1 + m.f;
    bbox_add_point(bb, x, y);
    if (it->op == PATH_CURVE)
    {
      x = m.a * it->x2 + m.c * it->y2 + m.e;
      y = m.b * it->x2 + m.d * it->y2 + m.f;
      bbox_add_point(bb, x, y);
      x = m.a * it->x3 + m.c * it->y3 + m.e;
      y = m.b * it->x3 + m.d * it->y3 + m.f;
      bbox_add_point(bb, x, y);
    }
  }
  if (lw > 0.0f)
  {
    sx = (float)sqrt((double)(m.a * m.a + m.b * m.b));
    sy = (float)sqrt((double)(m.c * m.c + m.d * m.d));
    ex = lw * 0.5f * (sx + sy);
    bbox_add_point(bb, bb[0] - ex, bb[1] - ex);
    bbox_add_point(bb, bb[2] + ex, bb[3] + ex);
  }
}

fz_device *fz_keep_device(fz_context *ctx, fz_device *dev)
{
  (void)ctx;
  if (dev) dev->refs++;
  return dev;
}

void fz_drop_device(fz_context *ctx, fz_device *dev)
{
  if (!dev) return;
  if (--dev->refs > 0) return;
  fz_free(ctx, dev);
}

static CGAffineTransform cg_affine(fz_matrix m)
{
  return CGAffineTransformMake(m.a, m.b, m.c, m.d, m.e, m.f);
}

static void cg_build_path(CGContextRef cg, fz_path *path)
{
  int i;
  CGContextBeginPath(cg);
  for (i = 0; i < path->len; ++i)
  {
    path_item *it = &path->items[i];
    switch (it->op)
    {
      case PATH_MOVE:
        CGContextMoveToPoint(cg, it->x1, it->y1);
        break;
      case PATH_LINE:
        CGContextAddLineToPoint(cg, it->x1, it->y1);
        break;
      case PATH_CURVE:
        CGContextAddCurveToPoint(cg, it->x1, it->y1, it->x2, it->y2,
                                 it->x3, it->y3);
        break;
      case PATH_CLOSE:
        CGContextClosePath(cg);
        break;
    }
  }
}

static void cg_set_fill_color(CGContextRef cg, const float color[3], float alpha)
{
  CGContextSetRGBFillColor(cg, color[0], color[1], color[2], alpha);
}

static void cg_set_stroke_color(CGContextRef cg, const float color[3], float alpha)
{
  CGContextSetRGBStrokeColor(cg, color[0], color[1], color[2], alpha);
}

static void cg_set_stroke_state(CGContextRef cg, const fz_stroke_state *st)
{
  CGLineCap cap = (CGLineCap)st->start_cap;
  CGLineJoin join = (CGLineJoin)st->linejoin;
  if ((int)cap < 0 || (int)cap > 2) cap = kCGLineCapButt;
  if ((int)join < 0 || (int)join > 2) join = kCGLineJoinMiter;
  CGContextSetLineWidth(cg, st->linewidth);
  CGContextSetLineCap(cg, cap);
  CGContextSetLineJoin(cg, join);
  CGContextSetMiterLimit(cg, st->miterlimit > 0 ? st->miterlimit : 10.0f);
  if (st->dash_len > 0)
    CGContextSetLineDash(cg, st->dash_phase, st->dash_list,
                         (size_t)st->dash_len);
  else
    CGContextSetLineDash(cg, 0, NULL, 0);
}

void fz_fill_path(fz_context *ctx, fz_device *dev, fz_path *path,
                  int even_odd, fz_matrix ctm, fz_colorspace *cs,
                  const float color[3], float alpha, fz_color_params params)
{
  CGContextRef cg;
  (void)ctx; (void)cs; (void)params;
  if (!dev || !path || path->len == 0) return;
  if (!dev->cg)
  {
    if (dev->bbox) bbox_add_path(dev->bbox, path, ctm, 0.0f);
    return;
  }
  cg = dev->cg;
  CGContextSaveGState(cg);
  CGContextConcatCTM(cg, cg_affine(ctm));
  cg_set_fill_color(cg, color, alpha);
  cg_build_path(cg, path);
  if (even_odd) CGContextEOFillPath(cg);
  else CGContextFillPath(cg);
  CGContextRestoreGState(cg);
}

void fz_stroke_path(fz_context *ctx, fz_device *dev, fz_path *path,
                    const fz_stroke_state *stroke, fz_matrix ctm,
                    fz_colorspace *cs, const float color[3], float alpha,
                    fz_color_params params)
{
  CGContextRef cg;
  (void)ctx; (void)cs; (void)params;
  if (!dev || !path || path->len == 0 || !stroke) return;
  if (stroke->linewidth <= 0.0f) return;
  if (!dev->cg)
  {
    if (dev->bbox) bbox_add_path(dev->bbox, path, ctm, stroke->linewidth);
    return;
  }
  cg = dev->cg;
  CGContextSaveGState(cg);
  CGContextConcatCTM(cg, cg_affine(ctm));
  cg_set_stroke_color(cg, color, alpha);
  cg_set_stroke_state(cg, stroke);
  cg_build_path(cg, path);
  CGContextStrokePath(cg);
  CGContextRestoreGState(cg);
}

void fz_clip_path(fz_context *ctx, fz_device *dev, fz_path *path,
                  int even_odd, fz_matrix ctm, fz_rect scissor)
{
  CGContextRef cg;
  (void)ctx; (void)scissor;
  if (!dev || !dev->cg || !path) return;
  cg = dev->cg;
  CGContextSaveGState(cg);
  CGContextConcatCTM(cg, cg_affine(ctm));
  cg_build_path(cg, path);
  if (even_odd) CGContextEOClip(cg);
  else CGContextClip(cg);
}

void fz_pop_clip(fz_context *ctx, fz_device *dev)
{
  (void)ctx;
  if (!dev || !dev->cg) return;
  CGContextRestoreGState(dev->cg);
}

typedef struct
{
  glyph_outline *out;
  float scale;
  float curx, cury;
  int has_cur;
  int oom;
} outline_ctx;

static int outline_emit(outline_ctx *o, unsigned char op,
                        float x0, float y0, float x1, float y1,
                        float x2, float y2)
{
  glyph_outline *out = o->out;
  glyph_cmd *c;
  if (o->oom) return 1;
  if (out->count == out->cap)
  {
    int cap = out->cap ? out->cap * 2 : 16;
    glyph_cmd *nc = (glyph_cmd *)realloc(out->cmds,
                                         (size_t)cap * sizeof(glyph_cmd));
    if (!nc)
    {
      o->oom = 1;
      return 1;
    }
    out->cmds = nc;
    out->cap = cap;
  }
  c = &out->cmds[out->count++];
  c->op = op;
  c->p[0] = x0; c->p[1] = y0;
  c->p[2] = x1; c->p[3] = y1;
  c->p[4] = x2; c->p[5] = y2;
  return 0;
}

static int outline_move_to(const FT_Vector *to, void *user)
{
  outline_ctx *o = (outline_ctx *)user;
  float x = (float)to->x * o->scale;
  float y = (float)to->y * o->scale;
  o->curx = x; o->cury = y; o->has_cur = 1;
  return outline_emit(o, 0, x, y, 0, 0, 0, 0);
}

static int outline_line_to(const FT_Vector *to, void *user)
{
  outline_ctx *o = (outline_ctx *)user;
  float x = (float)to->x * o->scale;
  float y = (float)to->y * o->scale;
  o->curx = x; o->cury = y; o->has_cur = 1;
  return outline_emit(o, 1, x, y, 0, 0, 0, 0);
}

static int outline_conic_to(const FT_Vector *control, const FT_Vector *to,
                            void *user)
{
  outline_ctx *o = (outline_ctx *)user;
  float cx = (float)control->x * o->scale;
  float cy = (float)control->y * o->scale;
  float tx = (float)to->x * o->scale;
  float ty = (float)to->y * o->scale;
  float x1 = o->curx + (cx - o->curx) * 2.0f / 3.0f;
  float y1 = o->cury + (cy - o->cury) * 2.0f / 3.0f;
  float x2 = tx + (cx - tx) * 2.0f / 3.0f;
  float y2 = ty + (cy - ty) * 2.0f / 3.0f;
  o->curx = tx; o->cury = ty; o->has_cur = 1;
  return outline_emit(o, 2, x1, y1, x2, y2, tx, ty);
}

static int outline_cubic_to(const FT_Vector *c1, const FT_Vector *c2,
                            const FT_Vector *to, void *user)
{
  outline_ctx *o = (outline_ctx *)user;
  float x1 = (float)c1->x * o->scale;
  float y1 = (float)c1->y * o->scale;
  float x2 = (float)c2->x * o->scale;
  float y2 = (float)c2->y * o->scale;
  float tx = (float)to->x * o->scale;
  float ty = (float)to->y * o->scale;
  o->curx = tx; o->cury = ty; o->has_cur = 1;
  return outline_emit(o, 2, x1, y1, x2, y2, tx, ty);
}

static glyph_outline *get_glyph_outline(fz_font *font, int gid)
{
  FT_Face face;
  FT_Outline_Funcs funcs;
  outline_ctx o;
  glyph_outline *entry;
  unsigned int bucket;
  FT_Error err;

  if (!font || !font->face) return NULL;
  bucket = ((unsigned int)gid) & (AQX_GLYPH_BUCKETS - 1);
  for (entry = font->glyph_cache[bucket]; entry; entry = entry->next)
    if (entry->gid == gid)
      return entry;
  entry = (glyph_outline *)calloc(1, sizeof(*entry));
  if (!entry) return NULL;
  entry->gid = gid;
  entry->next = font->glyph_cache[bucket];
  font->glyph_cache[bucket] = entry;

  face = font->face;
  err = FT_Load_Glyph(face, (FT_UInt)gid,
                      FT_LOAD_NO_SCALE | FT_LOAD_NO_HINTING |
                      FT_LOAD_NO_BITMAP);
  if (err != 0 || face->glyph->format != FT_GLYPH_FORMAT_OUTLINE ||
      face->glyph->outline.n_contours <= 0 ||
      face->glyph->outline.n_points <= 0)
    return entry;

  funcs.move_to = outline_move_to;
  funcs.line_to = outline_line_to;
  funcs.conic_to = outline_conic_to;
  funcs.cubic_to = outline_cubic_to;
  funcs.shift = 0;
  funcs.delta = 0;
  o.out = entry;
  o.scale = 1.0f / (float)font->em;
  o.curx = 0; o.cury = 0; o.has_cur = 0;
  o.oom = 0;
  FT_Outline_Decompose(&face->glyph->outline, &funcs, &o);
  if (o.oom)
  {
    free(entry->cmds);
    entry->cmds = NULL;
    entry->count = 0;
    entry->cap = 0;
  }
  return entry;
}

static void cg_draw_text(CGContextRef cg, fz_text *text, fz_matrix ctm,
                         const float color[3], float alpha,
                         int stroke_mode, const fz_stroke_state *stroke)
{
  int i, any = 0;
  if (!text || text->len <= 0) return;
  if (stroke_mode)
  {
    cg_set_stroke_color(cg, color, alpha);
    cg_set_stroke_state(cg, stroke);
  }
  else
    cg_set_fill_color(cg, color, alpha);
  CGContextBeginPath(cg);
  for (i = 0; i < text->len; ++i)
  {
    glyph_item *g = &text->glyphs[i];
    fz_matrix m = fz_concat(g->trm, ctm);
    glyph_outline *out = get_glyph_outline(g->font, g->gid);
    int k;
    if (!out || out->count <= 0) continue;
    for (k = 0; k < out->count; ++k)
    {
      glyph_cmd *cmd = &out->cmds[k];
      if (cmd->op == 2)
      {
        float x1 = m.a * cmd->p[0] + m.c * cmd->p[1] + m.e;
        float y1 = m.b * cmd->p[0] + m.d * cmd->p[1] + m.f;
        float x2 = m.a * cmd->p[2] + m.c * cmd->p[3] + m.e;
        float y2 = m.b * cmd->p[2] + m.d * cmd->p[3] + m.f;
        float x3 = m.a * cmd->p[4] + m.c * cmd->p[5] + m.e;
        float y3 = m.b * cmd->p[4] + m.d * cmd->p[5] + m.f;
        CGContextAddCurveToPoint(cg, x1, y1, x2, y2, x3, y3);
      }
      else
      {
        float x = m.a * cmd->p[0] + m.c * cmd->p[1] + m.e;
        float y = m.b * cmd->p[0] + m.d * cmd->p[1] + m.f;
        if (cmd->op == 0)
          CGContextMoveToPoint(cg, x, y);
        else
          CGContextAddLineToPoint(cg, x, y);
      }
    }
    any = 1;
  }
  if (any)
  {
    if (stroke_mode)
      CGContextStrokePath(cg);
    else
      CGContextFillPath(cg);
  }
}

static void bbox_add_text(float *bb, fz_text *text, fz_matrix ctm,
                          float lw)
{
  int i;
  for (i = 0; i < text->len; ++i)
  {
    glyph_item *g = &text->glyphs[i];
    fz_matrix m = fz_concat(g->trm, ctm);
    glyph_outline *out = get_glyph_outline(g->font, g->gid);
    int k;
    if (!out) continue;
    for (k = 0; k < out->count; ++k)
    {
      glyph_cmd *cmd = &out->cmds[k];
      float x, y;
      if (cmd->op == 2)
      {
        x = m.a * cmd->p[0] + m.c * cmd->p[1] + m.e;
        y = m.b * cmd->p[0] + m.d * cmd->p[1] + m.f;
        bbox_add_point(bb, x, y);
        x = m.a * cmd->p[2] + m.c * cmd->p[3] + m.e;
        y = m.b * cmd->p[2] + m.d * cmd->p[3] + m.f;
        bbox_add_point(bb, x, y);
        x = m.a * cmd->p[4] + m.c * cmd->p[5] + m.e;
        y = m.b * cmd->p[4] + m.d * cmd->p[5] + m.f;
        bbox_add_point(bb, x, y);
      }
      else
      {
        x = m.a * cmd->p[0] + m.c * cmd->p[1] + m.e;
        y = m.b * cmd->p[0] + m.d * cmd->p[1] + m.f;
        bbox_add_point(bb, x, y);
      }
    }
  }
  if (lw > 0.0f)
  {
    float ex = lw * 0.5f;
    bbox_add_point(bb, bb[0] - ex, bb[1] - ex);
    bbox_add_point(bb, bb[2] + ex, bb[3] + ex);
  }
}

void fz_fill_text(fz_context *ctx, fz_device *dev, fz_text *text,
                  fz_matrix ctm, fz_colorspace *cs, const float color[3],
                  float alpha, fz_color_params params)
{
  (void)ctx; (void)cs; (void)params;
  if (!dev || !text) return;
  if (!dev->cg)
  {
    if (dev->bbox) bbox_add_text(dev->bbox, text, ctm, 0.0f);
    return;
  }
  cg_draw_text(dev->cg, text, ctm, color, alpha, 0, NULL);
}

void fz_stroke_text(fz_context *ctx, fz_device *dev, fz_text *text,
                    const fz_stroke_state *stroke, fz_matrix ctm,
                    fz_colorspace *cs, const float color[3], float alpha,
                    fz_color_params params)
{
  (void)ctx; (void)cs; (void)params;
  if (!dev || !text || !stroke) return;
  if (stroke->linewidth <= 0.0f) return;
  if (!dev->cg)
  {
    if (dev->bbox) bbox_add_text(dev->bbox, text, ctm, stroke->linewidth);
    return;
  }
  cg_draw_text(dev->cg, text, ctm, color, alpha, 1, stroke);
}

/* ---------- images (stub) ---------- */

fz_image *fz_new_image_from_file(fz_context *ctx, const char *filename)
{
  fz_throw(ctx, 0, "image loading not implemented (%s)", filename);
  return NULL;
}

void fz_drop_image(fz_context *ctx, fz_image *image)
{
  (void)ctx;
  if (!image) return;
  if (image->cg_image) CFRelease((CGImageRef)image->cg_image);
  fz_free(ctx, image);
}

void fz_fill_image(fz_context *ctx, fz_device *dev, fz_image *image,
                   fz_matrix ctm, float alpha, fz_color_params params)
{
  CGContextRef cg;
  (void)ctx; (void)params;
  if (!dev || !image || !image->cg_image) return;
  if (!dev->cg)
  {
    if (dev->bbox)
    {
      float xs[4] = {0.0f, 1.0f, 0.0f, 1.0f};
      float ys[4] = {0.0f, 0.0f, 1.0f, 1.0f};
      int k;
      for (k = 0; k < 4; ++k)
      {
        float x = ctm.a * xs[k] + ctm.c * ys[k] + ctm.e;
        float y = ctm.b * xs[k] + ctm.d * ys[k] + ctm.f;
        bbox_add_point(dev->bbox, x, y);
      }
    }
    return;
  }
  cg = dev->cg;
  CGContextSaveGState(cg);
  CGContextConcatCTM(cg, cg_affine(ctm));
  if (alpha < 1.0f) CGContextSetAlpha(cg, alpha);
  CGContextDrawImage(cg, CGRectMake(0, 0, 1, 1), (CGImageRef)image->cg_image);
  CGContextRestoreGState(cg);
}

/* ---------- display lists (no-op) ---------- */

struct fz_display_list
{
  int refs;
  fz_rect mediabox;
};

fz_display_list *fz_new_display_list(fz_context *ctx, fz_rect mediabox)
{
  fz_display_list *dl = (fz_display_list *)fz_calloc(ctx, 1, sizeof(fz_display_list));
  dl->refs = 1;
  dl->mediabox = mediabox;
  return dl;
}

void fz_drop_display_list(fz_context *ctx, fz_display_list *list)
{
  if (!list) return;
  if (--list->refs > 0) return;
  fz_free(ctx, list);
}

fz_device *fz_new_list_device(fz_context *ctx, fz_display_list *list)
{
  (void)list;
  return fz_new_cg_device(ctx, NULL);
}

void fz_close_device(fz_context *ctx, fz_device *dev)
{
  (void)ctx;
  (void)dev;
}

/* ---------- PDF stubs ---------- */

struct pdf_document { int unused; };
pdf_document *pdf_open_document_with_stream(fz_context *ctx, fz_stream *stm)
{
  (void)ctx; (void)stm;
  return NULL;
}
void pdf_drop_document(fz_context *ctx, pdf_document *doc)
{
  (void)ctx; (void)doc;
}
pdf_page *pdf_load_page(fz_context *ctx, pdf_document *doc, int number)
{
  (void)ctx; (void)doc; (void)number;
  return NULL;
}
void pdf_run_page(fz_context *ctx, pdf_page *page, fz_device *dev,
                  fz_matrix ctm, void *cookie)
{
  (void)ctx; (void)page; (void)dev; (void)ctm; (void)cookie;
}
pdf_obj *pdf_dict_get_inheritable(fz_context *ctx, pdf_obj *obj, int key)
{
  (void)ctx; (void)obj; (void)key;
  return NULL;
}
fz_rect pdf_to_rect(fz_context *ctx, pdf_obj *obj)
{
  (void)ctx; (void)obj;
  return fz_empty_rect;
}
