/*
 * aqx_tlpdb.c -- compact texlive.tlpdb parser and compressed runfile index.
 */
#include "aqx_tlpdb.h"
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

#define AQX_TLPDB_BLOCK_SIZE 65536

typedef struct
{
    unsigned long raw_offset;   /* unused, kept for clarity */
    int first_line;
    int line_count;
    unsigned long comp_offset;
    unsigned int comp_len;
    unsigned int raw_len;
} tlpdb_block;

struct aqx_tlpdb
{
    aqx_pkg_entry *entries;
    int count;
    int cap;
    int *name_order;

    unsigned char *comp_data;
    size_t comp_len;
    size_t comp_cap;
    tlpdb_block *blocks;
    int block_count;
    int block_cap;

    unsigned char *raw_block;
    size_t raw_len;
    int block_first_line;
    int block_lines;
    int next_line_index;
};

static char *dup_cstr(const char *s)
{
    size_t n = strlen(s) + 1;
    char *p = (char *)malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

static char *dup_range(const char *s, size_t n)
{
    char *p = (char *)malloc(n + 1);
    if (!p) return NULL;
    if (n) memcpy(p, s, n);
    p[n] = 0;
    return p;
}

static int ascii_lower(int c)
{
    if (c >= 'A' && c <= 'Z') return c + ('a' - 'A');
    return c;
}

static int contains_ci(const char *hay, size_t haylen,
                       const char *needle, size_t needlen)
{
    size_t i;
    if (needlen == 0) return 1;
    if (needlen > haylen) return 0;
    for (i = 0; i + needlen <= haylen; i++)
    {
        size_t j = 0;
        while (j < needlen &&
               ascii_lower((unsigned char)hay[i + j]) ==
               ascii_lower((unsigned char)needle[j]))
            j++;
        if (j == needlen) return 1;
    }
    return 0;
}

static int streq_ci(const char *a, const char *b)
{
    while (*a && *b)
    {
        if (ascii_lower((unsigned char)*a) != ascii_lower((unsigned char)*b))
            return 0;
        a++; b++;
    }
    return *a == 0 && *b == 0;
}

static int flush_block(aqx_tlpdb *db)
{
    uLongf complen;
    unsigned char *tmp;
    tlpdb_block *b;
    if (db->raw_len == 0) return 0;
    complen = compressBound((uLong)db->raw_len);
    tmp = (unsigned char *)malloc((size_t)complen);
    if (!tmp) return -1;
    if (compress2(tmp, &complen, db->raw_block,
                  (uLong)db->raw_len, 1) != Z_OK)
    {
        free(tmp);
        return -1;
    }
    if (db->block_count >= db->block_cap)
    {
        int ncap = db->block_cap ? db->block_cap * 2 : 32;
        tlpdb_block *nb = (tlpdb_block *)realloc(db->blocks,
                                (size_t)ncap * sizeof(tlpdb_block));
        if (!nb) { free(tmp); return -1; }
        db->blocks = nb;
        db->block_cap = ncap;
    }
    if (db->comp_len + complen > db->comp_cap)
    {
        size_t ncap = db->comp_cap ? db->comp_cap * 2 : 65536;
        unsigned char *nd;
        while (ncap < db->comp_len + complen) ncap *= 2;
        nd = (unsigned char *)realloc(db->comp_data, ncap);
        if (!nd) { free(tmp); return -1; }
        db->comp_data = nd;
        db->comp_cap = ncap;
    }
    b = &db->blocks[db->block_count++];
    b->first_line = db->block_first_line;
    b->line_count = db->block_lines;
    b->comp_offset = (unsigned long)db->comp_len;
    b->comp_len = (unsigned int)complen;
    b->raw_len = (unsigned int)db->raw_len;
    memcpy(db->comp_data + db->comp_len, tmp, (size_t)complen);
    db->comp_len += (size_t)complen;
    free(tmp);
    db->raw_len = 0;
    db->block_lines = 0;
    db->block_first_line = db->next_line_index;
    return 0;
}

static int append_file_path(aqx_tlpdb *db, const char *path)
{
    size_t n = strlen(path);
    aqx_pkg_entry *e;
    if (n == 0) return 0;
    if (db->raw_len + n + 1 > AQX_TLPDB_BLOCK_SIZE && db->raw_len > 0)
    {
        if (flush_block(db) != 0) return -1;
    }
    if (db->raw_len + n + 1 > AQX_TLPDB_BLOCK_SIZE)
        return -1;
    if (db->block_lines == 0) db->block_first_line = db->next_line_index;
    memcpy(db->raw_block + db->raw_len, path, n);
    db->raw_len += n;
    db->raw_block[db->raw_len++] = '\n';
    db->block_lines++;
    db->next_line_index++;
    e = &db->entries[db->count - 1];
    if (e->file_count == 0) e->file_start = db->next_line_index - 1;
    e->file_count++;
    return 0;
}

static char *trim_dup(const char *s, size_t n)
{
    while (n > 0 && (s[n - 1] == '\n' || s[n - 1] == '\r' ||
                     s[n - 1] == ' ' || s[n - 1] == '\t'))
        n--;
    while (n > 0 && (*s == ' ' || *s == '\t')) { s++; n--; }
    return dup_range(s, n);
}

static int valid_dep_name(const char *s, size_t n)
{
    size_t i;
    if (n == 0) return 0;
    for (i = 0; i < n; i++)
    {
        unsigned char c = (unsigned char)s[i];
        if (c == '/' || c == ':' || c == ' ' || c == '\t' ||
            c == '\r' || c == '\n')
            return 0;
    }
    return 1;
}

static int append_dep(aqx_pkg_entry *e, const char *s, size_t n)
{
    char *nd;
    size_t oldlen = e->deps ? strlen(e->deps) : 0;
    if (!valid_dep_name(s, n)) return 0;
    nd = (char *)realloc(e->deps, oldlen + n + 2);
    if (!nd) return -1;
    e->deps = nd;
    memcpy(nd + oldlen, s, n);
    nd[oldlen + n] = '\n';
    nd[oldlen + n + 1] = 0;
    return 0;
}

static int file_looks_like_script(const char *p)
{
    size_t n = strlen(p);
    if (strstr(p, "/scripts/") || strncmp(p, "scripts/", 8) == 0)
        return 1;
    if ((n > 3 && strcmp(p + n - 3, ".sh") == 0) ||
        (n > 3 && strcmp(p + n - 3, ".pl") == 0) ||
        (n > 3 && strcmp(p + n - 3, ".py") == 0) ||
        (n > 4 && strcmp(p + n - 4, ".bat") == 0) ||
        (n > 4 && strcmp(p + n - 4, ".exe") == 0) ||
        (n > 4 && strcmp(p + n - 4, ".dll") == 0) ||
        (n > 3 && strcmp(p + n - 3, ".so") == 0))
        return 1;
    return 0;
}

static int add_entry(aqx_tlpdb *db, const char *name, size_t namelen)
{
    aqx_pkg_entry *e;
    char *nm;
    if (db->count >= db->cap)
    {
        int ncap = db->cap ? db->cap * 2 : 1024;
        aqx_pkg_entry *ne = (aqx_pkg_entry *)realloc(db->entries,
                                (size_t)ncap * sizeof(aqx_pkg_entry));
        if (!ne) return -1;
        db->entries = ne;
        db->cap = ncap;
    }
    nm = trim_dup(name, namelen);
    if (!nm) return -1;
    e = &db->entries[db->count++];
    memset(e, 0, sizeof(*e));
    e->name = nm;
    e->file_start = db->next_line_index;
    if (strncmp(e->name, "00texlive.", 10) == 0)
        e->flags |= AQX_PKG_FLAG_INTERNAL;
    return 0;
}

static int parse_line(aqx_tlpdb *db, const char *line, size_t len,
                      int *mode)
{
    aqx_pkg_entry *e;
    if (len > 0 && line[len - 1] == '\r') len--;
    if (len == 0)
    {
        *mode = 0;
        return 0;
    }
    if (line[0] == ' ')
    {
        /* Continuation/file entry line. */
        if (*mode == 1 && db->count > 0)
        {
            size_t i = 0, start, end;
            char path[2048];
            while (i < len && (line[i] == ' ' || line[i] == '\t')) i++;
            start = i;
            while (i < len && line[i] != ' ' && line[i] != '\t' &&
                   line[i] != '\r' && line[i] != '\n') i++;
            end = i;
            if (end > start)
            {
                size_t n = end - start;
                if (n >= 6 && strncmp(line + start, "RELOC/", 6) == 0)
                {
                    start += 6;
                    n = end - start;
                }
                if (n < sizeof(path))
                {
                    memcpy(path, line + start, n);
                    path[n] = 0;
                    if (strncmp(path, "tlpkg/", 6) != 0)
                    {
                        if (append_file_path(db, path) != 0) return -1;
                        e = &db->entries[db->count - 1];
                        if (file_looks_like_script(path))
                            e->flags |= AQX_PKG_FLAG_SCRIPTS;
                    }
                }
            }
        }
        return 0;
    }
    *mode = 0;
    if (len > 5 && strncmp(line, "name ", 5) == 0)
    {
        if (add_entry(db, line + 5, len - 5) != 0) return -1;
        return 0;
    }
    if (db->count <= 0) return 0;
    e = &db->entries[db->count - 1];
    if (len > 9 && strncmp(line, "category ", 9) == 0)
    {
        free(e->category);
        e->category = trim_dup(line + 9, len - 9);
        return e->category ? 0 : -1;
    }
    if (len > 10 && strncmp(line, "shortdesc ", 10) == 0)
    {
        free(e->shortdesc);
        e->shortdesc = trim_dup(line + 10, len - 10);
        return e->shortdesc ? 0 : -1;
    }
    if (len > 9 && strncmp(line, "revision ", 9) == 0)
    {
        e->revision = atoi(line + 9);
        return 0;
    }
    if (len > 14 && strncmp(line, "containersize ", 14) == 0)
    {
        e->containersize = atoi(line + 14);
        return 0;
    }
    if (len > 17 && strncmp(line, "doccontainersize ", 17) == 0)
    {
        e->docsize = atoi(line + 17);
        return 0;
    }
    if (len > 17 && strncmp(line, "srccontainersize ", 17) == 0)
    {
        e->srcsize = atoi(line + 17);
        return 0;
    }
    if (len > 7 && strncmp(line, "depend ", 7) == 0)
    {
        size_t i = 7, start;
        while (i < len && (line[i] == ' ' || line[i] == '\t')) i++;
        start = i;
        while (i < len && line[i] != ' ' && line[i] != '\t' &&
               line[i] != '\r' && line[i] != '\n') i++;
        return append_dep(e, line + start, i - start);
    }
    if (len > 8 && strncmp(line, "execute ", 8) == 0)
    {
        e->flags |= AQX_PKG_FLAG_EXECUTE;
        return 0;
    }
    if (len > 11 && strncmp(line, "postaction ", 11) == 0)
    {
        e->flags |= AQX_PKG_FLAG_POSTACTION;
        return 0;
    }
    if (len > 8 && strncmp(line, "binfiles", 8) == 0 &&
        (len == 8 || line[8] == ' '))
    {
        e->flags |= AQX_PKG_FLAG_BINFILES;
        return 0;
    }
    if (len > 9 && strncmp(line, "runfiles ", 9) == 0)
    {
        *mode = 1;
        return 0;
    }
    return 0;
}

static const aqx_tlpdb *sort_db;
static int cmp_name_order(const void *a, const void *b)
{
    int ia = *(const int *)a, ib = *(const int *)b;
    return strcmp(sort_db->entries[ia].name, sort_db->entries[ib].name);
}

aqx_tlpdb *aqx_tlpdb_parse(const char *data, size_t len, char **error)
{
    aqx_tlpdb *db;
    size_t pos = 0;
    int mode = 0;
    int i;
    if (error) *error = NULL;
    db = (aqx_tlpdb *)calloc(1, sizeof(*db));
    if (!db) { if (error) *error = dup_cstr("out of memory"); return NULL; }
    db->raw_block = (unsigned char *)malloc(AQX_TLPDB_BLOCK_SIZE);
    if (!db->raw_block) goto oom;
    db->block_first_line = 0;
    while (pos < len)
    {
        size_t start = pos;
        while (pos < len && data[pos] != '\n') pos++;
        if (parse_line(db, data + start, pos - start, &mode) != 0)
            goto oom;
        if (pos < len && data[pos] == '\n') pos++;
    }
    if (flush_block(db) != 0) goto oom;
    if (db->count < 1)
    {
        if (error) *error = dup_cstr("not a texlive.tlpdb file");
        aqx_tlpdb_free(db);
        return NULL;
    }
    db->name_order = (int *)malloc((size_t)db->count * sizeof(int));
    if (!db->name_order) goto oom;
    for (i = 0; i < db->count; i++) db->name_order[i] = i;
    sort_db = db;
    qsort(db->name_order, (size_t)db->count, sizeof(int), cmp_name_order);
    sort_db = NULL;
    free(db->raw_block);
    db->raw_block = NULL;
    return db;
oom:
    if (error) *error = dup_cstr("out of memory parsing tlpdb");
    aqx_tlpdb_free(db);
    return NULL;
}

void aqx_tlpdb_free(aqx_tlpdb *db)
{
    int i;
    if (!db) return;
    for (i = 0; i < db->count; i++)
    {
        free(db->entries[i].name);
        free(db->entries[i].category);
        free(db->entries[i].shortdesc);
        free(db->entries[i].deps);
    }
    free(db->entries);
    free(db->name_order);
    free(db->comp_data);
    free(db->blocks);
    free(db->raw_block);
    free(db);
}

int aqx_tlpdb_count(const aqx_tlpdb *db)
{
    return db ? db->count : 0;
}

const aqx_pkg_entry *aqx_tlpdb_get(const aqx_tlpdb *db, int index)
{
    if (!db || index < 0 || index >= db->count) return NULL;
    return &db->entries[index];
}

int aqx_tlpdb_find(const aqx_tlpdb *db, const char *name)
{
    int lo, hi;
    if (!db || !name) return -1;
    lo = 0; hi = db->count - 1;
    while (lo <= hi)
    {
        int mid = (lo + hi) / 2;
        int idx = db->name_order[mid];
        int c = strcmp(db->entries[idx].name, name);
        if (c == 0) return idx;
        if (c < 0) lo = mid + 1; else hi = mid - 1;
    }
    return -1;
}

static int inflate_block(const aqx_tlpdb *db, int bi,
                         unsigned char **out, unsigned int *outlen)
{
    tlpdb_block *b;
    uLongf dlen;
    unsigned char *buf;
    if (bi < 0 || bi >= db->block_count) return -1;
    b = &db->blocks[bi];
    buf = (unsigned char *)malloc(b->raw_len ? b->raw_len : 1);
    if (!buf) return -1;
    dlen = (uLongf)b->raw_len;
    if (uncompress(buf, &dlen, db->comp_data + b->comp_offset,
                   (uLong)b->comp_len) != Z_OK || dlen != b->raw_len)
    {
        free(buf);
        return -1;
    }
    *out = buf;
    if (outlen) *outlen = (unsigned int)dlen;
    return 0;
}

int aqx_tlpdb_each_file(const aqx_tlpdb *db, int index,
                        int (*cb)(const char *path, void *ud), void *ud)
{
    const aqx_pkg_entry *e;
    int remaining, line_index, bi;
    if (!db || !cb || index < 0 || index >= db->count) return 0;
    e = &db->entries[index];
    if (e->file_count <= 0) return 0;
    remaining = e->file_count;
    line_index = e->file_start;
    bi = 0;
    while (bi < db->block_count &&
           db->blocks[bi].first_line + db->blocks[bi].line_count <= line_index)
        bi++;
    while (bi < db->block_count && remaining > 0)
    {
        unsigned char *raw = NULL;
        unsigned int rawlen = 0;
        size_t pos = 0;
        int local = 0;
        if (inflate_block(db, bi, &raw, &rawlen) != 0) return 0;
        while (pos < rawlen && remaining > 0)
        {
            size_t start = pos;
            size_t n;
            while (pos < rawlen && raw[pos] != '\n') pos++;
            n = pos - start;
            if (pos < rawlen) pos++;
            if (db->blocks[bi].first_line + local >= line_index)
            {
                char *tmp = dup_range((const char *)raw + start, n);
                int stop;
                if (!tmp) { free(raw); return 0; }
                stop = cb(tmp, ud);
                free(tmp);
                remaining--;
                if (stop) { free(raw); return 1; }
            }
            local++;
        }
        free(raw);
        bi++;
    }
    return 0;
}

int aqx_tlpdb_each_dep(const aqx_tlpdb *db, int index,
                       int (*cb)(const char *dep, void *ud), void *ud)
{
    const aqx_pkg_entry *e;
    const char *p;
    int n = 0;
    if (!db || !cb || index < 0 || index >= db->count) return 0;
    e = &db->entries[index];
    p = e->deps;
    if (!p) return 0;
    while (*p)
    {
        const char *nl = strchr(p, '\n');
        size_t len = nl ? (size_t)(nl - p) : strlen(p);
        char *tmp = dup_range(p, len);
        if (!tmp) break;
        n++;
        if (cb(tmp, ud)) { free(tmp); break; }
        free(tmp);
        if (!nl) break;
        p = nl + 1;
    }
    return n;
}

static int entry_matches_meta(const aqx_pkg_entry *e,
                              const char *query, size_t qlen)
{
    if (e->name && contains_ci(e->name, strlen(e->name), query, qlen))
        return 1;
    if (e->shortdesc &&
        contains_ci(e->shortdesc, strlen(e->shortdesc), query, qlen))
        return 1;
    if (e->category &&
        contains_ci(e->category, strlen(e->category), query, qlen))
        return 1;
    return 0;
}

typedef struct
{
    int idx;
    int score;
    int order;
} tlpdb_hit;

static int search_score(const aqx_pkg_entry *e, const char *query, size_t qlen)
{
    size_t nlen;
    if (!e || !query || qlen == 0) return 0;
    if (e->name)
    {
        nlen = strlen(e->name);
        if (nlen == qlen && streq_ci(e->name, query)) return 0;
        if (nlen >= qlen && contains_ci(e->name, qlen, query, qlen) &&
            ascii_lower((unsigned char)e->name[0]) ==
            ascii_lower((unsigned char)query[0]))
            return 1;
        if (contains_ci(e->name, nlen, query, qlen)) return 2;
    }
    if (e->shortdesc &&
        contains_ci(e->shortdesc, strlen(e->shortdesc), query, qlen))
        return 3;
    if (e->category &&
        contains_ci(e->category, strlen(e->category), query, qlen))
        return 3;
    return 4;
}

static int cmp_hit(const void *a, const void *b)
{
    const tlpdb_hit *ha = (const tlpdb_hit *)a;
    const tlpdb_hit *hb = (const tlpdb_hit *)b;
    if (ha->score != hb->score) return ha->score - hb->score;
    return ha->order - hb->order;
}

int aqx_tlpdb_search(const aqx_tlpdb *db, const char *query,
                     int include_internal, int *out, int maxout)
{
    unsigned char *seen;
    size_t qlen;
    int i, n = 0;
    if (!db || !out || maxout <= 0) return 0;
    if (!query) query = "";
    qlen = strlen(query);
    seen = (unsigned char *)calloc((size_t)db->count, 1);
    if (!seen) return 0;
    if (qlen == 0)
    {
        for (i = 0; i < db->count && n < maxout; i++)
        {
            if (!include_internal &&
                (db->entries[i].flags & AQX_PKG_FLAG_INTERNAL))
                continue;
            out[n++] = i;
        }
        free(seen);
        return n;
    }
    for (i = 0; i < db->count; i++)
    {
        if (!include_internal &&
            (db->entries[i].flags & AQX_PKG_FLAG_INTERNAL))
            continue;
        if (entry_matches_meta(&db->entries[i], query, qlen))
            seen[i] = 1;
    }
    /* Scan compressed runfile blocks for file-name matches. */
    {
        int pkg = 0;
        int line_index = 0;
        int bi;
        for (bi = 0; bi < db->block_count; bi++)
        {
            unsigned char *raw = NULL;
            unsigned int rawlen = 0;
            size_t pos = 0;
            if (inflate_block(db, bi, &raw, &rawlen) != 0) break;
            while (pos < rawlen)
            {
                size_t start = pos, nlen;
                while (pos < rawlen && raw[pos] != '\n') pos++;
                nlen = pos - start;
                if (pos < rawlen) pos++;
                while (pkg < db->count &&
                       db->entries[pkg].file_start +
                       db->entries[pkg].file_count <= line_index)
                    pkg++;
                if (pkg < db->count && !seen[pkg] &&
                    (include_internal ||
                     !(db->entries[pkg].flags & AQX_PKG_FLAG_INTERNAL)) &&
                    contains_ci((const char *)raw + start, nlen,
                                query, qlen))
                    seen[pkg] = 1;
                line_index++;
            }
            free(raw);
        }
    }
    {
        tlpdb_hit *hits = NULL;
        int hn = 0, hcap = 0;
        for (i = 0; i < db->count; i++)
        {
            if (!seen[i]) continue;
            if (hn >= hcap)
            {
                int ncap = hcap ? hcap * 2 : 256;
                tlpdb_hit *nh = (tlpdb_hit *)realloc(hits,
                                    (size_t)ncap * sizeof(tlpdb_hit));
                if (!nh) break;
                hits = nh;
                hcap = ncap;
            }
            hits[hn].idx = i;
            hits[hn].score = search_score(&db->entries[i], query, qlen);
            hits[hn].order = i;
            hn++;
        }
        if (hn > 1) qsort(hits, (size_t)hn, sizeof(tlpdb_hit), cmp_hit);
        for (i = 0; i < hn && n < maxout; i++)
            out[n++] = hits[i].idx;
        free(hits);
    }
    free(seen);
    return n;
}

int aqx_tlpdb_find_file(const aqx_tlpdb *db, const char *filename)
{
    size_t qlen;
    int pkg = 0, line_index = 0, bi;
    int fallback = -1;
    if (!db || !filename) return -1;
    qlen = strlen(filename);
    /* Accept both full relative path and basename queries. */
    for (bi = 0; bi < db->block_count; bi++)
    {
        unsigned char *raw = NULL;
        unsigned int rawlen = 0;
        size_t pos = 0;
        if (inflate_block(db, bi, &raw, &rawlen) != 0) break;
        while (pos < rawlen)
        {
            size_t start = pos, nlen;
            const char *path, *base;
            size_t blen;
            while (pos < rawlen && raw[pos] != '\n') pos++;
            nlen = pos - start;
            if (pos < rawlen) pos++;
            path = (const char *)raw + start;
            while (pkg < db->count &&
                   db->entries[pkg].file_start +
                   db->entries[pkg].file_count <= line_index)
                pkg++;
            if (pkg < db->count && (int)nlen == (int)qlen &&
                strncmp(path, filename, qlen) == 0)
            {
                int r = pkg;
                free(raw);
                return r;
            }
            base = path;
            {
                size_t k;
                for (k = nlen; k > 0; k--)
                    if (path[k - 1] == '/') { base = path + k; break; }
                blen = nlen - (size_t)(base - path);
            }
            if (pkg < db->count && fallback < 0 && blen == qlen &&
                strncmp(base, filename, qlen) == 0)
                fallback = pkg;
            line_index++;
        }
        free(raw);
    }
    return fallback;
}

/* --------------------- CTAN caption JSON merging ------------------------- */

static int json_string(const char **pp, const char *end, char *out, size_t outsz)
{
    const char *p = *pp;
    size_t o = 0;
    if (p >= end || *p != '"') return -1;
    p++;
    while (p < end && *p != '"')
    {
        unsigned char c = (unsigned char)*p++;
        if (c == '\\' && p < end)
        {
            c = (unsigned char)*p++;
            if (c == 'n') c = '\n';
            else if (c == 'r') c = '\r';
            else if (c == 't') c = '\t';
            else if (c == 'u' && p + 3 < end)
            {
                if (p[0] == '0' && p[1] == '0' && p[2] == '2' && p[3] == 'f')
                    c = '/';
                p += 4;
            }
        }
        if (o + 1 < outsz) out[o++] = (char)c;
    }
    if (p >= end || *p != '"') return -1;
    out[o] = 0;
    *pp = p + 1;
    return 0;
}

static void clean_caption(char *s)
{
    char *r = s, *w = s;
    int tag = 0;
    while (*r)
    {
        if (*r == '<') { tag = 1; r++; continue; }
        if (tag)
        {
            if (*r == '>') tag = 0;
            r++;
            continue;
        }
        if (strncmp(r, "&amp;", 5) == 0)
        {
            *w++ = '&'; r += 5; continue;
        }
        *w++ = *r++;
    }
    *w = 0;
}

int aqx_tlpdb_apply_ctan_json(aqx_tlpdb *db, const char *json, size_t len)
{
    const char *p = json, *end = json + len;
    int applied = 0;
    if (!db || !json) return 0;
    while (p < end)
    {
        char key[256], name[256], cap[1024];
        key[0] = name[0] = cap[0] = 0;
        if (*p == '{')
        {
            const char *q = p + 1;
            const char *objend = q;
            int depth = 1;
            while (objend < end && depth > 0)
            {
                if (*objend == '{') depth++;
                else if (*objend == '}') depth--;
                else if (*objend == '"')
                {
                    char tmp[2048];
                    const char *qq = objend;
                    if (json_string(&qq, end, tmp, sizeof(tmp)) != 0) break;
                    objend = qq;
                    continue;
                }
                objend++;
            }
            while (q < objend - 1)
            {
                char fld[64];
                while (q < objend && *q != '"' && *q != '}') q++;
                if (q >= objend || *q == '}') break;
                if (json_string(&q, objend, fld, sizeof(fld)) != 0) break;
                while (q < objend && *q != ':') q++;
                if (q < objend) q++;
                while (q < objend && (*q == ' ' || *q == '\t' || *q == '\n' ||
                                      *q == '\r' || *q == ',')) q++;
                if (q >= objend) break;
                if (*q == '"')
                {
                    char val[1024];
                    if (json_string(&q, objend, val, sizeof(val)) != 0) break;
                    if (strcmp(fld, "key") == 0) strncpy(key, val, sizeof(key) - 1);
                    else if (strcmp(fld, "name") == 0) strncpy(name, val, sizeof(name) - 1);
                    else if (strcmp(fld, "caption") == 0) strncpy(cap, val, sizeof(cap) - 1);
                }
                else
                {
                    while (q < objend && *q != ',' && *q != '}') q++;
                }
            }
            if (cap[0])
            {
                int idx = -1;
                clean_caption(cap);
                if (key[0]) idx = aqx_tlpdb_find(db, key);
                if (idx < 0 && name[0]) idx = aqx_tlpdb_find(db, name);
                if (idx >= 0)
                {
                    free(db->entries[idx].shortdesc);
                    db->entries[idx].shortdesc = dup_cstr(cap);
                    applied++;
                }
            }
            p = objend;
        }
        else
            p++;
    }
    return applied;
}
