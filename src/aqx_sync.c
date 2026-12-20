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
