/*
 * aqx_http.c -- native HTTP/HTTPS client using static LibreSSL.
 */
#include "aqx_http.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/time.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netdb.h>
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <openssl/x509_vfy.h>

typedef struct
{
    int fd;
    SSL_CTX *ctx;
    SSL *ssl;
    int timeout;
} http_conn;

typedef struct
{
    FILE *fp;
    unsigned char **mem;
    size_t mem_len;
    size_t mem_cap;
    long long received;
    long long total;
    aqx_http_progress_fn progress;
    void *progress_ud;
} http_sink;

static char *h_strdup(const char *s)
{
    size_t n = strlen(s) + 1;
    char *p = (char *)malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

void aqx_http_free_error(char *error) { free(error); }

static void set_err(char **error, const char *msg)
{
    if (error && !*error) *error = h_strdup(msg);
}

static int ascii_casecmp_n(const char *a, const char *b, size_t n)
{
    size_t i;
    for (i = 0; i < n; i++)
    {
        int ca = (unsigned char)a[i], cb = (unsigned char)b[i];
        if (ca >= 'A' && ca <= 'Z') ca += 'a' - 'A';
        if (cb >= 'A' && cb <= 'Z') cb += 'a' - 'A';
        if (ca != cb) return ca - cb;
        if (!ca) return 0;
    }
    return 0;
}

static int url_split(const char *url, char *scheme, size_t schemesz,
                     char *host, size_t hostsz, int *port,
                     char *path, size_t pathsz)
{
    const char *p, *slash, *colon, *hostend;
    size_t n;
    if (strncmp(url, "https://", 8) == 0)
    {
        strncpy(scheme, "https", schemesz - 1); scheme[schemesz - 1] = 0;
        *port = 443; p = url + 8;
    }
    else if (strncmp(url, "http://", 7) == 0)
    {
        strncpy(scheme, "http", schemesz - 1); scheme[schemesz - 1] = 0;
        *port = 80; p = url + 7;
    }
    else return -1;
    slash = strchr(p, '/');
    hostend = slash ? slash : p + strlen(p);
    colon = NULL;
    {
        const char *q;
        for (q = p; q < hostend; q++)
            if (*q == ':') { colon = q; break; }
    }
    if (colon)
    {
        n = (size_t)(colon - p);
        if (n >= hostsz) return -1;
        memcpy(host, p, n); host[n] = 0;
        *port = atoi(colon + 1);
        if (*port <= 0 || *port > 65535) return -1;
    }
    else
    {
        n = (size_t)(hostend - p);
        if (n >= hostsz) return -1;
        memcpy(host, p, n); host[n] = 0;
    }
    if (slash)
    {
        if (strlen(slash) >= pathsz) return -1;
        strcpy(path, slash);
    }
    else
        strcpy(path, "/");
    if (!host[0]) return -1;
    return 0;
}

static int wait_fd(int fd, int writeflag, int timeout)
{
    fd_set set;
    struct timeval tv;
    int r;
    FD_ZERO(&set);
    FD_SET(fd, &set);
    tv.tv_sec = timeout;
    tv.tv_usec = 0;
    r = select(fd + 1, writeflag ? NULL : &set, writeflag ? &set : NULL,
               NULL, &tv);
    return r > 0 ? 0 : -1;
}

static int tcp_connect(const char *host, int port, int timeout)
{
    struct hostent *he;
    struct sockaddr_in sa;
    int fd, flags, err = 0, len = (int)sizeof(err);
    he = gethostbyname(host);
    if (!he || he->h_addrtype != AF_INET || !he->h_addr_list[0])
        return -1;
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons((unsigned short)port);
    memcpy(&sa.sin_addr, he->h_addr_list[0], (size_t)he->h_length);
    if (connect(fd, (struct sockaddr *)&sa, (int)sizeof(sa)) != 0)
    {
        if (errno != EINPROGRESS)
        {
            close(fd);
            return -1;
        }
        if (wait_fd(fd, 1, timeout) != 0)
        {
            close(fd);
            return -1;
        }
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, (char *)&err, (int *)&len) != 0 ||
            err != 0)
        {
            close(fd);
            return -1;
        }
    }
    return fd;
}

