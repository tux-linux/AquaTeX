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

/* Source-aware forward search.  `source` is the current editor buffer
   (UTF-8/byte offsets).  Maps display-math rows (align/gather/... whose
   SyncTeX records all carry the environment end line) to the right visual
   row, and follows lines after display math whose positions are recorded
   under the following SyncTeX line. */
int aqx_sync_forward_source(aqx_sync *s, const char *path,
                            const char *source, size_t source_len,
                            int line, int current_page,
                            int *page, float *x, float *y);

/* Inverse search: source file path/line at page point (page points,
   top-left origin, y downwards).  Returns 1 on match. */
int aqx_sync_inverse(aqx_sync *s, int page, float px, float py,
                     char *out_path, size_t out_cap,
                     int *out_line, int *out_column);

/* First source line on page for doc_name (base or full name). */
int aqx_sync_page_first_line(aqx_sync *s, int page, const char *doc_name,
                             int *out_line, int *out_column);

#endif /* AQX_SYNC_H */
