/* Integration test: source-aware SyncTeX forward search through lists
 * (enumerate/itemize) and \[ ... \] display math. */
#include <math.h>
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

static int forward_line(aqx_sync *sync, const char *base,
                        const char *source, size_t source_len,
                        int line, int *page, float *x, float *y)
{
    *page = -1;
    *x = *y = -1.0f;
    return aqx_sync_forward_source(sync, base, source, source_len,
                                   line, 0, page, x, y);
}

int main(int argc, char **argv)
{
    const char *engine, *doc, *texmf, *base;
    unsigned char *source;
    size_t source_len;
    aqx_compile_result r;
    aqx_sync *sync;
    int page;
    float x, y;
    float y_item1 = 0, y_item2 = 0, y_item3 = 0, y_after_list = 0;
    float y_eq1_open = 0, y_eq1_body = 0, y_eq1_close = 0, y_after_eq1 = 0;
    float y_bullet1 = 0, y_bullet2 = 0, y_eq2_open = 0, y_eq2_body = 0;
    float y_eq2_close = 0, y_end = 0;
    float y_desc1 = 0, y_desc2 = 0, y_final = 0;
    int ok;

#define GET(line, var) \
    do { \
        ok = forward_line(sync, base, (const char *)source, source_len, \
                          (line), &page, &x, &(var)); \
        if (!ok || page != 0 || (var) <= 0.0f) { \
            printf("FAIL line %d maps on page 0 (ret=%d page=%d y=%.2f)\n", \
                   (line), ok, page, (var)); \
            failures++; \
        } \
    } while (0)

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
        printf("FAIL list/math compile: %s\n",
               r.error ? r.error : "(no synctex)");
        free(source);
        return 1;
    }
    sync = aqx_sync_new(r.synctex, r.synctex_len, r.tex_scale);
    expect(sync != NULL, "list/math synctex parses");
    if (sync)
    {
        GET(6, y_item1);
        GET(7, y_item2);
        GET(8, y_item3);
        GET(10, y_after_list);
        expect(y_item2 > y_item1 + 0.5f &&
               y_item3 > y_item2 + 0.5f &&
               y_after_list > y_item3 + 0.5f,
               "enumerate items map to distinct increasing visual rows");

        GET(11, y_eq1_open);
        GET(12, y_eq1_body);
        GET(13, y_eq1_close);
        GET(14, y_after_eq1);
        expect(fabsf(y_eq1_open - y_eq1_close) < 1.0f &&
               fabsf(y_eq1_body - y_eq1_close) < 1.0f,
               "entire \\[ ... \\] block maps to the display equation row");
        expect(y_eq1_close > y_after_list + 0.5f &&
               y_after_eq1 > y_eq1_close + 0.5f,
               "text before/after \\[ ... \\] brackets maps on either side");

        GET(16, y_bullet1);
        GET(17, y_bullet2);
        expect(y_bullet1 > y_after_eq1 + 0.5f &&
               y_bullet2 > y_bullet1 + 0.5f,
               "itemize items map to distinct increasing visual rows");

        GET(19, y_eq2_open);
        GET(20, y_eq2_body);
        GET(21, y_eq2_close);
        GET(22, y_end);
        expect(fabsf(y_eq2_open - y_eq2_close) < 1.0f &&
               fabsf(y_eq2_body - y_eq2_close) < 1.0f,
               "second \\[ ... \\] block maps to its equation row");
        expect(y_eq2_close > y_bullet2 + 0.5f &&
               y_end > y_eq2_close + 0.5f,
               "itemize followed by display math maps in order");

        GET(24, y_desc1);
        GET(25, y_desc2);
        GET(27, y_final);
        expect(y_desc1 > y_end + 0.5f &&
               y_desc2 > y_desc1 + 0.5f &&
               y_final > y_desc2 + 0.5f,
               "description items and following text map in order");
        aqx_sync_free(sync);
    }
    aqx_compile_result_free(&r);
    free(source);
    aqx_compile_shutdown();
    if (failures)
    {
        printf("%d list/math sync test(s) failed\n", failures);
        return 1;
    }
    printf("all list/math sync tests passed\n");
    return 0;
}