static void conn_close(http_conn *c)
{
    if (c->ssl)
    {
        SSL_shutdown(c->ssl);
        SSL_free(c->ssl);
        c->ssl = NULL;
    }
    if (c->ctx)
    {
        SSL_CTX_free(c->ctx);
        c->ctx = NULL;
    }
    if (c->fd >= 0)
    {
        close(c->fd);
        c->fd = -1;
    }
}

static int conn_open(http_conn *c, const char *scheme, const char *host,
                     int port, const char *cafile, int timeout)
{
    c->fd = -1; c->ctx = NULL; c->ssl = NULL; c->timeout = timeout;
    c->fd = tcp_connect(host, port, timeout);
    if (c->fd < 0) return -1;
    if (strcmp(scheme, "https") == 0)
    {
        X509_VERIFY_PARAM *param;
        c->ctx = SSL_CTX_new(TLS_client_method());
        if (!c->ctx) goto fail;
        SSL_CTX_set_options(c->ctx, SSL_OP_NO_SSLv2 | SSL_OP_NO_SSLv3);
        if (cafile && *cafile)
        {
            if (SSL_CTX_load_verify_locations(c->ctx, cafile, NULL) != 1)
                goto fail;
        }
        else
        {
            SSL_CTX_set_default_verify_paths(c->ctx);
        }
        SSL_CTX_set_verify(c->ctx, SSL_VERIFY_PEER, NULL);
        c->ssl = SSL_new(c->ctx);
        if (!c->ssl) goto fail;
        SSL_set_fd(c->ssl, c->fd);
        SSL_set_tlsext_host_name(c->ssl, host);
        param = SSL_get0_param(c->ssl);
        if (param) X509_VERIFY_PARAM_set1_host(param, host, 0);
        for (;;)
        {
            int r = SSL_connect(c->ssl);
            if (r == 1) break;
            {
                int e = SSL_get_error(c->ssl, r);
                if (e == SSL_ERROR_WANT_READ)
                {
                    if (wait_fd(c->fd, 0, c->timeout) != 0) goto fail;
                }
                else if (e == SSL_ERROR_WANT_WRITE)
                {
                    if (wait_fd(c->fd, 1, c->timeout) != 0) goto fail;
                }
                else goto fail;
            }
        }
    }
    return 0;
fail:
    conn_close(c);
    return -1;
}

static int conn_write(http_conn *c, const void *buf, size_t len)
{
    const unsigned char *p = (const unsigned char *)buf;
    size_t done = 0;
    while (done < len)
    {
        if (c->ssl)
        {
            int r = SSL_write(c->ssl, p + done, (int)(len - done));
            if (r > 0) { done += (size_t)r; continue; }
            {
                int e = SSL_get_error(c->ssl, r);
                if (e == SSL_ERROR_WANT_READ)
                { if (wait_fd(c->fd, 0, c->timeout) == 0) continue; }
                else if (e == SSL_ERROR_WANT_WRITE)
                { if (wait_fd(c->fd, 1, c->timeout) == 0) continue; }
            }
            return -1;
        }
        else
        {
            ssize_t r = send(c->fd, p + done, len - done, 0);
            if (r > 0) { done += (size_t)r; continue; }
            if (r < 0 && (errno == EINTR)) continue;
            if (r < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            { if (wait_fd(c->fd, 1, c->timeout) == 0) continue; }
            return -1;
        }
    }
    return 0;
}

static int conn_read(http_conn *c, unsigned char *buf, size_t max)
{
    for (;;)
    {
        if (c->ssl)
        {
            int r;
            if (SSL_pending(c->ssl) == 0 &&
                wait_fd(c->fd, 0, c->timeout) != 0)
                return -1;
            r = SSL_read(c->ssl, buf, (int)max);
            if (r > 0) return r;
            {
                int e = SSL_get_error(c->ssl, r);
                if (e == SSL_ERROR_WANT_READ || e == SSL_ERROR_WANT_WRITE)
                    continue;
                if (e == SSL_ERROR_ZERO_RETURN) return 0;
            }
            return -1;
        }
        else
        {
            ssize_t r;
            if (wait_fd(c->fd, 0, c->timeout) != 0) return -1;
            r = recv(c->fd, buf, max, 0);
            if (r > 0) return (int)r;
            if (r == 0) return 0;
            if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)
                continue;
            return -1;
        }
    }
}

