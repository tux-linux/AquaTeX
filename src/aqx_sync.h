/*
 * aqx_sync.h -- SyncTeX forward search for the editor preview.
 *
 * Wraps the TeXpresso synctex parser behind a plain C89-clean API so the
 * Cocoa shell does not need to know about fz_context or the synctex_t
 * internals.
 */
#ifndef AQX_SYNC_H
#define AQX_SYNC_H

#include <stddef.h>

typedef struct aqx_sync aqx_sync;

/* Build a query object from the raw .synctex records produced by a compile.
   tex_scale converts XDV scaled points to 72 dpi points.  Returns NULL when
   the data cannot be parsed. */
aqx_sync *aqx_sync_new(const unsigned char *data, size_t len, float tex_scale);
void aqx_sync_free(aqx_sync *s);

/* Find the page and point (page points, top-left origin, y downwards)
   matching a source line.  `path` must match the name recorded by SyncTeX
   (usually the document's base name).  `current_page` (0-based) is used to
   disambiguate matches spanning several pages.  Returns 1 on match. */
int aqx_sync_forward(aqx_sync *s, const char *path, int line,
                     int current_page, int *page, float *x, float *y);

#endif /* AQX_SYNC_H */
