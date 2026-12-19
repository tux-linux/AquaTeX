/*
 * xdv-render.c -- headless XDV -> PPM renderer using AquaTeX's native
 * Puma backend (minimal MuPDF compatibility layer + FreeType + CoreGraphics).
 *
 * Usage: xdv-render input.xdv output.ppm [page] [zoom]
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <unistd.h>

#include <mupdf/fitz.h>
#include "incdvi.h"

#include <CoreGraphics/CGContext.h>
#include <CoreFoundation/CFBase.h>

typedef struct
{
  char root[1024];
} texmf_env;


/*
 * dvi_resmanager also references TeXpresso's engine-side path providers for
 * its "texlive"/"tectonic" hooks. This standalone renderer supplies its own
 * hook (open_texmf via AQ_TEXMF), so these providers are never used.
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

static const char *get_root(void)
{
  const char *r = getenv("AQ_TEXMF");
  if (!r || !*r) r = ".";
  return r;
}

static int has_suffix(const char *s, const char *suffix)
{
  size_t ls = strlen(s), lf = strlen(suffix);
  return ls >= lf && strcmp(s + ls - lf, suffix) == 0;
}

static int lookup_in_lsr(const char *root, const char *candidate, char *out, size_t outsz)
{
  char path[1200];
  FILE *f;
  char line[2048];
  char dir[1024];

  snprintf(path, sizeof(path), "%s/ls-R", root);
  f = fopen(path, "rb");
  if (!f) return 0;
  dir[0] = 0;
  while (fgets(line, sizeof(line), f))
  {
    size_t n = strlen(line);
    while (n > 0 && (line[n-1] == '\n' || line[n-1] == '\r')) line[--n] = 0;
    if (n == 0) continue;
    if (line[n-1] == ':')
    {
      line[n-1] = 0;
      strncpy(dir, line, sizeof(dir) - 1);
      dir[sizeof(dir)-1] = 0;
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

static fz_stream *open_texmf(fz_context *ctx, const char *root, dvi_reskind kind, const char *name)
{
  const char *exts[4];
  int next = 0, i;
  char candidate[1024];
  char full[1600];
  fz_stream *stm;

  if (name[0] == '/' || (name[0] == '.' && (name[1] == '/' || name[1] == '.')))
    return fz_open_file(ctx, name);

  exts[next++] = "";
  if (!strchr(name, '.'))
  {
    switch (kind)
    {
      case RES_TFM: exts[next++] = ".tfm"; break;
      case RES_VF:  exts[next++] = ".vf"; break;
      case RES_ENC: exts[next++] = ".enc"; break;
      case RES_MAP: exts[next++] = ".map"; break;
      case RES_FONT: exts[next++] = ".otf"; exts[next++] = ".pfb"; exts[next++] = ".ttf"; break;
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

static fz_stream *texmf_hooks_open_file(fz_context *ctx, void *env, dvi_reskind kind, const char *name)
{
  return open_texmf(ctx, ((texmf_env *)env)->root, kind, name);
}

static void texmf_hooks_free(fz_context *ctx, void *env)
{
  (void)ctx;
  free(env);
}

static dvi_reshooks make_hooks(fz_context *ctx)
{
  texmf_env *env = (texmf_env *)malloc(sizeof(texmf_env));
  dvi_reshooks hooks;
  const char *root = get_root();
  if (!env) abort();
  strncpy(env->root, root, sizeof(env->root) - 1);
  env->root[sizeof(env->root) - 1] = 0;
  hooks.env = env;
  hooks.open_file = texmf_hooks_open_file;
  hooks.free_env = texmf_hooks_free;
  (void)ctx;
  return hooks;
}

int main(int argc, char **argv)
{
  const char *inpath, *outpath;
  int page;
  float zoom;
  fz_context *ctx;
  fz_stream *stm;
  fz_buffer *buf;
  incdvi_t *dvi;
  float pw, ph;
  bool landscape;
  int nw, nh;
  unsigned char *data;
  CGColorSpaceRef cs;
  CGContextRef cg;
  fz_device *dev;
  FILE *out;
  int i, n;

  if (argc < 3)
  {
    fprintf(stderr, "usage: %s input.xdv output.ppm [page] [zoom]\n", argv[0]);
    return 2;
  }
  inpath = argv[1];
  outpath = argv[2];
  page = argc > 3 ? atoi(argv[3]) : 1;
  zoom = argc > 4 ? (float)atof(argv[4]) : 1.5f;

  ctx = fz_new_context();
  if (!ctx) { fprintf(stderr, "no context\n"); return 1; }

  stm = fz_open_file(ctx, inpath);
  if (!stm) { perror(inpath); return 1; }
  buf = fz_read_all(ctx, stm, 4096);
  fz_drop_stream(ctx, stm);
  fprintf(stderr, "xdv: %lu bytes\n", (unsigned long)buf->len);

  dvi = incdvi_new(ctx, make_hooks(ctx));
  incdvi_update(ctx, dvi, buf);
  fprintf(stderr, "pages=%d\n", incdvi_page_count(dvi));
  if (page < 1 || page > incdvi_page_count(dvi))
  {
    fprintf(stderr, "bad page %d\n", page);
    return 1;
  }
  incdvi_page_dim(dvi, buf, page - 1, &pw, &ph, &landscape);
  fprintf(stderr, "page %d: %.2f x %.2f pt landscape=%d scale=%.6f\n",
          page, pw, ph, (int)landscape, incdvi_tex_scale_factor(dvi));

  nw = (int)(pw * zoom + 0.5f);
  nh = (int)(ph * zoom + 0.5f);
  if (nw <= 0 || nh <= 0) { fprintf(stderr, "bad size\n"); return 1; }
  data = (unsigned char *)calloc((size_t)nw * (size_t)nh, 4);
  if (!data) { fprintf(stderr, "out of memory\n"); return 1; }
  cs = CGColorSpaceCreateDeviceRGB();
  cg = CGBitmapContextCreate(data, (size_t)nw, (size_t)nh, 8,
                             (size_t)nw * 4, cs, kCGImageAlphaNoneSkipLast);
  if (!cg) { fprintf(stderr, "no bitmap context\n"); return 1; }

  CGContextSetRGBFillColor(cg, 1, 1, 1, 1);
  CGContextFillRect(cg, CGRectMake(0, 0, (float)nw, (float)nh));
  /* device coordinates: page points, y down; map into CG y-up bitmap. */
  CGContextConcatCTM(cg, CGAffineTransformMake(zoom, 0, 0, -zoom,
                                               0, (float)ph * zoom));
  CGContextSetShouldAntialias(cg, 1);
  CGContextSaveGState(cg);
  dev = fz_new_cg_device(ctx, cg);
  incdvi_render_page(ctx, dvi, buf, page - 1, dev);
  fz_drop_device(ctx, dev);
  CGContextRestoreGState(cg);

  out = fopen(outpath, "wb");
  if (!out) { perror(outpath); return 1; }
  fprintf(out, "P6\n%d %d\n255\n", nw, nh);
  n = nw * nh;
  for (i = 0; i < n; ++i)
    fwrite(data + (size_t)i * 4, 1, 3, out);
  fclose(out);
  fprintf(stderr, "wrote %s %dx%d\n", outpath, nw, nh);

  CGContextRelease(cg);
  free(data);
  CGColorSpaceRelease(cs);
  incdvi_free(ctx, dvi);
  fz_drop_buffer(ctx, buf);
  fz_drop_context(ctx);
  return 0;
}