static int sink_write(http_sink *s, const unsigned char *data, size_t len)
{
    if (len == 0) return 0;
    if (s->fp)
    {
        if (fwrite(data, 1, len, s->fp) != len) return -1;
    }
    else if (s->mem)
    {
        if (s->mem_len + len + 1 > s->mem_cap)
        {
            size_t ncap = s->mem_cap ? s->mem_cap * 2 : 8192;
            unsigned char *nb;
            while (ncap < s->mem_len + len + 1) ncap *= 2;
            nb = (unsigned char *)realloc(*s->mem, ncap);
            if (!nb) return -1;
            *s->mem = nb;
            s->mem_cap = ncap;
        }
        memcpy(*s->mem + s->mem_len, data, len);
        s->mem_len += len;
        (*s->mem)[s->mem_len] = 0;
    }
    s->received += (long long)len;
    if (s->progress &&
        s->progress(s->progress_ud, s->received, s->total) != 0)
        return -2;
    return 0;
}

typedef struct
{
    char *location;
    long long content_length;
    int chunked;
    int status;
} http_headers;

static char *header_value(const char *hdr, size_t hdrlen,
                          const char *name, size_t namelen)
{
    size_t i = 0;
    while (i < hdrlen)
    {
        size_t start = i, end;
        while (i < hdrlen && hdr[i] != '\n') i++;
        end = i;
        if (end > start && hdr[end - 1] == '\r') end--;
        if (end > start && end - start > namelen + 1 &&
            ascii_casecmp_n(hdr + start, name, namelen) == 0 &&
            hdr[start + namelen] == ':')
        {
            size_t vs = start + namelen + 1, ve = end;
            while (vs < ve && (hdr[vs] == ' ' || hdr[vs] == '\t')) vs++;
            while (ve > vs && (hdr[ve - 1] == ' ' || hdr[ve - 1] == '\t')) ve--;
            {
                char *out = (char *)malloc(ve - vs + 1);
                if (!out) return NULL;
                memcpy(out, hdr + vs, ve - vs);
                out[ve - vs] = 0;
                return out;
            }
        }
        if (i < hdrlen) i++;
    }
    return NULL;
}

static int parse_headers(const char *hdr, size_t hdrlen, http_headers *h)
{
    size_t i = 0, end;
    char *v;
    memset(h, 0, sizeof(*h));
    h->content_length = -1;
    while (i < hdrlen && hdr[i] != '\n') i++;
    end = i;
    if (end > 0 && hdr[end - 1] == '\r') end--;
    if (end < 12 || strncmp(hdr, "HTTP/", 5) != 0) return -1;
    {
        const char *sp = (const char *)memchr(hdr, ' ', end);
        if (!sp) return -1;
        h->status = atoi(sp + 1);
    }
    if (h->status <= 0) return -1;
    v = header_value(hdr, hdrlen, "Content-Length", 14);
    if (v) { h->content_length = strtol(v, NULL, 10); free(v); }
    v = header_value(hdr, hdrlen, "Transfer-Encoding", 17);
    if (v)
    {
        if (strstr(v, "chunked") || strstr(v, "Chunked")) h->chunked = 1;
        free(v);
    }
    h->location = header_value(hdr, hdrlen, "Location", 8);
    return 0;
}

static char *join_url(const char *base, const char *loc)
{
    char *out;
    const char *scheme_end;
    size_t blen, llen;
    if (strncmp(loc, "http://", 7) == 0 || strncmp(loc, "https://", 8) == 0)
        return h_strdup(loc);
    if (strncmp(loc, "//", 2) == 0)
    {
        const char *s = strstr(base, "://");
        scheme_end = s ? base : "https:";
        blen = s ? (size_t)(s - base) + 1 : 6;
        llen = strlen(loc);
        out = (char *)malloc(blen + llen + 1);
        if (!out) return NULL;
        memcpy(out, scheme_end, blen);
        memcpy(out + blen, loc, llen + 1);
        return out;
    }
    scheme_end = strstr(base, "://");
    if (!scheme_end) return NULL;
    scheme_end += 3;
    if (loc[0] == '/')
    {
        const char *slash = strchr(scheme_end, '/');
        size_t pre = slash ? (size_t)(slash - base) : strlen(base);
        llen = strlen(loc);
        out = (char *)malloc(pre + llen + 1);
        if (!out) return NULL;
        memcpy(out, base, pre);
        memcpy(out + pre, loc, llen + 1);
        return out;
    }
    else
    {
        const char *slash = strrchr(scheme_end, '/');
        size_t pre = slash ? (size_t)(slash - base + 1) : strlen(base);
        llen = strlen(loc);
        out = (char *)malloc(pre + llen + 1);
        if (!out) return NULL;
        memcpy(out, base, pre);
        memcpy(out + pre, loc, llen + 1);
        return out;
    }
}

