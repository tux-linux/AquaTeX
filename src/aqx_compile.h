/*
 * aqx_compile.h -- headless compile through the TeXpresso engine protocol.
 *
 * Spawns `texpresso-xetex -texlive -texpresso <doc.tex>`, answers its file
 * protocol in-process, and returns the generated XDV bytes.  The document
 * source can be supplied as an in-memory override so unsaved editor contents
 * are previewed without writing to disk.
 *
 * The protocol client keeps a warm snapshot of the engine paused before the
 * root document is read.  Later compiles fork fresh document runs from that
 * snapshot, avoiding the 22 MB XeTeX format reload on every edit.
 */
#ifndef AQX_COMPILE_H
#define AQX_COMPILE_H

#include <stddef.h>

typedef struct aqx_compiler aqx_compiler;

typedef struct
{
  int ok;                 /* 1 when the run produced XDV */
  int exit_code;          /* 0 when XDV was produced, 1 on failed run */
  unsigned char *xdv;     /* owned; XDV bytes */
  size_t xdv_len;
  char *log;              /* owned; TeX stdout transcript, NUL-terminated */
  size_t log_len;
  unsigned char *synctex; /* owned; raw .synctex records */
  size_t synctex_len;
  float tex_scale;        /* XDV scaled points to 72 dpi points */
  char *error;            /* owned; setup/protocol error, or NULL */
} aqx_compile_result;

/* Open a persistent engine session for doc_path.  The engine is started once
   and kept paused at a warm snapshot before reading the root document. */
aqx_compiler *aqx_compiler_open(const char *engine_path, const char *doc_path,
                                const char *override_path,
                                const char *texmf_root);

/* Run one compile from the warm snapshot (or bootstrap it on the first run).
   override_data/override_len, when non-NULL, serve reads of override_path
   from memory.  Returns 0 when the engine run completed (check result->ok),
   -1 on a protocol/setup error (the session must be discarded). */
int aqx_compiler_compile(aqx_compiler *compiler,
                         const unsigned char *override_data,
                         size_t override_len,
                         aqx_compile_result *result);

void aqx_compiler_close(aqx_compiler *compiler);

/* Convenience wrapper used by the app and test tools.  It caches the last
   compiler session keyed by (engine, document, override path, texmf) so
   repeated compiles of the same document reuse the warm snapshot. */
int aqx_compile(const char *engine_path, const char *doc_path,
                const char *override_path,
                const unsigned char *override_data, size_t override_len,
                const char *texmf_root, aqx_compile_result *result);

/* Same as aqx_compile() but defers SyncTeX serialization, which is the
   dominant post-pass cost on large documents.  Call
   aqx_compile_fetch_synctex() between compiles to fetch it. */
int aqx_compile_preview(const char *engine_path, const char *doc_path,
                        const char *override_path,
                        const unsigned char *override_data,
                        size_t override_len,
                        const char *texmf_root,
                        aqx_compile_result *result);

/* Fetch SyncTeX data for the most recent compile from the cached session.
   Fills result->synctex and result->tex_scale. */
int aqx_compile_fetch_synctex(const char *engine_path, const char *doc_path,
                              const char *override_path,
                              const char *texmf_root,
                              aqx_compile_result *result);

/* Kill any live TeXpresso engine processes without closing the cached
   session.  Used to abort an in-flight compile cleanly before joining the
   compile worker at shutdown. */
void aqx_compile_abort_engines(void);

/* Ask the compile worker to discard its cached warm engine session before
   the next compile (so newly installed user-tree files/ls-R are picked up). */
void aqx_compile_request_reload(void);

/* Release the cached session used by aqx_compile(). */
void aqx_compile_shutdown(void);

void aqx_compile_result_free(aqx_compile_result *result);

#endif /* AQX_COMPILE_H */
