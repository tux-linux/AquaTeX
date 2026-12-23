/*
 * aqx_pkg.c -- xz/gzip-free native archive handling for TeX Live packages.
 */
#include "aqx_pkg.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <fcntl.h>
#include <dirent.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <lzma.h>

static char *p_strdup(const char *s)
{
    size_t n = strlen(s) + 1;
    char *p = (char *)malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

static char *p_strndup(const char *s, size_t n)
{
    char *p = (char *)malloc(n + 1);
    if (!p) return NULL;
    memcpy(p, s, n);
    p[n] = 0;
    return p;
}

static void p_error(char **error, const char *msg)
{
    if (error && !*error) *error = p_strdup(msg);
}

void aqx_extract_result_free(aqx_extract_result *r)
{
    int i;
    if (!r) return;
    for (i = 0; i < r->count; i++) free(r->files[i]);
    free(r->files);
    memset(r, 0, sizeof(*r));
}

int aqx_pkg_mkdir_p(const char *path, int mode)
{
    char tmp[2048];
    size_t len, i;
    if (!path || !*path) return -1;
    len = strlen(path);
    if (len >= sizeof(tmp)) return -1;
    strcpy(tmp, path);
    while (len > 1 && tmp[len - 1] == '/') tmp[--len] = 0;
    for (i = 1; i <= len; i++)
    {
        if (tmp[i] == '/' || tmp[i] == 0)
        {
            char save = tmp[i];
            tmp[i] = 0;
            if (mkdir(tmp, (mode_t)mode) != 0 && errno != EEXIST)
                return -1;
            tmp[i] = save;
        }
    }
    return 0;
}

int aqx_pkg_rmdir_empty(const char *path)
{
    return rmdir(path);
}

/* ------------------------------ xz ------------------------------------- */

int aqx_xz_decompress_file(const char *src, const char *dest, char **error)
{
    FILE *in, *out;
    lzma_stream strm = LZMA_STREAM_INIT;
    unsigned char inbuf[65536], outbuf[65536];
    lzma_ret ret;
    int rc = -1;
    if (error) *error = NULL;
    in = fopen(src, "rb");
    if (!in) { p_error(error, "cannot open xz archive"); return -1; }
    out = fopen(dest, "wb");
    if (!out) { fclose(in); p_error(error, "cannot create decompressed file"); return -1; }
    ret = lzma_stream_decoder(&strm, UINT64_MAX, 0);
    if (ret != LZMA_OK) { p_error(error, "xz decoder init failed"); goto done; }
    strm.next_in = NULL;
    strm.avail_in = 0;
    for (;;)
    {
        lzma_action action;
        if (strm.avail_in == 0)
        {
            size_t n = fread(inbuf, 1, sizeof(inbuf), in);
            if (ferror(in)) { p_error(error, "xz read failed"); break; }
            strm.next_in = inbuf;
            strm.avail_in = n;
            action = feof(in) ? LZMA_FINISH : LZMA_RUN;
        }
        else
            action = feof(in) ? LZMA_FINISH : LZMA_RUN;
        strm.next_out = outbuf;
        strm.avail_out = sizeof(outbuf);
        ret = lzma_code(&strm, action);
        if (strm.avail_out < sizeof(outbuf))
        {
            size_t have = sizeof(outbuf) - strm.avail_out;
            if (fwrite(outbuf, 1, have, out) != have)
            { p_error(error, "xz write failed"); break; }
        }
        if (ret == LZMA_STREAM_END) { rc = 0; break; }
        if (ret != LZMA_OK)
        {
            p_error(error, "xz decompression failed");
            break;
        }
        if (action == LZMA_FINISH && strm.avail_in == 0 && strm.avail_out > 0)
        {
            p_error(error, "truncated xz archive");
            break;
        }
    }
done:
    lzma_end(&strm);
    if (fclose(in) != 0 && rc == 0) rc = -1;
    if (fclose(out) != 0 && rc == 0) rc = -1;
    if (rc != 0) remove(dest);
    return rc;
}

/* ------------------------------ tar ------------------------------------ */

typedef struct
{
    char **files;
    int count;
    int cap;
    int format_affected;
    int has_binaries;
    int has_scripts;
} extract_state;

static int extract_add_file(extract_state *st, const char *rel)
{
    if (st->count >= st->cap)
    {
        int ncap = st->cap ? st->cap * 2 : 64;
        char **nf = (char **)realloc(st->files, (size_t)ncap * sizeof(char *));
        if (!nf) return -1;
        st->files = nf;
        st->cap = ncap;
    }
    st->files[st->count] = p_strdup(rel);
    if (!st->files[st->count]) return -1;
    st->count++;
    return 0;
}

static int safe_relpath(const char *in, char *out, size_t outsz)
{
    size_t n = strlen(in), j = 0, i = 0;
    while (n > 0 && (in[n - 1] == '\n' || in[n - 1] == '\r')) n--;
    if (n >= 2 && in[0] == '.' && in[1] == '/')
    { in += 2; n -= 2; }
    if (n == 0 || n >= outsz) return -1;
    if (in[0] == '/') return -1;
    while (i < n)
    {
        size_t start = i;
        while (i < n && in[i] != '/') i++;
        if (i - start == 2 && in[start] == '.' && in[start + 1] == '.')
            return -1;
        if (i - start == 0 && i < n) return -1; /* // */
        if (j + (i - start) + 1 >= outsz) return -1;
        memcpy(out + j, in + start, i - start);
        j += i - start;
        if (i < n) out[j++] = '/';
        i++;
    }
    if (j > 0 && out[j - 1] == '/') j--;
    out[j] = 0;
    if (j == 0) return -1;
    return 0;
}

static int should_skip_path(const char *rel, int allow_doc_source)
{
    if (strncmp(rel, "tlpkg/", 6) == 0) return 1;
    if (!allow_doc_source &&
        (strncmp(rel, "doc/", 4) == 0 || strncmp(rel, "source/", 7) == 0))
        return 1;
    return 0;
}

static int mkdir_parents(const char *path)
{
    char tmp[2048];
    char *slash;
    if (strlen(path) >= sizeof(tmp)) return -1;
    strcpy(tmp, path);
    slash = strrchr(tmp, '/');
    if (!slash) return 0;
    *slash = 0;
    return aqx_pkg_mkdir_p(tmp, 0755);
}

static int parse_octal(const unsigned char *field, size_t n)
{
    int v = 0;
    size_t i = 0;
    while (i < n && (field[i] == ' ' || field[i] == 0)) i++;
    while (i < n && field[i] >= '0' && field[i] <= '7')
    {
        v = v * 8 + (field[i] - '0');
        i++;
    }
    return v;
}

static int read_exact(FILE *fp, unsigned char *buf, size_t n)
{
    size_t got = 0;
    while (got < n)
    {
        size_t r = fread(buf + got, 1, n - got, fp);
        if (r == 0) return -1;
        got += r;
    }
    return 0;
}

static void pax_copy_value(const char *data, size_t len, const char *key,
                           char *out, size_t outsz)
{
    size_t pos = 0, klen = strlen(key);
    out[0] = 0;
    while (pos < len)
    {
        size_t start = pos, reclen;
        while (pos < len && data[pos] != '\n') pos++;
        if (pos >= len) break;
        reclen = (size_t)strtoul(data + start, NULL, 10);
        if (reclen == 0 || start + reclen > len) break;
        {
            const char *p = data + start;
            const char *end = data + start + reclen - 1;
            while (p < end && *p != ' ') p++;
            if (p < end) p++;
            if ((size_t)(end - p) > klen + 1 &&
                strncmp(p, key, klen) == 0 && p[klen] == '=')
            {
                const char *vs = p + klen + 1;
                size_t vn = (size_t)(end - vs);
                if (vn >= outsz) vn = outsz - 1;
                memcpy(out, vs, vn);
                out[vn] = 0;
                return;
            }
        }
        pos = start + reclen;
    }
}

int aqx_pkg_extract_archive(const char *archive_path, const char *dest_root,
                            int allow_doc_source, aqx_extract_result *out,
                            char **error)
{
    char tmppath[2048];
    const char *tmpdir = getenv("TMPDIR");
    FILE *fp = NULL;
    extract_state st;
    char pending_long[2048];
    char pending_path[2048];
    int rc = -1;
    unsigned char hdr[512];
    if (error) *error = NULL;
    if (out) memset(out, 0, sizeof(*out));
    if (!tmpdir || !*tmpdir) tmpdir = "/tmp";
    snprintf(tmppath, sizeof(tmppath), "%s/aqx-pkg-%ld.tar",
             tmpdir, (long)getpid());
    if (aqx_xz_decompress_file(archive_path, tmppath, error) != 0)
        return -1;
    memset(&st, 0, sizeof(st));
    pending_long[0] = 0;
    pending_path[0] = 0;
    fp = fopen(tmppath, "rb");
    if (!fp) { p_error(error, "cannot open decompressed archive"); goto done; }
    for (;;)
    {
        char rel[2048], full[2048];
        const char *rawname = NULL;
        size_t size, padsize;
        int mode, type;
        char *longbuf = NULL;
        if (read_exact(fp, hdr, 512) != 0) break;
        {
            int allzero = 1, i;
            for (i = 0; i < 512; i++) if (hdr[i] != 0) { allzero = 0; break; }
            if (allzero) continue;
        }
        mode = parse_octal(hdr + 100, 8);
        size = (size_t)parse_octal(hdr + 124, 12);
        type = hdr[156];
        if (type == 'L')
        {
            if (size + 1 < sizeof(pending_long))
            {
                if (size > 0 && read_exact(fp, (unsigned char *)pending_long, size) != 0)
                { p_error(error, "truncated tar archive"); goto done; }
                pending_long[size] = 0;
                { size_t l = strlen(pending_long); while (l > 0 && (pending_long[l-1]=='\n' || pending_long[l-1]=='\r')) pending_long[--l]=0; }
                padsize = (512 - (size % 512)) % 512;
                if (padsize) fseek(fp, (long)padsize, SEEK_CUR);
                continue;
            }
        }
        if (type == 'x' || type == 'g')
        {
            if (size < 1048576)
            {
                longbuf = (char *)malloc(size + 1);
                if (!longbuf) { p_error(error, "out of memory"); goto done; }
                if (size > 0 && read_exact(fp, (unsigned char *)longbuf, size) != 0)
                { free(longbuf); p_error(error, "truncated tar archive"); goto done; }
                longbuf[size] = 0;
                pax_copy_value(longbuf, size, "path", pending_path, sizeof(pending_path));
                if (!pending_path[0])
                    pax_copy_value(longbuf, size, "linkpath", pending_path, sizeof(pending_path));
                padsize = (512 - (size % 512)) % 512;
                if (padsize) fseek(fp, (long)padsize, SEEK_CUR);
                free(longbuf);
                continue;
            }
        }
        rawname = pending_path[0] ? pending_path : pending_long;
        if (!rawname[0])
        {
            char nbuf[101], pbuf[156];
            memcpy(nbuf, hdr, 100); nbuf[100] = 0;
            if (hdr[257] == 'u' && hdr[258] == 's' && hdr[259] == 't' &&
                hdr[260] == 'a' && hdr[261] == 'r')
            {
                memcpy(pbuf, hdr + 345, 155); pbuf[155] = 0;
                if (pbuf[0])
                {
                    snprintf(pending_long, sizeof(pending_long), "%s/%s", pbuf, nbuf);
                    rawname = pending_long;
                }
                else rawname = nbuf;
            }
            else rawname = nbuf;
        }
        if (safe_relpath(rawname, rel, sizeof(rel)) != 0)
        {
            p_error(error, "unsafe path in package archive");
            goto done;
        }
        pending_long[0] = 0;
        pending_path[0] = 0;
        if (type == '5')
        {
            if (!should_skip_path(rel, allow_doc_source))
            {
                if (snprintf(full, sizeof(full), "%s/%s", dest_root, rel) < (int)sizeof(full))
                    aqx_pkg_mkdir_p(full, 0755);
            }
            continue;
        }
        if (type == '0' || type == '\0' || type == '7' || type == '2')
        {
            if (should_skip_path(rel, allow_doc_source))
            {
                padsize = (512 - (size % 512)) % 512;
                if (fseek(fp, (long)(size + padsize), SEEK_CUR) != 0)
                { p_error(error, "seek failed in tar archive"); goto done; }
                continue;
            }
            if (snprintf(full, sizeof(full), "%s/%s", dest_root, rel) >= (int)sizeof(full))
            { p_error(error, "archive path too long"); goto done; }
            if (mkdir_parents(full) != 0)
            { p_error(error, "cannot create package directory"); goto done; }
            if (type == '2')
            {
                char link[256];
                memcpy(link, hdr + 157, 100); link[100] = 0;
                unlink(full);
                if (link[0] && link[0] != '/' && !strstr(link, ".."))
                    symlink(link, full);
                padsize = (512 - (size % 512)) % 512;
                if (fseek(fp, (long)(size + padsize), SEEK_CUR) != 0)
                { p_error(error, "seek failed in tar archive"); goto done; }
                continue;
            }
            {
                FILE *of = fopen(full, "wb");
                size_t left = size;
                unsigned char buf[16384];
                if (!of) { p_error(error, "cannot write package file"); goto done; }
                while (left > 0)
                {
                    size_t want = left < sizeof(buf) ? left : sizeof(buf);
                    size_t r = fread(buf, 1, want, fp);
                    if (r != want) { fclose(of); p_error(error, "truncated tar file data"); goto done; }
                    if (fwrite(buf, 1, r, of) != r)
                    { fclose(of); p_error(error, "write failed extracting package"); goto done; }
                    left -= r;
                }
                fclose(of);
                chmod(full, (mode_t)(mode & 0777 ? (mode & 0777) : 0644));
                padsize = (512 - (size % 512)) % 512;
                if (padsize) fseek(fp, (long)padsize, SEEK_CUR);
            }
            if (extract_add_file(&st, rel) != 0)
            { p_error(error, "out of memory"); goto done; }
            if (strncmp(rel, "tex/", 4) == 0 || strncmp(rel, "web2c/", 6) == 0)
                st.format_affected = 1;
            if (strncmp(rel, "bin/", 4) == 0)
                st.has_binaries = 1;
            {
                size_t ln = strlen(rel);
                if ((ln > 3 && strcmp(rel + ln - 3, ".sh") == 0) ||
                    (ln > 3 && strcmp(rel + ln - 3, ".pl") == 0) ||
                    (ln > 3 && strcmp(rel + ln - 3, ".py") == 0) ||
                    (ln > 4 && strcmp(rel + ln - 4, ".exe") == 0))
                    st.has_scripts = 1;
            }
            if ((mode & 0111) && strncmp(rel, "bin/", 4) != 0)
                st.has_scripts = 1;
            continue;
        }
        /* Skip unknown entry data. */
        padsize = (512 - (size % 512)) % 512;
        if (fseek(fp, (long)(size + padsize), SEEK_CUR) != 0)
        { p_error(error, "seek failed in tar archive"); goto done; }
    }
    rc = 0;
done:
    if (fp) fclose(fp);
    unlink(tmppath);
    if (rc == 0 && out)
    {
        out->files = st.files;
        out->count = st.count;
        out->format_affected = st.format_affected;
        out->has_binaries = st.has_binaries;
        out->has_scripts = st.has_scripts;
    }
    else
    {
        int i;
        for (i = 0; i < st.count; i++) free(st.files[i]);
        free(st.files);
    }
    return rc;
}

/* ------------------------------ ls-R ----------------------------------- */

typedef struct
{
    char **items;
    int count;
    int cap;
} strlist;

static int strlist_add(strlist *l, const char *s)
{
    if (l->count >= l->cap)
    {
        int ncap = l->cap ? l->cap * 2 : 128;
        char **ni = (char **)realloc(l->items, (size_t)ncap * sizeof(char *));
        if (!ni) return -1;
        l->items = ni;
        l->cap = ncap;
    }
    l->items[l->count] = p_strdup(s);
    if (!l->items[l->count]) return -1;
    l->count++;
    return 0;
}

static void strlist_free(strlist *l)
{
    int i;
    for (i = 0; i < l->count; i++) free(l->items[i]);
    free(l->items);
}

static int cmp_strptr(const void *a, const void *b)
{
    return strcmp(*(const char **)a, *(const char **)b);
}

static int collect_files(const char *root, const char *rel, strlist *out)
{
    char dirpath[2048];
    DIR *d;
    struct dirent *de;
    if (rel[0])
        snprintf(dirpath, sizeof(dirpath), "%s/%s", root, rel);
    else
        snprintf(dirpath, sizeof(dirpath), "%s", root);
    d = opendir(dirpath);
    if (!d) return -1;
    while ((de = readdir(d)) != NULL)
    {
        struct stat st;
        char childrel[2048], childfull[2048];
        if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0)
            continue;
        if (strcmp(de->d_name, "ls-R") == 0 || de->d_name[0] == '.')
            continue;
        if (rel[0])
            snprintf(childrel, sizeof(childrel), "%s/%s", rel, de->d_name);
        else
            snprintf(childrel, sizeof(childrel), "%s", de->d_name);
        snprintf(childfull, sizeof(childfull), "%s/%s", root, childrel);
        if (lstat(childfull, &st) != 0) continue;
        if (S_ISDIR(st.st_mode))
        {
            if (collect_files(root, childrel, out) != 0)
            { closedir(d); return -1; }
        }
        else if (S_ISREG(st.st_mode) || S_ISLNK(st.st_mode))
        {
            if (strlist_add(out, childrel) != 0)
            { closedir(d); return -1; }
        }
    }
    closedir(d);
    return 0;
}