static int read_chunk_line(http_conn *c, unsigned char *leftover,
                           size_t *leftlen, char *line, size_t max)
{
    size_t n = 0;
    for (;;)
    {
        unsigned char ch;
        if (*leftlen > 0)
        {
            ch = leftover[0];
            memmove(leftover, leftover + 1, --(*leftlen));
        }
        else
        {
            int r = conn_read(c, &ch, 1);
            if (r <= 0) return -1;
        }
        if (ch == '\n')
        {
            if (n > 0 && line[n - 1] == '\r') n--;
            line[n] = 0;
            return 0;
        }
        if (n + 1 < max) line[n++] = (char)ch;
        else return -1;
    }
}

static int do_download_once(const char *url, http_sink *sink,
                            const char *cafile, int timeout, char **error)
{
    char current[4096];
    int redirects = 0;
    if (strlen(url) >= sizeof(current)) {
        set_err(error, "URL too long");
        return -1;
    }
    strcpy(current, url);
    for (;;)
    {
        char scheme[16], host[256], path[2048];
        int port, r;
        http_conn c;
        unsigned char *hdr = NULL;
        size_t hdrlen = 0, hdrcap = 0;
        size_t hdr_end = 0, body_off = 0;
        http_headers h;
        int rc = -1;

        memset(&c, 0, sizeof(c));
        c.fd = -1;
        if (url_split(current, scheme, sizeof(scheme), host, sizeof(host),
                      &port, path, sizeof(path)) != 0)
        {
            set_err(error, "invalid URL");
            return -1;
        }
        if (conn_open(&c, scheme, host, port, cafile, timeout) != 0)
        {
            set_err(error, strcmp(scheme, "https") == 0 ?
                    "HTTPS connection failed" : "HTTP connection failed");
            return -1;
        }
        {
            char req[4096];
            int reqlen;
            if (port == 80 || port == 443)
                reqlen = snprintf(req, sizeof(req),
                    "GET %s HTTP/1.1\r\nHost: %s\r\n"
                    "User-Agent: AquaTeX/1.0\r\nAccept: */*\r\n"
                    "Connection: close\r\n\r\n", path, host);
            else
                reqlen = snprintf(req, sizeof(req),
                    "GET %s HTTP/1.1\r\nHost: %s:%d\r\n"
                    "User-Agent: AquaTeX/1.0\r\nAccept: */*\r\n"
                    "Connection: close\r\n\r\n", path, host, port);
            if (reqlen <= 0 || reqlen >= (int)sizeof(req) ||
                conn_write(&c, req, (size_t)reqlen) != 0)
            {
                set_err(error, "request failed");
                conn_close(&c);
                return -1;
            }
        }
        hdrcap = 8192;
        hdr = (unsigned char *)malloc(hdrcap);
        if (!hdr) { set_err(error, "out of memory"); conn_close(&c); return -1; }
        while (hdr_end == 0)
        {
            int n;
            if (hdrlen + 2048 > hdrcap)
            {
                size_t ncap = hdrcap * 2;
                unsigned char *nh = (unsigned char *)realloc(hdr, ncap);
                if (!nh) { set_err(error, "out of memory"); goto cleanup; }
                hdr = nh; hdrcap = ncap;
                if (hdrcap > 65536) { set_err(error, "headers too large"); goto cleanup; }
            }
            n = conn_read(&c, hdr + hdrlen, hdrcap - hdrlen);
            if (n <= 0) { set_err(error, "no response"); goto cleanup; }
            hdrlen += (size_t)n;
            {
                size_t i;
                for (i = 0; i + 3 < hdrlen; i++)
                {
                    if (hdr[i] == '\r' && hdr[i+1] == '\n' &&
                        hdr[i+2] == '\r' && hdr[i+3] == '\n')
                    {
                        hdr_end = i + 4;
                        break;
                    }
                }
            }
        }
        if (parse_headers((char *)hdr, hdr_end, &h) != 0)
        {
            set_err(error, "malformed response");
            goto cleanup;
        }
        if ((h.status == 301 || h.status == 302 || h.status == 303 ||
             h.status == 307 || h.status == 308) && h.location)
        {
            char *next;
            if (++redirects > 6)
            {
                set_err(error, "too many redirects");
                free(h.location);
                goto cleanup;
            }
            next = join_url(current, h.location);
            free(h.location);
            if (!next)
            {
                set_err(error, "bad redirect");
                goto cleanup;
            }
            if (strlen(next) >= sizeof(current))
            {
                free(next); set_err(error, "redirect URL too long"); goto cleanup;
            }
            strcpy(current, next);
            free(next);
            goto cleanup_continue;
        }
        if (h.status < 200 || h.status >= 300)
        {
            char msg[128];
            snprintf(msg, sizeof(msg), "HTTP status %d", h.status);
            set_err(error, msg);
            free(h.location);
            goto cleanup;
        }
        sink->total = h.content_length;
        if (sink->progress)
            sink->progress(sink->progress_ud, 0, sink->total);
        body_off = hdr_end;
        if (!h.chunked)
        {
            size_t have = hdrlen - hdr_end;
            if (have > 0)
            {
                size_t take = have;
                if (h.content_length >= 0 &&
                    (long long)take > h.content_length)
                    take = (size_t)h.content_length;
                r = sink_write(sink, hdr + hdr_end, take);
                if (r == -2) { set_err(error, "cancelled"); free(h.location); goto cleanup; }
                if (r != 0) { set_err(error, "write failed"); free(h.location); goto cleanup; }
                if (h.content_length >= 0 &&
                    (long long)take >= h.content_length)
                    rc = 0;
            }
            while (rc != 0)
            {
                unsigned char buf[16384];
                int n = conn_read(&c, buf, sizeof(buf));
                if (n < 0) { set_err(error, "read failed"); free(h.location); goto cleanup; }
                if (n == 0) { rc = 0; break; }
                if (h.content_length >= 0)
                {
                    long long rem = h.content_length - sink->received;
                    if ((long long)n > rem) n = (int)rem;
                }
                if (n > 0)
                {
                    r = sink_write(sink, buf, (size_t)n);
                    if (r == -2) { set_err(error, "cancelled"); free(h.location); goto cleanup; }
                    if (r != 0) { set_err(error, "write failed"); free(h.location); goto cleanup; }
                }
                if (h.content_length >= 0 &&
                    sink->received >= h.content_length)
                    rc = 0;
            }
        }
        else
        {
            /* Chunked decoder.  Leftover holds bytes after headers. */
            unsigned char *left = NULL;
            size_t leftlen = 0;
            size_t avail = hdrlen - body_off;
            char line[256];
            int done = 0;
            if (avail > 0)
            {
                left = (unsigned char *)malloc(avail);
                if (!left) { set_err(error, "out of memory"); free(h.location); goto cleanup; }
                memcpy(left, hdr + body_off, avail);
                leftlen = avail;
            }
            while (!done)
            {
                long clen;
                if (read_chunk_line(&c, left, &leftlen, line, sizeof(line)) != 0)
                { set_err(error, "bad chunked response"); free(left); free(h.location); goto cleanup; }
                clen = strtol(line, NULL, 16);
                if (clen < 0)
                { set_err(error, "bad chunk size"); free(left); free(h.location); goto cleanup; }
                if (clen == 0)
                {
                    /* Consume trailers until blank line / EOF. */
                    while (read_chunk_line(&c, left, &leftlen, line, sizeof(line)) == 0)
                        if (line[0] == 0) break;
                    done = 1;
                    break;
                }
                while (clen > 0)
                {
                    unsigned char buf[16384];
                    size_t want = (size_t)(clen > (long)sizeof(buf) ? sizeof(buf) : clen);
                    int n;
                    if (leftlen > 0)
                    {
                        size_t take = leftlen < want ? leftlen : want;
                        memcpy(buf, left, take);
                        memmove(left, left + take, leftlen - take);
                        leftlen -= take;
                        n = (int)take;
                    }
                    else
                    {
                        n = conn_read(&c, buf, want);
                        if (n <= 0) { set_err(error, "read failed"); free(left); free(h.location); goto cleanup; }
                    }
                    r = sink_write(sink, buf, (size_t)n);
                    if (r == -2) { set_err(error, "cancelled"); free(left); free(h.location); goto cleanup; }
                    if (r != 0) { set_err(error, "write failed"); free(left); free(h.location); goto cleanup; }
                    clen -= n;
                }
                if (read_chunk_line(&c, left, &leftlen, line, sizeof(line)) != 0 ||
                    line[0] != 0)
                { set_err(error, "bad chunk terminator"); free(left); free(h.location); goto cleanup; }
            }
            free(left);
            rc = 0;
        }
        free(h.location);
        goto cleanup;
cleanup_continue:
        free(hdr);
        conn_close(&c);
        continue;
cleanup:
        free(hdr);
        conn_close(&c);
        return rc;
    }
}

