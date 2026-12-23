/*
 * aqx_cache.h -- TeX format-cache fingerprinting.
 *
 * The XeLaTeX format cache in ~/.cache/texpresso/format is reused across
 * launches only when the engine binary, bundled texmf tree and the
 * format-affecting installed package state still match the fingerprint saved
 * when the cache was built.
 */
#ifndef AQX_CACHE_H
#define AQX_CACHE_H

#include <stddef.h>

/* Returns 1 when the existing cache matches the current fingerprint, 0 when
   it is missing/stale (stale cache files are removed so the engine rebuilds
   them).  reason, when non-NULL, receives a short explanation for the UI. */
int aqx_format_cache_prepare(const char *engine_path,
                             const char *bundled_texmf,
                             const char *package_state_file,
                             char *reason, size_t reason_size);

/* Save the current fingerprint after a compile/format build. */
int aqx_format_cache_commit(const char *engine_path,
                            const char *bundled_texmf,
                            const char *package_state_file);

/* True when both .fmt and .deps cache files exist. */
int aqx_format_cache_files_exist(void);

#endif /* AQX_CACHE_H */