int aqx_pkg_regen_lsr(const char *root, char **error)
{
    strlist files;
    char lsrpath[2048], tmppath[2048];
    FILE *fp;
    int i;
    int have_curdir = 0;
    char curdir[2048];
    if (error) *error = NULL;
    memset(&files, 0, sizeof(files));
    if (aqx_pkg_mkdir_p(root, 0755) != 0)
    { p_error(error, "cannot create texmf root"); return -1; }
    if (collect_files(root, "", &files) != 0)
    { strlist_free(&files); p_error(error, "cannot scan texmf tree"); return -1; }
    if (files.count > 1)
        qsort(files.items, (size_t)files.count, sizeof(char *), cmp_strptr);
    snprintf(lsrpath, sizeof(lsrpath), "%s/ls-R", root);
    snprintf(tmppath, sizeof(tmppath), "%s/ls-R.tmp", root);
    fp = fopen(tmppath, "wb");
    if (!fp)
    { strlist_free(&files); p_error(error, "cannot write ls-R"); return -1; }
    curdir[0] = 0;
    for (i = 0; i < files.count; i++)
    {
        char *slash = strrchr(files.items[i], '/');
        char dir[2048];
        const char *base;
        if (slash)
        {
            size_t n = (size_t)(slash - files.items[i]);
            if (n >= sizeof(dir)) n = sizeof(dir) - 1;
            memcpy(dir, files.items[i], n); dir[n] = 0;
            base = slash + 1;
        }
        else
        {
            dir[0] = 0;
            base = files.items[i];
        }
        if (!have_curdir || strcmp(dir, curdir) != 0)
        {
            fprintf(fp, "./%s:\n", dir);
            strcpy(curdir, dir);
            have_curdir = 1;
        }
        fprintf(fp, "%s\n", base);
    }
    if (fclose(fp) != 0 || rename(tmppath, lsrpath) != 0)
    {
        remove(tmppath);
        strlist_free(&files);
        p_error(error, "cannot finish ls-R");
        return -1;
    }
    strlist_free(&files);
    return 0;
}

