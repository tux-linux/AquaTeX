/*
 * aqx_http.h -- small native HTTP/HTTPS downloader for PowerPC AquaTeX.
 *
 * Uses LibreSSL with certificate/hostname verification and the bundled CA
 * roots; follows redirects, supports Content-Length and chunked transfer
 * encoding, and can fall back to plain HTTP when TLS fails.
 */
#ifndef AQX_HTTP_H
#define AQX_HTTP_H

#include <stddef.h>

/* Progress callback: received bytes and total (-1 when unknown).
   Return nonzero to cancel the transfer. */
typedef int (*aqx_http_progress_fn)(void *ud, long long received,
                                    long long total);

typedef struct
{
    const char *cafile;          /* PEM CA bundle path */
    int allow_http_fallback;     /* retry http:// if https fails */
    int timeout_seconds;         /* connect/read timeout (default 30) */
    aqx_http_progress_fn progress;
    void *progress_ud;
} aqx_http_options;

/* Download url into dest_path.  Returns 0 on success.  On failure writes a
   malloc()ed message to *error when error is non-NULL. */
int aqx_http_download(const char *url, const char *dest_path,
                      const aqx_http_options *options, char **error);

/* Download into a malloc()ed NUL-terminated buffer (small metadata files).
   Returns 0 on success; caller frees *out. */
int aqx_http_fetch(const char *url, unsigned char **out, size_t *out_len,
                   const aqx_http_options *options, char **error);

void aqx_http_free_error(char *error);

#endif /* AQX_HTTP_H */
