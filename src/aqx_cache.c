/*
 * aqx_cache.c -- format-cache fingerprint validation and invalidation.
 */
#include "aqx_cache.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <sys/types.h>
#include <sys/stat.h>

static int cache_dir(char *out, size_t outsz)
{
    const char *xdg = getenv("XDG_CACHE_HOME");
    const char *home = getenv("HOME");
    if (xdg && *xdg)
        snprintf(out, outsz, "%s/texpresso/format", xdg);
    else if (home && *home)
        snprintf(out, outsz, "%s/.cache/texpresso/format", home);
    else
        return -1;
    return 0;
}

static void cache_paths(char *dir, size_t dirsz,
                        char *fmt, size_t fmtsz,
                        char *deps, size_t depssz,
                        char *fp, size_t fpsz)
{
    cache_dir(dir, dirsz);
    snprintf(fmt, fmtsz, "%s/texlive-xelatex.ini.fmt", dir);
    snprintf(deps, depssz, "%s/texlive-xelatex.ini.deps", dir);
    snprintf(fp, fpsz, "%s/aquatex.fingerprint", dir);
}

static unsigned long long fnv_bytes(unsigned long long h,
                                    const void *data, size_t len)
{
    const unsigned char *p = (const unsigned char *)data;
    size_t i;
    for (i = 0; i < len; i++)
    {
        h ^= (unsigned long long)p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static void hash_stat(unsigned long long *h, const char *label,
                      const char *path)
{
    struct stat st;
    char buf[256];
    int n;
    *h = fnv_bytes(*h, label, strlen(label));
    memset(&st, 0, sizeof(st));
    if (stat(path, &st) == 0)
    {
        n = snprintf(buf, sizeof(buf), "|%ld:%ld", (long)st.st_size,
                     (long)st.st_mtime);
        if (n > 0) *h = fnv_bytes(*h, buf, (size_t)n);
    }
    else
        *h = fnv_bytes(*h, "|missing", 8);
}

static void hash_file_contents(unsigned long long *h, const char *label,
                               const char *path)
{
    FILE *f = fopen(path, "rb");
    unsigned char buf[8192];
    size_t n;
    int any = 0;
    *h = fnv_bytes(*h, label, strlen(label));
    if (!f)
    {
        *h = fnv_bytes(*h, "|empty", 6);
        return;
    }
    while ((n = fread(buf, 1, sizeof(buf), f)) > 0)
    {
        any = 1;
        *h = fnv_bytes(*h, buf, n);
    }
    fclose(f);
    if (!any)
    {
        /* Missing and empty state files both mean no format-affecting
           packages; keep the fingerprint stable across first inventory
           save so an empty file does not force a needless rebuild. */
        *h = fnv_bytes(*h, "|empty", 6);
    }
}
static unsigned long long current_fingerprint(const char *engine_path,
                                              const char *bundled_texmf,
                                              const char *state_file)
{
    unsigned long long h = 1469598103934665603ULL;
    char path[2048];
    hash_stat(&h, "engine", engine_path);
    if (bundled_texmf && *bundled_texmf)
    {
        snprintf(path, sizeof(path), "%s/ls-R", bundled_texmf);
        hash_stat(&h, "texmf", path);
    }
    if (state_file && *state_file)
        hash_file_contents(&h, "pkgstate", state_file);
    else
        h = fnv_bytes(h, "pkgstate-empty", 14);
    return h;
}

static int file_exists(const char *path)
{
    struct stat st;
    return stat(path, &st) == 0 && st.st_size > 0;
}

static void fingerprint_hex(unsigned long long v, char *out)
{
    static const char hex[] = "0123456789abcdef";
    int i;
    for (i = 15; i >= 0; i--)
    {
        out[i] = hex[v & 15u];
        v >>= 4;
    }
    out[16] = 0;
}

int aqx_format_cache_files_exist(void)
{
    char dir[1024], fmt[1200], deps[1200], fp[1200];
    cache_paths(dir, sizeof(dir), fmt, sizeof(fmt), deps, sizeof(deps),
                fp, sizeof(fp));
    return file_exists(fmt) && file_exists(deps);
}

int aqx_format_cache_prepare(const char *engine_path,
                             const char *bundled_texmf,
                             const char *package_state_file,
                             char *reason, size_t reason_size)
{
    char dir[1024], fmt[1200], deps[1200], fp[1200];
    char saved[128];
    FILE *f;
    unsigned long long want;
    char wanthex[32];
    int fp_exists;
    int have_fmt, have_deps;

    if (reason && reason_size) reason[0] = 0;
    if (cache_dir(dir, sizeof(dir)) != 0)
    {
        if (reason && reason_size)
            snprintf(reason, reason_size, "cache directory unavailable");
        return 0;
    }
    cache_paths(dir, sizeof(dir), fmt, sizeof(fmt), deps, sizeof(deps),
                fp, sizeof(fp));
    have_fmt = file_exists(fmt);
    have_deps = file_exists(deps);
    fp_exists = file_exists(fp);
    saved[0] = 0;
    if (fp_exists)
    {
        f = fopen(fp, "rb");
        if (f)
        {
            if (fgets(saved, sizeof(saved), f))
            {
                size_t n = strlen(saved);
                while (n > 0 && (saved[n-1] == '\n' || saved[n-1] == '\r'))
                    saved[--n] = 0;
            }
            fclose(f);
        }
    }
    want = current_fingerprint(engine_path, bundled_texmf, package_state_file);
    fingerprint_hex(want, wanthex);
    if (have_fmt && have_deps && fp_exists && saved[0] &&
        strcmp(saved, wanthex) == 0)
        return 1;

    /* Invalidate stale format so the engine cannot silently reuse it. */
    if (have_fmt || have_deps || fp_exists)
    {
        unlink(fmt);
        unlink(deps);
        unlink(fp);
    }
    if (reason && reason_size)
    {
        if (!have_fmt || !have_deps)
        {
            if (fp_exists || have_fmt || have_deps)
                snprintf(reason, reason_size, "TeX engine or format layout changed");
            else
                snprintf(reason, reason_size, "first run; may take several minutes");
        }
        else if (saved[0] && strcmp(saved, wanthex) != 0)
            snprintf(reason, reason_size, "TeX engine or installed packages changed");
        else
            snprintf(reason, reason_size, "format cache missing version stamp");
    }
    return 0;
}

int aqx_format_cache_commit(const char *engine_path,
                            const char *bundled_texmf,
                            const char *package_state_file)
{
    char dir[1024], fmt[1200], deps[1200], fp[1200], tmp[1300];
    unsigned long long want;
    char wanthex[32];
    FILE *f;
    cache_paths(dir, sizeof(dir), fmt, sizeof(fmt), deps, sizeof(deps),
                fp, sizeof(fp));
    if (!file_exists(fmt) || !file_exists(deps)) return -1;
    want = current_fingerprint(engine_path, bundled_texmf, package_state_file);
    fingerprint_hex(want, wanthex);
    snprintf(tmp, sizeof(tmp), "%s.tmp", fp);
    f = fopen(tmp, "wb");
    if (!f) return -1;
    fprintf(f, "%s\n", wanthex);
    if (fclose(f) != 0) { remove(tmp); return -1; }
    if (rename(tmp, fp) != 0) { remove(tmp); return -1; }
    return 0;
}
