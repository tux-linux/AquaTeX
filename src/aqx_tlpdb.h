/*
 * aqx_tlpdb.h -- compact parser/index for TeX Live's texlive.tlpdb.
 *
 * Package metadata and dependency lists stay in memory as small strings.
 * The large runfile path index (hundreds of thousands of paths) is kept
 * zlib-compressed in 64 KiB blocks in memory; searches and dependency checks
 * inflate one block at a time, keeping persistent RAM to roughly 2-3 MB
 * instead of 12+ MB.
 */
#ifndef AQX_TLPDB_H
#define AQX_TLPDB_H

#include <stddef.h>

typedef struct
{
    char *name;
    char *category;
    char *shortdesc;
    char *deps;              /* newline-separated plain dependency names */
    int revision;
    int containersize;
    int docsize;
    int srcsize;
    int file_start;          /* first runfile line index */
    int file_count;          /* number of runfiles */
    unsigned int flags;
} aqx_pkg_entry;

#define AQX_PKG_FLAG_EXECUTE     0x01u
#define AQX_PKG_FLAG_POSTACTION  0x02u
#define AQX_PKG_FLAG_BINFILES    0x04u
#define AQX_PKG_FLAG_SCRIPTS     0x08u
#define AQX_PKG_FLAG_INTERNAL    0x10u

typedef struct aqx_tlpdb aqx_tlpdb;

aqx_tlpdb *aqx_tlpdb_parse(const char *data, size_t len, char **error);
void aqx_tlpdb_free(aqx_tlpdb *db);
int aqx_tlpdb_count(const aqx_tlpdb *db);
const aqx_pkg_entry *aqx_tlpdb_get(const aqx_tlpdb *db, int index);
int aqx_tlpdb_find(const aqx_tlpdb *db, const char *name);

/* Merge CTAN package captions from the cached ctan.org JSON list.  Returns
   number of captions applied. */
int aqx_tlpdb_apply_ctan_json(aqx_tlpdb *db, const char *json, size_t len);

/* Returns number of matching package indexes written to out[0..maxout-1]
   in catalog order.  Matches package name, short description, category and
   runfile paths (case-insensitive substring). */
int aqx_tlpdb_search(const aqx_tlpdb *db, const char *query,
                     int include_internal, int *out, int maxout);

/* Find the package owning a runfile (exact path match or basename match).
   Returns package index or -1. */
int aqx_tlpdb_find_file(const aqx_tlpdb *db, const char *filename);

/* Iterate newline-separated dependency names (callback returns nonzero to
   stop).  Returns number visited. */
int aqx_tlpdb_each_dep(const aqx_tlpdb *db, int index,
                       int (*cb)(const char *dep, void *ud), void *ud);

/* Iterate runfiles of one package.  Callback returns nonzero to stop. */
int aqx_tlpdb_each_file(const aqx_tlpdb *db, int index,
                        int (*cb)(const char *path, void *ud), void *ud);

#endif /* AQX_TLPDB_H */