int aqx_http_download(const char *url, const char *dest_path,
                      const aqx_http_options *options, char **error)
{
    http_sink sink;
    char *err = NULL;
    int rc;
    if (error) *error = NULL;
    if (!url || !dest_path) { set_err(error, "missing URL or path"); return -1; }
    signal(SIGPIPE, SIG_IGN);
    memset(&sink, 0, sizeof(sink));
    sink.fp = fopen(dest_path, "wb");
    if (!sink.fp) { set_err(error, "cannot create download file"); return -1; }
    sink.progress = options ? options->progress : NULL;
    sink.progress_ud = options ? options->progress_ud : NULL;
    rc = do_download_once(url, &sink, options ? options->cafile : NULL,
                          (options && options->timeout_seconds > 0) ?
                          options->timeout_seconds : 30, &err);
    if (fclose(sink.fp) != 0 && rc == 0) rc = -1;
    if (rc != 0 && options && options->allow_http_fallback &&
        strncmp(url, "https://", 8) == 0)
    {
        char httpurl[4096];
        size_t ul = strlen(url);
        free(err); err = NULL;
        if (ul - 8 + 7 + 1 < sizeof(httpurl))
        {
            strcpy(httpurl, "http://");
            strcpy(httpurl + 7, url + 8);
            sink.fp = fopen(dest_path, "wb");
            if (sink.fp)
            {
                sink.received = 0; sink.total = -1;
                rc = do_download_once(httpurl, &sink, NULL,
                    (options && options->timeout_seconds > 0) ?
                    options->timeout_seconds : 30, &err);
                if (fclose(sink.fp) != 0 && rc == 0) rc = -1;
            }
        }
    }
    if (rc != 0)
    {
        remove(dest_path);
        if (error) *error = err; else free(err);
    }
    else
        free(err);
    return rc;
}

