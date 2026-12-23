/*
 * aqx_pkg.h -- native package tree helpers: xz decompression, tar.xz
 * extraction, ls-R regeneration and bundled-tree path lookup.
 */
#ifndef AQX_PKG_H
#define AQX_PKG_H

#include <stddef.h>

typedef struct
{
    char **files;            /* relative paths extracted by this call */
    int count;
    int format_affected;     /* installed files under tex/ or web2c/ */
    int has_binaries;        /* archive included bin/ or binary files */
    int has_scripts;         /* archive included executable/script files */
} aqx_extract_result;

void aqx_extract_result_free(aqx_extract_result *r);

int aqx_pkg_mkdir_p(const char *path, int mode);
int aqx_pkg_rmdir_empty(const char *path);

/* Decompress an .xz file to dest.  Returns 0 on success. */
int aqx_xz_decompress_file(const char *src, const char *dest, char **error);

/* Decompress and extract a .tar.xz into dest_root.  Paths are validated to
   stay under dest_root.  tlpkg/ metadata is skipped; doc/ and source/ are
   skipped unless allow_doc_source is nonzero. */
int aqx_pkg_extract_archive(const char *archive_path, const char *dest_root,
                            int allow_doc_source, aqx_extract_result *out,
                            char **error);

/* Regenerate <root>/ls-R from the current files under root. */
int aqx_pkg_regen_lsr(const char *root, char **error);

/* Remove files listed (relative to root) and prune empty parent dirs. */
int aqx_pkg_remove_files(const char *root, char **files, int count,
                         char **error);

/* Set of relative file paths loaded from a tree's ls-R database. */
typedef struct aqx_pathset aqx_pathset;
aqx_pathset *aqx_pathset_load_lsr(const char *root);
int aqx_pathset_contains(const aqx_pathset *set, const char *relpath);
void aqx_pathset_free(aqx_pathset *set);

#endif /* AQX_PKG_H */