int aqx_pkg_remove_files(const char *root, char **files, int count,
                         char **error)
{
    int i;
    if (error) *error = NULL;
    for (i = 0; i < count; i++)
    {
        char full[2048], dir[2048];
        char *slash;
        if (!files[i] || !files[i][0]) continue;
        if (snprintf(full, sizeof(full), "%s/%s", root, files[i]) >= (int)sizeof(full))
            continue;
        unlink(full);
        strcpy(dir, full);
        while ((slash = strrchr(dir, '/')) != NULL && slash != dir)
        {
            DIR *d;
            *slash = 0;
            d = opendir(dir);
            if (!d) break;
            {
                struct dirent *de;
                int empty = 1;
                while ((de = readdir(d)) != NULL)
                {
                    if (strcmp(de->d_name, ".") != 0 &&
                        strcmp(de->d_name, "..") != 0)
                    { empty = 0; break; }
                }
                closedir(d);
                if (!empty) break;
            }
            if (rmdir(dir) != 0) break;
        }
    }
    return 0;
}

struct aqx_pathset
{
    char **items;
    int count;
};

aqx_pathset *aqx_pathset_load_lsr(const char *root)
{
    char path[2048], line[2048], dir[2048];
    FILE *f;
    aqx_pathset *set;
    strlist l;
    memset(&l, 0, sizeof(l));
    set = (aqx_pathset *)calloc(1, sizeof(*set));
    if (!set) return NULL;
    snprintf(path, sizeof(path), "%s/ls-R", root);
    f = fopen(path, "rb");
    if (!f) return set;
    dir[0] = 0;
    while (fgets(line, sizeof(line), f))
    {
        size_t n = strlen(line);
        while (n > 0 && (line[n - 1] == '\n' || line[n - 1] == '\r'))
            line[--n] = 0;
        if (n == 0) continue;
        if (line[n - 1] == ':')
        {
            line[n - 1] = 0;
            if (strncmp(line, "./", 2) == 0)
            {
                strncpy(dir, line + 2, sizeof(dir) - 1);
                dir[sizeof(dir) - 1] = 0;
            }
            else
            {
                strncpy(dir, line, sizeof(dir) - 1);
                dir[sizeof(dir) - 1] = 0;
            }
            continue;
        }
        {
            char rel[2048];
            if (strcmp(dir, ".") == 0 || dir[0] == 0)
                snprintf(rel, sizeof(rel), "%s", line);
            else
                snprintf(rel, sizeof(rel), "%s/%s", dir, line);
            strlist_add(&l, rel);
        }
    }
    fclose(f);
    if (l.count > 1)
        qsort(l.items, (size_t)l.count, sizeof(char *), cmp_strptr);
    set->items = l.items;
    set->count = l.count;
    return set;
}

int aqx_pathset_contains(const aqx_pathset *set, const char *relpath)
{
    int lo, hi;
    if (!set || !relpath) return 0;
    lo = 0; hi = set->count - 1;
    while (lo <= hi)
    {
        int mid = (lo + hi) / 2;
        int c = strcmp(set->items[mid], relpath);
        if (c == 0) return 1;
        if (c < 0) lo = mid + 1; else hi = mid - 1;
    }
    return 0;
}

void aqx_pathset_free(aqx_pathset *set)
{
    int i;
    if (!set) return;
    for (i = 0; i < set->count; i++) free(set->items[i]);
    free(set->items);
    free(set);
}