int aqx_http_fetch(const char *url, unsigned char **out, size_t *out_len,
                   const aqx_http_options *options, char **error)
{
    http_sink sink;
    char *err = NULL;
    int rc;
    if (error) *error = NULL;
    if (out) *out = NULL;
    if (out_len) *out_len = 0;
    if (!url || !out) { set_err(error, "missing URL"); return -1; }
    signal(SIGPIPE, SIG_IGN);
    memset(&sink, 0, sizeof(sink));
    sink.mem = out;
    sink.progress = options ? options->progress : NULL;
    sink.progress_ud = options ? options->progress_ud : NULL;
    rc = do_download_once(url, &sink, options ? options->cafile : NULL,
                          (options && options->timeout_seconds > 0) ?
                          options->timeout_seconds : 30, &err);
    if (rc != 0 && options && options->allow_http_fallback &&
        strncmp(url, "https://", 8) == 0)
    {
        char httpurl[4096];
        size_t ul = strlen(url);
        free(err); err = NULL;
        if (*out) { free(*out); *out = NULL; }
        sink.mem_len = 0; sink.received = 0; sink.total = -1;
        if (ul - 8 + 7 + 1 < sizeof(httpurl))
        {
            strcpy(httpurl, "http://");
            strcpy(httpurl + 7, url + 8);
            rc = do_download_once(httpurl, &sink, NULL,
                (options && options->timeout_seconds > 0) ?
                options->timeout_seconds : 30, &err);
        }
    }
    if (rc != 0)
    {
        if (*out) { free(*out); *out = NULL; }
        if (error) *error = err; else free(err);
    }
    else
    {
        free(err);
        if (out_len) *out_len = sink.mem_len;
    }
    return rc;
}
