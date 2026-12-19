/*
 * aqx_compile.h -- headless compile through the TeXpresso engine protocol.
 *
 * Spawns `texpresso-xetex -texlive -texpresso <doc.tex>`, answers its file
 * protocol in-process, and returns the generated XDV bytes.  The document
 * source can be supplied as an in-memory override so unsaved editor contents
 * are previewed without writing to disk.
 */
#ifndef AQX_COMPILE_H
#define AQX_COMPILE_H

#include <stddef.h>

typedef struct
{
  int ok;                 /* 1 when engine exited 0 and XDV was produced */
  int exit_code;          /* engine exit status, or -signal when signalled */
  unsigned char *xdv;     /* owned; XDV bytes */
  size_t xdv_len;
  char *log;              /* owned; TeX stdout transcript, NUL-terminated */
  size_t log_len;
  char *error;            /* owned; setup/protocol error, or NULL */
} aqx_compile_result;

/* Compile doc_path.  If override_data is non-NULL, reads of override_path
   are served from that memory buffer instead of the local filesystem.
   texmf_root (may be NULL) is exported as AQ_TEXMF and its bin/ directory is
   prepended to PATH for the engine's kpsewhich helper.
   Returns 0 on success (result->ok set), -1 on setup failure. */
int aqx_compile(const char *engine_path, const char *doc_path,
                const char *override_path,
                const unsigned char *override_data, size_t override_len,
                const char *texmf_root, aqx_compile_result *result);

void aqx_compile_result_free(aqx_compile_result *result);

#endif /* AQX_COMPILE_H */
