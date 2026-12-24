/*
 * aqx_xdv.c -- Puma-native XDV renderer backed by FreeType + CoreGraphics.
 *
 * Reuses TeXpresso's DVI interpreter and incdvi incremental parser through
 * AquaTeX's minimal MuPDF compatibility layer (compat/mupdf-shim).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <mupdf/fitz.h>
#include "AQXDebug.h"
#include "mydvi.h"
#include "incdvi.h"
#include "aqx_xdv.h"

#include <CoreGraphics/CGContext.h>
#include <CoreFoundation/CFBase.h>


/*
 * dvi_resmanager references TeXpresso's engine-side path providers even when
 * a custom open_file hook is used. They are unused here; provide stubs.
 */
const char *tectonic_get_file_path(const char *name)
{
  (void)name;
  return NULL;
}

const char *texlive_file_path(const char *name, FILE *record_dependency)
{
  (void)name;
  (void)record_dependency;
  return NULL;
}

typedef struct
{
  char root[1024];
  char user_root[1024];
} texmf_env;

struct aqx_xdv
{
  fz_context *ctx;
  fz_buffer *buf;
  incdvi_t *dvi;
};

static int has_suffix(const char *s, const char *suffix)
{
  size_t ls = strlen(s), lf = strlen(suffix);
  return ls >= lf && strcmp(s + ls - lf, suffix) == 0;
}

static int lookup_in_lsr(const char *root, const char *candidate,
                         char *out, size_t outsz)
{
  char path[1200];
  char line[2048];
  char dir[1024];
  FILE *f;

  snprintf(path, sizeof(path), "%s/ls-R", root);
  f = fopen(path, "rb");
  if (!f) return 0;
  dir[0] = 0;
  while (fgets(line, sizeof(line), f))
  {
    size_t n = strlen(line);
    while (n > 0 && (line[n - 1] == '\n' || line[n - 1] == '\r'))
      line[--n] = 0;
    if (n == 0) continue;
    if (line[n - 1] == ':')
    {
      line[n - 1] = 0;
      strncpy(dir, line, sizeof(dir) - 1);
      dir[sizeof(dir) - 1] = 0;
      continue;
    }
    if (strcmp(line, candidate) == 0)
    {
      if (dir[0] && strcmp(dir, ".") != 0)
        snprintf(out, outsz, "%s/%s/%s", root, dir, candidate);
      else
        snprintf(out, outsz, "%s/%s", root, candidate);
      fclose(f);
      return 1;
    }
  }
  fclose(f);
  return 0;
}

static fz_stream *open_texmf_root(fz_context *ctx, const char *root,
                                  const char *name, dvi_reskind kind)
{
  const char *exts[4];
  int next = 0, i;
  char candidate[1024];
  char full[1600];
  fz_stream *stm;

  if (!root || !*root) return NULL;
  exts[next++] = "";
  if (!strchr(name, '.'))
  {
    switch (kind)
    {
      case RES_TFM: exts[next++] = ".tfm"; break;
      case RES_VF:  exts[next++] = ".vf"; break;
      case RES_ENC: exts[next++] = ".enc"; break;
      case RES_MAP: exts[next++] = ".map"; break;
      case RES_FONT:
        exts[next++] = ".otf";
        exts[next++] = ".pfb";
        exts[next++] = ".ttf";
        break;
      default: break;
    }
  }
  for (i = 0; i < next; ++i)
  {
    snprintf(candidate, sizeof(candidate), "%s%s", name, exts[i]);
    if (lookup_in_lsr(root, candidate, full, sizeof(full)))
    {
      stm = fz_open_file(ctx, full);
      if (stm) return stm;
    }
    snprintf(full, sizeof(full), "%s/%s", root, candidate);
    stm = fz_open_file(ctx, full);
    if (stm) return stm;
  }
  return NULL;
}

static fz_stream *open_texmf(fz_context *ctx, const char *root,
                             const char *user_root,
                             dvi_reskind kind, const char *name)
{
  fz_stream *stm;
  if (name[0] == '/' || (name[0] == '.' && (name[1] == '/' || name[1] == '.')))
    return fz_open_file(ctx, name);
  if (user_root && *user_root)
  {
    stm = open_texmf_root(ctx, user_root, name, kind);
    if (stm) return stm;
  }
  return open_texmf_root(ctx, root, name, kind);
}
static fz_stream *texmf_open_hook(fz_context *ctx, void *env,
                                  dvi_reskind kind, const char *name)
{
  texmf_env *e = (texmf_env *)env;
  return open_texmf(ctx, e->root, e->user_root, kind, name);
}

