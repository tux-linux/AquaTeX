/*
 * aqx_sync.c -- SyncTeX forward search (source line to page position).
 */
#include "aqx_sync.h"
#include <mupdf/fitz.h>
#include "synctex.h"
#include <stdlib.h>
#include <string.h>

struct aqx_sync
{
  fz_context *ctx;
  fz_buffer *buf;
  synctex_t *stx;
  float tex_scale;
};

aqx_sync *aqx_sync_new(const unsigned char *data, size_t len, float tex_scale)
{
  aqx_sync *s;
  if (!data || len == 0)
    return NULL;
  s = (aqx_sync *)calloc(1, sizeof(*s));
  if (!s)
    return NULL;
  s->tex_scale = tex_scale > 0.0f ? tex_scale : 1.0f;
  s->ctx = fz_new_context();
  if (!s->ctx)
  {
    free(s);
    return NULL;
  }
  s->buf = fz_new_buffer_from_copied_data(s->ctx, data, len);
  s->stx = synctex_new(s->ctx);
  if (!s->buf || !s->stx)
  {
    aqx_sync_free(s);
    return NULL;
  }
  synctex_update(s->ctx, s->stx, s->buf);
  return s;
}

void aqx_sync_free(aqx_sync *s)
{
  if (!s)
    return;
  if (s->stx && s->ctx)
    synctex_free(s->ctx, s->stx);
  if (s->buf && s->ctx)
    fz_drop_buffer(s->ctx, s->buf);
  if (s->ctx)
    fz_drop_context(s->ctx);
  free(s);
}

int aqx_sync_forward(aqx_sync *s, const char *path, int line,
                     int current_page, int *page, float *x, float *y)
{
  int p = -1, px = 0, py = 0;
  if (!s || !path || !path[0])
    return 0;
  /* If the requested source line is also rendered on the page currently
     shown, keep the preview on that page (continuation across a page
     break) instead of jumping back to an earlier occurrence. */
  if (current_page >= 0) {
    int col = 0;
    if (synctex_page_line_position(s->ctx, s->stx, s->buf,
                                   (unsigned)current_page, path, line,
                                   &px, &py, &col)) {
      if (page) *page = current_page;
      if (x) *x = (float)px * s->tex_scale;
      if (y) *y = (float)py * s->tex_scale;
      return 1;
    }
  }
  synctex_set_target(s->stx, current_page, path, line);
  if (!synctex_find_target(s->ctx, s->stx, s->buf, &p, &px, &py))
    return 0;
  if (p < 0)
    return 0;
  if (page) *page = p;
  if (x) *x = (float)px * s->tex_scale;
  if (y) *y = (float)py * s->tex_scale;
  return 1;
}

int aqx_sync_inverse(aqx_sync *s, int page, float px, float py,
                     char *out_path, size_t out_cap,
                     int *out_line, int *out_column)
{
  const char *fname = NULL;
  int flen = 0, line = 0, col = 0;
  int x, y;
  if (!s || !s->stx || !s->buf || s->tex_scale <= 0.0f) return 0;
  x = (int)(px / s->tex_scale + 0.5f);
  y = (int)(py / s->tex_scale + 0.5f);
  if (!synctex_inverse_search(s->ctx, s->stx, s->buf, (unsigned)page,
                              x, y, &fname, &flen, &line, &col))
    return 0;
  if (out_line) *out_line = line;
  if (out_column) *out_column = col;
  if (out_path && out_cap > 0) {
    size_t n = (flen > 0) ? (size_t)flen : 0;
    if (n >= out_cap) n = out_cap - 1;
    memcpy(out_path, fname, n);
    out_path[n] = 0;
  }
  return 1;
}

int aqx_sync_page_first_line(aqx_sync *s, int page, const char *doc_name,
                             int *out_line, int *out_column)
{
  if (!s || !s->stx || !s->buf || !doc_name) return 0;
  return synctex_page_first_line(s->ctx, s->stx, s->buf, (unsigned)page,
                                 doc_name, out_line, out_column);
}
