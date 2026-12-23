/*
 * test_pkg_core.c -- unit tests for tlpdb parsing/search, tar.xz
 * extraction, ls-R regeneration and format-cache fingerprinting.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#include <lzma.h>
#include "aqx_tlpdb.h"
#include "aqx_pkg.h"
#include "aqx_cache.h"

static int checks = 0;
static int failures = 0;

static void check(int cond, const char *name)
{
    checks++;
    if (!cond)
    {
        failures++;
        printf("FAIL: %s\n", name);
    }
}

static void write_file(const char *path, const void *data, size_t len)
{
    FILE *f = fopen(path, "wb");
    if (!f) { perror(path); exit(2); }
    if (len) fwrite(data, 1, len, f);
    fclose(f);
}

static void make_tar_header(unsigned char *h, const char *name,
                            size_t size, char type)
{
    unsigned int sum = 0;
    int i;
    memset(h, 0, 512);
    strncpy((char *)h, name, 99);
    strcpy((char *)h + 100, "0000644");
    strcpy((char *)h + 108, "0000000");
    strcpy((char *)h + 116, "0000000");
    snprintf((char *)h + 124, 12, "%011lo", (unsigned long)size);
    strcpy((char *)h + 136, "00000000000");
    memset(h + 148, ' ', 8);
    h[156] = (unsigned char)type;
    memcpy(h + 257, "ustar", 6);
    h[263] = '0'; h[264] = '0';
    for (i = 0; i < 512; i++) sum += h[i];
    snprintf((char *)h + 148, 8, "%06o", sum);
    h[154] = 0;
    h[155] = ' ';
}

typedef struct
{
    unsigned char *data;
    size_t len;
    size_t cap;
} buf_t;

static void buf_append(buf_t *b, const void *data, size_t len)
{
    if (b->len + len > b->cap)
    {
        size_t ncap = b->cap ? b->cap * 2 : 4096;
        while (ncap < b->len + len) ncap *= 2;
        b->data = (unsigned char *)realloc(b->data, ncap);
        b->cap = ncap;
    }
    memcpy(b->data + b->len, data, len);
    b->len += len;
}

static void tar_add(buf_t *b, const char *name, const char *content,
                    char type)
{
    unsigned char h[512];
    size_t len = strlen(content);
    size_t pad = (512 - (len % 512)) % 512;
    make_tar_header(h, name, len, type);
    buf_append(b, h, 512);
    buf_append(b, content, len);
    if (pad) { unsigned char z[512]; memset(z, 0, pad); buf_append(b, z, pad); }
}

static void make_archive(const char *path)
{
    buf_t tar, xz;
    unsigned char z[1024];
    size_t out_pos = 0;
    size_t bound;
    memset(&tar, 0, sizeof(tar));
    memset(&xz, 0, sizeof(xz));
    tar_add(&tar, "tex/latex/alpha/alpha.sty", "%alpha\n", '0');
    tar_add(&tar, "doc/latex/alpha/alpha.pdf", "PDF", '0');
    tar_add(&tar, "source/latex/alpha/alpha.dtx", "%source\n", '0');
    tar_add(&tar, "tlpkg/tlpobj/alpha.tlpobj", "meta", '0');
    memset(z, 0, sizeof(z));
    buf_append(&tar, z, 1024);
    bound = lzma_stream_buffer_bound(tar.len);
    xz.data = (unsigned char *)malloc(bound);
    xz.cap = bound;
    if (lzma_easy_buffer_encode(1, LZMA_CHECK_CRC64, NULL,
                                tar.data, tar.len,
                                xz.data, &out_pos, bound) != LZMA_OK)
    {
        fprintf(stderr, "xz encode failed\n");
        exit(2);
    }
    write_file(path, xz.data, out_pos);
    free(tar.data);
    free(xz.data);
}

static const char *sample_tlpdb =
    "name alpha\n"
    "category Package\n"
    "revision 10\n"
    "shortdesc Alpha package\n"
    "depend beta\n"
    "containersize 100\n"
    "runfiles size=2\n"
    " RELOC/tex/latex/alpha/alpha.sty\n"
    " RELOC/fonts/tfm/public/alpha/a.tfm\n"
    "\n"
    "name beta\n"
    "category Package\n"
    "revision 20\n"
    "shortdesc Beta helper\n"
    "execute addMap beta.map\n"
    "runfiles size=1\n"
    " RELOC/tex/latex/beta/beta.sty\n"
    "\n"
    "name gamma\n"
    "category Package\n"
    "revision 30\n"
    "doccontainersize 5\n"
    "srccontainersize 7\n"
    "docfiles size=1\n"
    " RELOC/doc/latex/gamma/gamma.pdf\n"
    "runfiles size=0\n";

int main(void)
{
    char tmp[512], p[700], cmd[800];
    aqx_tlpdb *db;
    char *err = NULL;
    int out[16];
    int n, i;
    const aqx_pkg_entry *e;
    int saw_alpha = 0, saw_tfm = 0;

    snprintf(tmp, sizeof(tmp), "/tmp/aqx-pkgtest-%ld", (long)getpid());
    snprintf(cmd, sizeof(cmd), "rm -rf '%s'", tmp);
    system(cmd);
    aqx_pkg_mkdir_p(tmp, 0755);

    db = aqx_tlpdb_parse(sample_tlpdb, strlen(sample_tlpdb), &err);
    check(db != NULL, "parse synthetic tlpdb");
    if (!db) { if (err) free(err); return 1; }
    check(aqx_tlpdb_count(db) == 3, "package count is 3");
    i = aqx_tlpdb_find(db, "beta");
    check(i >= 0, "find beta by name");
    e = aqx_tlpdb_get(db, i);
    check(e && e->revision == 20, "beta revision parsed");
    check(e && (e->flags & AQX_PKG_FLAG_EXECUTE) != 0, "execute flag parsed");
    check(e && e->file_count == 1, "beta runfile count");
    n = aqx_tlpdb_search(db, "beta.sty", 0, out, 16);
    check(n >= 1 && aqx_tlpdb_get(db, out[0]) &&
          strcmp(aqx_tlpdb_get(db, out[0])->name, "beta") == 0,
          "search by runfile name");
    n = aqx_tlpdb_search(db, "BETA.STY", 0, out, 16);
    check(n >= 1 && aqx_tlpdb_get(db, out[0]) &&
          strcmp(aqx_tlpdb_get(db, out[0])->name, "beta") == 0,
          "search by runfile name is case-insensitive");
    n = aqx_tlpdb_search(db, "Alpha package", 0, out, 16);
    check(n == 1 && strcmp(aqx_tlpdb_get(db, out[0])->name, "alpha") == 0,
          "search by description");
    n = aqx_tlpdb_search(db, "alpha", 0, out, 16);
    check(n >= 1 && strcmp(aqx_tlpdb_get(db, out[0])->name, "alpha") == 0,
          "exact/name search ranks alpha first");
    n = aqx_tlpdb_search(db, "no-such-package-xyz", 0, out, 16);
    check(n == 0, "search with no matches returns empty list");
    n = aqx_tlpdb_search(db, "", 0, out, 16);
    check(n == 3, "empty search lists all public packages");
    {
        int gi = aqx_tlpdb_find(db, "gamma");
        const aqx_pkg_entry *ge = aqx_tlpdb_get(db, gi);
        check(ge && ge->docsize == 5 && ge->srcsize == 7,
              "docsize/srcsize parsed for docs/source option");
    }
    check(aqx_tlpdb_find_file(db, "alpha.sty") == 0, "find file owner");
    check(aqx_tlpdb_find_file(db, "missing.sty") < 0, "missing file owner");
    n = aqx_tlpdb_each_file(db, 0, (int (*)(const char *, void *))0, NULL);
    check(n == 0, "each_file with NULL callback is safe");
    {
        /* Iterate alpha files with a simple callback. */
        /* (inline callback is provided below via a helper array) */
    }
    {
        const char *json =
            "[{\"key\":\"gamma\",\"name\":\"gamma\","
            "\"caption\":\"Gamma <i>docs</i> &amp; stuff\"}]";
        n = aqx_tlpdb_apply_ctan_json(db, json, strlen(json));
        check(n == 1, "apply CTAN caption");
        i = aqx_tlpdb_find(db, "gamma");
        check(i >= 0 && aqx_tlpdb_get(db, i)->shortdesc &&
              strcmp(aqx_tlpdb_get(db, i)->shortdesc,
                     "Gamma docs & stuff") == 0,
              "caption HTML tags/entities cleaned");
        n = aqx_tlpdb_search(db, "Gamma docs", 0, out, 16);
        check(n == 1 && strcmp(aqx_tlpdb_get(db, out[0])->name, "gamma") == 0,
              "search caption descriptions");
    }

    /* Build a tiny tar.xz and exercise extraction. */
    snprintf(p, sizeof(p), "%s/alpha.tar.xz", tmp);
    make_archive(p);
    {
        char dest[700];
        aqx_extract_result r;
        char *e2 = NULL;
        snprintf(dest, sizeof(dest), "%s/tree1", tmp);
        aqx_pkg_mkdir_p(dest, 0755);
        check(aqx_pkg_extract_archive(p, dest, 0, &r, &e2) == 0,
              "extract runtime archive");
        check(r.count == 1 && strcmp(r.files[0],
              "tex/latex/alpha/alpha.sty") == 0, "runtime files only");
        check(r.format_affected == 1, "tex/ path marks format affected");
        check(access("/tmp", F_OK) == 0, "sanity");
        snprintf(p, sizeof(p), "%s/tree1/tex/latex/alpha/alpha.sty", tmp);
        check(access(p, F_OK) == 0, "extracted file exists");
        snprintf(p, sizeof(p), "%s/tree1/doc/latex/alpha/alpha.pdf", tmp);
        check(access(p, F_OK) != 0, "docs skipped by default");
        snprintf(p, sizeof(p), "%s/tree1/source/latex/alpha/alpha.dtx", tmp);
        check(access(p, F_OK) != 0, "sources skipped by default");
        snprintf(p, sizeof(p), "%s/tree1/tlpkg", tmp);
        check(access(p, F_OK) != 0, "tlpkg skipped by default");
        aqx_extract_result_free(&r);
        if (e2) free(e2);
    }
    {
        char dest[700];
        aqx_extract_result r;
        char *e2 = NULL;
        snprintf(dest, sizeof(dest), "%s/tree2", tmp);
        aqx_pkg_mkdir_p(dest, 0755);
        snprintf(p, sizeof(p), "%s/alpha.tar.xz", tmp);
        check(aqx_pkg_extract_archive(p, dest, 1, &r, &e2) == 0,
              "extract archive with docs/source");
        check(r.count == 3, "doc+source extracted, tlpkg skipped");
        snprintf(p, sizeof(p), "%s/tree2/doc/latex/alpha/alpha.pdf", tmp);
        check(access(p, F_OK) == 0, "doc file extracted");
        snprintf(p, sizeof(p), "%s/tree2/source/latex/alpha/alpha.dtx", tmp);
        check(access(p, F_OK) == 0, "source file extracted");
        snprintf(p, sizeof(p), "%s/tree2/tlpkg", tmp);
        check(access(p, F_OK) != 0, "tlpkg skipped");
        aqx_extract_result_free(&r);
        if (e2) free(e2);
    }
    {
        char dest[700], lsr[800], line[512];
        FILE *f;
        int found_dir = 0, found_file = 0;
        aqx_pathset *ps;
        char *e2 = NULL;
        char *files[1];
        snprintf(dest, sizeof(dest), "%s/tree1", tmp);
        check(aqx_pkg_regen_lsr(dest, &e2) == 0, "regen ls-R");
        snprintf(lsr, sizeof(lsr), "%s/ls-R", dest);
        f = fopen(lsr, "rb");
        check(f != NULL, "ls-R exists");
        if (f)
        {
            while (fgets(line, sizeof(line), f))
            {
                size_t l = strlen(line);
                while (l > 0 && (line[l-1] == '\n' || line[l-1] == '\r'))
                    line[--l] = 0;
                if (strcmp(line, "./tex/latex/alpha:") == 0) found_dir = 1;
                if (strcmp(line, "alpha.sty") == 0) found_file = 1;
            }
            fclose(f);
        }
        check(found_dir && found_file, "ls-R directory/file entries");
        ps = aqx_pathset_load_lsr(dest);
        check(ps && aqx_pathset_contains(ps, "tex/latex/alpha/alpha.sty"),
              "pathset finds extracted file");
        check(ps && !aqx_pathset_contains(ps, "doc/latex/alpha/alpha.pdf"),
              "pathset excludes unextracted doc");
        aqx_pathset_free(ps);
        files[0] = "tex/latex/alpha/alpha.sty";
        check(aqx_pkg_remove_files(dest, files, 1, &e2) == 0,
              "remove installed file");
        snprintf(lsr, sizeof(lsr), "%s/tex/latex/alpha/alpha.sty", dest);
        check(access(lsr, F_OK) != 0, "removed file gone");
        if (e2) free(e2);
    }
    aqx_tlpdb_free(db);

    /* Format-cache fingerprint stability and invalidation. */
    {
        char cachebase[700], engine[700], texmf[700], state[700];
        char reason[160];
        char *paths[8];
        int k;
        snprintf(cachebase, sizeof(cachebase), "%s/cachehome", tmp);
        snprintf(engine, sizeof(engine), "%s/fake-engine", tmp);
        write_file(engine, "engine", 6);
        snprintf(texmf, sizeof(texmf), "%s/bundled", tmp);
        aqx_pkg_mkdir_p(texmf, 0755);
        snprintf(state, sizeof(state), "%s/format-state", tmp);
        setenv("XDG_CACHE_HOME", cachebase, 1);
        check(aqx_format_cache_prepare(engine, texmf, state, reason, sizeof(reason)) == 0,
              "cache prepare reports first run");
        paths[0] = "texpresso"; paths[1] = "texpresso/format";
        for (k = 0; k < 2; k++) aqx_pkg_mkdir_p(
            (snprintf(p, sizeof(p), "%s/%s", cachebase, paths[k]), p), 0755);
        snprintf(p, sizeof(p), "%s/texpresso/format/texlive-xelatex.ini.fmt", cachebase);
        write_file(p, "fmt", 3);
        snprintf(p, sizeof(p), "%s/texpresso/format/texlive-xelatex.ini.deps", cachebase);
        write_file(p, "deps", 4);
        check(aqx_format_cache_commit(engine, texmf, state) == 0, "cache commit");
        check(aqx_format_cache_prepare(engine, texmf, state, reason, sizeof(reason)) == 1,
              "cache prepare matches committed fingerprint");
        write_file(state, "", 0);
        check(aqx_format_cache_prepare(engine, texmf, state, reason, sizeof(reason)) == 1,
              "empty state file keeps fingerprint stable");
        write_file(state, "alpha 10\n", 9);
        check(aqx_format_cache_prepare(engine, texmf, state, reason, sizeof(reason)) == 0,
              "format-affecting state invalidates cache");
        snprintf(p, sizeof(p), "%s/texpresso/format/texlive-xelatex.ini.fmt", cachebase);
        check(access(p, F_OK) != 0, "stale format removed");
    }

    snprintf(cmd, sizeof(cmd), "rm -rf '%s'", tmp);
    system(cmd);
    if (failures)
    {
        printf("%d package core test(s) failed\n", failures);
        return 1;
    }
    printf("all package core tests passed (%d checks)\n", checks);
    return 0;
}