static void texmf_free_hook(fz_context *ctx, void *env)
{
  (void)ctx;
  free(env);
}

dvi_reshooks aqx_texmf_hooks(const char *root)
{
  texmf_env *env = (texmf_env *)malloc(sizeof(texmf_env));
  dvi_reshooks hooks;
  if (!env) abort();
  strncpy(env->root, root && *root ? root : ".", sizeof(env->root) - 1);
  env->root[sizeof(env->root) - 1] = 0;
  env->user_root[0] = 0;
  {
    char ubuf[1024];
    const char *u = getenv("AQX_USER_TEXMF");
    if (!u || !*u)
    {
      const char *home = getenv("HOME");
      if (home && *home)
      {
        snprintf(ubuf, sizeof(ubuf),
                 "%s/Library/Application Support/AquaTeX/texmf", home);
        u = ubuf;
      }
    }
    if (u && *u)
    {
      strncpy(env->user_root, u, sizeof(env->user_root) - 1);
      env->user_root[sizeof(env->user_root) - 1] = 0;
    }
  }
  hooks.env = env;
  hooks.open_file = texmf_open_hook;
  hooks.free_env = texmf_free_hook;
  return hooks;
}

#define make_hooks aqx_texmf_hooks

void aqx_xdv_set_text_thickness(float thickness)
{
  dvi_set_text_thickness(thickness);
}

aqx_xdv *aqx_xdv_open(const unsigned char *xdv, size_t len,
                      const char *texmf_root)
{
  aqx_xdv *doc;
  size_t i;

  aqx_log("xdv open len=%lu root=%s", (unsigned long)len,
          (texmf_root ? texmf_root : ""));
  if (!xdv || len == 0) return NULL;
  doc = (aqx_xdv *)calloc(1, sizeof(aqx_xdv));
  if (!doc) return NULL;

  doc->ctx = fz_new_context();
  if (!doc->ctx) { free(doc); return NULL; }

  doc->buf = fz_new_buffer(doc->ctx, len);
  if (!doc->buf) { fz_drop_context(doc->ctx); free(doc); return NULL; }
  fz_resize_buffer(doc->ctx, doc->buf, len);
  for (i = 0; i < len; ++i)
    doc->buf->data[i] = xdv[i];

  doc->dvi = incdvi_new(doc->ctx, make_hooks(texmf_root));
  if (!doc->dvi)
  {
    fz_drop_buffer(doc->ctx, doc->buf);
    fz_drop_context(doc->ctx);
    free(doc);
    return NULL;
  }
  incdvi_update(doc->ctx, doc->dvi, doc->buf);
  return doc;
}

int aqx_xdv_reopen(aqx_xdv *doc, const unsigned char *xdv, size_t len)
{
  fz_buffer *nb;
  size_t i;

  aqx_log("xdv reopen len=%lu", (unsigned long)len);
  if (!doc || !doc->ctx || !doc->dvi || !xdv || len == 0) return 0;
  nb = fz_new_buffer(doc->ctx, len);
  if (!nb) return 0;
  fz_resize_buffer(doc->ctx, nb, len);
  for (i = 0; i < len; ++i)
    nb->data[i] = xdv[i];

  incdvi_reset(doc->dvi);
  if (doc->buf) fz_drop_buffer(doc->ctx, doc->buf);
  doc->buf = nb;
  incdvi_update(doc->ctx, doc->dvi, doc->buf);
  return 1;
}

void aqx_xdv_close(aqx_xdv *doc)
{
  if (!doc) return;
  if (doc->dvi) incdvi_free(doc->ctx, doc->dvi);
  if (doc->buf) fz_drop_buffer(doc->ctx, doc->buf);
  if (doc->ctx) fz_drop_context(doc->ctx);
  free(doc);
}

int aqx_xdv_page_count(aqx_xdv *doc)
{
  return doc && doc->dvi ? incdvi_page_count(doc->dvi) : 0;
}

int aqx_xdv_page_size(aqx_xdv *doc, int page, float *width, float *height,
                      int *landscape)
{
  bool land;
  if (!doc || !doc->dvi || page < 0 || page >= aqx_xdv_page_count(doc))
    return 0;
  incdvi_page_dim(doc->dvi, doc->buf, page, width, height, &land);
  if (landscape) *landscape = land ? 1 : 0;
  return 1;
}

