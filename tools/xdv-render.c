/*
 * xdv-render.c -- headless Puma XDV -> PPM renderer.
 *
 * Uses the same reusable native renderer (src/aqx_xdv.c) as AquaTeX.app.
 * Usage: xdv-render input.xdv output.ppm [page] [zoom]
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "aqx_xdv.h"

static unsigned char *read_file(const char *path, size_t *len_out)
{
  FILE *f = fopen(path, "rb");
  long sz;
  unsigned char *data;
  if (!f) return NULL;
  if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return NULL; }
  sz = ftell(f);
  if (sz < 0) { fclose(f); return NULL; }
  rewind(f);
  data = (unsigned char *)malloc((size_t)sz ? (size_t)sz : 1);
  if (!data) { fclose(f); return NULL; }
  if (sz > 0 && fread(data, 1, (size_t)sz, f) != (size_t)sz)
  {
    free(data);
    fclose(f);
    return NULL;
  }
  fclose(f);
  *len_out = (size_t)sz;
  return data;
}

int main(int argc, char **argv)
{
  const char *inpath, *outpath, *root;
  int page, count, i, n;
  float zoom;
  unsigned char *xdv;
  size_t len;
  aqx_xdv *doc;
  aqx_page_bitmap bmp;
  FILE *out;

  if (argc < 3)
  {
    fprintf(stderr, "usage: %s input.xdv output.ppm [page] [zoom]\n", argv[0]);
    return 2;
  }
  inpath = argv[1];
  outpath = argv[2];
  page = argc > 3 ? atoi(argv[3]) : 1;
  zoom = argc > 4 ? (float)atof(argv[4]) : 1.5f;
  root = getenv("AQ_TEXMF");
  if (!root || !*root) root = ".";

  xdv = read_file(inpath, &len);
  if (!xdv)
  {
    perror(inpath);
    return 1;
  }
  fprintf(stderr, "xdv: %lu bytes\n", (unsigned long)len);

  doc = aqx_xdv_open(xdv, len, root);
  free(xdv);
  if (!doc) { fprintf(stderr, "cannot open XDV\n"); return 1; }

  count = aqx_xdv_page_count(doc);
  fprintf(stderr, "pages=%d\n", count);
  if (page < 1 || page > count)
  {
    fprintf(stderr, "bad page %d\n", page);
    aqx_xdv_close(doc);
    return 1;
  }
  {
    float pw = 0, ph = 0;
    int land = 0;
    aqx_xdv_page_size(doc, page - 1, &pw, &ph, &land);
    fprintf(stderr, "page %d: %.2f x %.2f pt landscape=%d\n",
            page, pw, ph, land);
  }
  if (!aqx_xdv_render_page(doc, page - 1, zoom, &bmp))
  {
    fprintf(stderr, "render failed\n");
    aqx_xdv_close(doc);
    return 1;
  }

  out = fopen(outpath, "wb");
  if (!out)
  {
    perror(outpath);
    aqx_page_bitmap_free(&bmp);
    aqx_xdv_close(doc);
    return 1;
  }
  fprintf(out, "P6\n%d %d\n255\n", bmp.width, bmp.height);
  n = bmp.width * bmp.height;
  for (i = 0; i < n; ++i)
    fwrite(bmp.pixels + (size_t)i * 4, 1, 3, out);
  fclose(out);
  fprintf(stderr, "wrote %s %dx%d\n", outpath, bmp.width, bmp.height);

  aqx_page_bitmap_free(&bmp);
  aqx_xdv_close(doc);
  return 0;
}
