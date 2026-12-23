/* Integration test: source-aware SyncTeX forward search around align*. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "aqx_compile.h"
#include "aqx_sync.h"

static int failures = 0;

static void expect(int ok, const char *what)
{
    if (ok)
        printf("ok %s\n", what);
    else
    {
        printf("FAIL %s\n", what);
        failures++;
    }
}

static unsigned char *read_file(const char *path, size_t *out_len)
{
    FILE *f = fopen(path, "rb");
    long sz;
    unsigned char *buf;
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    sz = ftell(f);
    rewind(f);
    if (sz < 0) { fclose(f); return NULL; }
    buf = (unsigned char *)malloc((size_t)sz + 1);
    if (!buf) { fclose(f); return NULL; }
    if (fread(buf, 1, (size_t)sz, f) != (size_t)sz)
    {
        free(buf); fclose(f); return NULL;
    }
    fclose(f);
    buf[sz] = 0;
    *out_len = (size_t)sz;
    return buf;
}

int main(int argc, char **argv)
{
    const char *engine, *doc, *texmf, *base;
    unsigned char *source;
    size_t source_len;
    aqx_compile_result r;
    aqx_sync *sync;
    int i, page, ret;
    float y[4], x[4], typ;
    static const int lines[4] = {5, 6, 7, 9};
    static const char *const names[4] = {
        "align row 1 maps", "align row 2 maps",
        "align row 3 maps", "line after align maps"
    };

    if (argc < 4)
    {
        fprintf(stderr, "usage: %s engine doc.tex texmf\n", argv[0]);
        return 2;
    }
    engine = argv[1];
    doc = argv[2];
    texmf = argv[3];
    base = strrchr(doc, '/');
    base = base ? base + 1 : doc;
    source = read_file(doc, &source_len);
    if (!source) { perror(doc); return 1; }
    memset(&r, 0, sizeof(r));
    if (aqx_compile(engine, doc, doc, source, source_len, texmf, &r) != 0 ||
        !r.ok || !r.synctex)
    {
        printf("FAIL align compile: %s\n", r.error ? r.error : "(no synctex)");
        free(source);
        return 1;
    }
    sync = aqx_sync_new(r.synctex, r.synctex_len, r.tex_scale);
    expect(sync != NULL, "align synctex parses");
    if (sync)
    {
        for (i = 0; i < 4; i++)
        {
            page = -1;
            x[i] = y[i] = -1.0f;
            {
                int ret = aqx_sync_forward_source(sync, base,
                        (const char *)source, source_len, lines[i], 0,
                        &page, &x[i], &y[i]);
                expect(ret == 1 && page == 0, names[i]);
            }
        }
        expect(y[0] > 0.0f && y[1] > y[0] + 0.5f && y[2] > y[1] + 0.5f,
               "align rows map to distinct increasing visual rows");
        expect(y[3] > y[2] + 0.5f,
               "trailing text maps below the align block");
        /* With the preview on page 2, page-1 align rows and trailing text
           must still resolve to page 1 (not stay on page 2). */
        for (i = 0; i < 4; i++)
        {
            page = 1;
            typ = -1.0f;
            ret = aqx_sync_forward_source(sync, base,
                    (const char *)source, source_len, lines[i], 1,
                    &page, &x[i], &typ);
            expect(ret == 1 && page == 0 && typ > 0.0f,
                   "page-1 align source resolves from page-2 preview");
        }
        page = 1;
        typ = -1.0f;
        ret = aqx_sync_forward_source(sync, base,
                (const char *)source, source_len, 9, 1, &page, &x[0], &typ);
        expect(ret == 1 && page == 0 && typ > y[2] + 0.5f,
               "trailing text resolves to page 1 from page-2 preview");
        page = -1;
        typ = -1.0f;
        ret = aqx_sync_forward_source(sync, base,
                (const char *)source, source_len, 12, 0, &page, &x[0], &typ);
        expect(ret == 1 && page == 1 && typ > 0.0f,
               "page-2 text resolves from page-1 preview");
        page = -1;
        typ = -1.0f;
        ret = aqx_sync_forward_source(sync, base,
                (const char *)source, source_len, 12, 1, &page, &x[0], &typ);
        expect(ret == 1 && page == 1 && typ > 0.0f,
               "page-2 text resolves from page-2 preview");
        aqx_sync_free(sync);
    }
    aqx_compile_result_free(&r);
    free(source);
    aqx_compile_shutdown();
    if (failures)
    {
        printf("%d align sync test(s) failed\n", failures);
        return 1;
    }
    printf("all align sync tests passed\n");
    return 0;
}