int aqx_xdv_page_content_bbox(aqx_xdv *doc, int page,
                              float *x0, float *y0, float *x1, float *y1)
{
  float bb[4];
  fz_device *dev;
  if (!doc || !doc->dvi || !doc->ctx) return 0;
  if (page < 0 || page >= aqx_xdv_page_count(doc)) return 0;
  bb[0] = 1e30f; bb[1] = 1e30f;
  bb[2] = -1e30f; bb[3] = -1e30f;
  dev = fz_new_bbox_device(doc->ctx, bb);
  if (!dev) return 0;
  incdvi_render_page(doc->ctx, doc->dvi, doc->buf, page, dev);
  fz_drop_device(doc->ctx, dev);
  if (bb[0] > bb[2] || bb[1] > bb[3]) return 0;
  if (x0) *x0 = bb[0];
  if (y0) *y0 = bb[1];
  if (x1) *x1 = bb[2];
  if (y1) *y1 = bb[3];
  return 1;
}

int aqx_xdv_render_page_region(aqx_xdv *doc, int page, float zoom,
                               float x0, float y0, float x1, float y1,
                               aqx_page_bitmap *bmp)
{
  float pw, ph;
  int nw, nh;
  unsigned char *data;
  CGColorSpaceRef cs;
  CGContextRef cg;
  fz_device *dev;

  aqx_log("xdv render_region page=%d zoom=%.3f rect=%.1f,%.1f,%.1f,%.1f",
          page, zoom, x0, y0, x1, y1);
  if (!doc || !doc->dvi || !bmp) return 0;
  memset(bmp, 0, sizeof(*bmp));
  if (!aqx_xdv_page_size(doc, page, &pw, &ph, NULL)) return 0;
  if (zoom <= 0.01f) zoom = 1.0f;

  if (x0 < 0.0f) x0 = 0.0f;
  if (y0 < 0.0f) y0 = 0.0f;
  if (x1 > pw) x1 = pw;
  if (y1 > ph) y1 = ph;
  if (x1 <= x0 || y1 <= y0) return 0;

  nw = (int)((x1 - x0) * zoom + 0.5f);
  nh = (int)((y1 - y0) * zoom + 0.5f);
  if (nw <= 0 || nh <= 0 || nw > 8000 || nh > 8000) return 0;

  data = (unsigned char *)calloc((size_t)nw * (size_t)nh, 4);
  if (!data) return 0;

  cs = CGColorSpaceCreateDeviceRGB();
  if (!cs) { free(data); return 0; }
  cg = CGBitmapContextCreate(data, (size_t)nw, (size_t)nh, 8,
                             (size_t)nw * 4, cs, kCGImageAlphaPremultipliedFirst);
  if (!cg)
  {
    CGColorSpaceRelease(cs);
    free(data);
    return 0;
  }

  CGContextSetRGBFillColor(cg, 1, 1, 1, 1);
  CGContextFillRect(cg, CGRectMake(0, 0, (float)nw, (float)nh));
  /* Render page points with y growing downward into the y-up bitmap.  The
     translation selects the requested crop and keeps the full-page pixel
     grid aligned with the output grid. */
  CGContextConcatCTM(cg, CGAffineTransformMake(zoom, 0, 0, -zoom,
                                               -x0 * zoom, y1 * zoom));
  CGContextSetShouldAntialias(cg, 1);
  CGContextSaveGState(cg);
  dev = fz_new_cg_device(doc->ctx, cg);
  aqx_log("xdv render_region begin incdvi_render_page");
  incdvi_render_page(doc->ctx, doc->dvi, doc->buf, page, dev);
  aqx_log("xdv render_region end incdvi_render_page");
  fz_drop_device(doc->ctx, dev);
  CGContextRestoreGState(cg);

  CGContextRelease(cg);
  CGColorSpaceRelease(cs);
  bmp->width = nw;
  bmp->height = nh;
  bmp->pixels = data;
  return 1;
}

int aqx_xdv_render_page(aqx_xdv *doc, int page, float zoom,
                        aqx_page_bitmap *bmp)
{
  float pw, ph;
  if (!doc || !doc->dvi || !bmp) return 0;
  if (!aqx_xdv_page_size(doc, page, &pw, &ph, NULL)) return 0;
  return aqx_xdv_render_page_region(doc, page, zoom, 0.0f, 0.0f, pw, ph,
                                    bmp);
}

void aqx_page_bitmap_free(aqx_page_bitmap *bmp)
{
  if (!bmp) return;
  if (bmp->pixels) free(bmp->pixels);
  bmp->pixels = NULL;
  bmp->width = bmp->height = 0;
}
