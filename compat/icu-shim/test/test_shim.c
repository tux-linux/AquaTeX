/*
 * Host-side smoke test for the AquaTeX ICU shim.
 *
 * Build and run on the development machine:
 *   cc -std=c89 -I../include test_shim.c ../src/icu_shim.c -o test_shim
 *   ./test_shim
 */
#include <stdio.h>
#include <string.h>

#include <unicode/ucnv.h>
#include <unicode/ubrk.h>
#include <unicode/ubidi.h>

static int failures = 0;

static void check(int cond, const char *what)
{
    if (!cond) {
        fprintf(stderr, "FAIL: %s\n", what);
        failures++;
    }
}

int main(void)
{
    UErrorCode err = U_ZERO_ERROR;
    UConverter *cnv;
    UChar u16[64];
    char out[128];
    int32_t n, m;

    /* UTF-8 -> UTF-16 -> UTF-8 round trip (Latin-1, Euro, surrogate pair). */
    {
        const char *src = "h\xC3\xA9llo \xE2\x82\xAC \xF0\x9F\x98\x80";
        cnv = ucnv_open("UTF-8", &err);
        check(cnv != NULL && err == 0, "open UTF-8");
        n = ucnv_toUChars(cnv, u16, 64, src, -1, &err);
        check(n == 10, "UTF-8 decoded length (10 UTF-16 units)");
        m = ucnv_fromUChars(cnv, out, sizeof(out), u16, n, &err);
        check(m > 0 && strcmp(out, src) == 0, "UTF-8 round trip");
        ucnv_close(cnv);
    }

    /* MacRoman round trip. */
    {
        const char *src = "caf\x8E \xA5";  /* e-acute, bullet */
        cnv = ucnv_open("macintosh", &err);
        check(cnv != NULL, "open macintosh");
        n = ucnv_toUChars(cnv, u16, 64, src, -1, &err);
        check(n == 6 && u16[3] == 0x00E9 && u16[5] == 0x2022,
              "MacRoman decoding");
        m = ucnv_fromUChars(cnv, out, sizeof(out), u16, n, &err);
        check(m == 6 && memcmp(out, src, 6) == 0, "MacRoman round trip");
        ucnv_close(cnv);
    }

    /* Latin-1 and unknown converter. */
    {
        cnv = ucnv_open("ISO-8859-1", &err);
        check(cnv != NULL, "open latin1");
        n = ucnv_toUChars(cnv, u16, 64, "caf\xE9", -1, &err);
        check(n == 4 && u16[3] == 0x00E9, "latin1 decoding");
        ucnv_close(cnv);

        err = U_ZERO_ERROR;
        cnv = ucnv_open("no-such-encoding", &err);
        check(cnv == NULL && err != 0, "unknown encoding rejected");
    }

    /* UTF-32 native-endian conversion via ucnv_toAlgorithmic. */
    {
        char u32[16];
        unsigned long cp;
        cnv = ucnv_open("UTF-8", &err);
        n = ucnv_toAlgorithmic(UCNV_UTF32_NativeEndian, cnv,
                               u32, sizeof(u32), "\xC3\xA9", 2, &err);
        check(n == 4, "UTF-32 byte count");
        memcpy(&cp, u32, 4);
        check(cp == 0x00E9, "UTF-32 code point");
        ucnv_close(cnv);
    }

    /* Line break iterator: breaks after spaces and at end. */
    {
        UBreakIterator *bi;
        UChar text[8];
        const char *src = "ab cd";
        int32_t i;

        cnv = ucnv_open("UTF-8", &err);
        n = ucnv_toUChars(cnv, text, 8, src, -1, &err);
        ucnv_close(cnv);

        bi = ubrk_open(UBRK_LINE, "en", text, n, &err);
        check(bi != NULL, "ubrk open");
        i = ubrk_next(bi);
        check(i == 3, "first line break after space");
        i = ubrk_next(bi);
        check(i == 5, "second line break at end");
        i = ubrk_next(bi);
        check(i == UBRK_DONE, "iterator finished");
        ubrk_close(bi);
    }

    /* Bidi stub: one LTR run covering the text. */
    {
        UBiDi *bidi = ubidi_open();
        UChar text[4] = { 'a', 'b', 'c', 0 };
        int32_t start = -1, len = -1;

        ubidi_setPara(bidi, text, 3, UBIDI_DEFAULT_LTR, NULL, &err);
        check(ubidi_getDirection(bidi) == UBIDI_LTR, "bidi direction");
        check(ubidi_countRuns(bidi, &err) == 1, "bidi run count");
        check(ubidi_getVisualRun(bidi, 0, &start, &len) == UBIDI_LTR &&
              start == 0 && len == 3, "bidi visual run");
        ubidi_close(bidi);
    }

    if (failures == 0)
        printf("icu shim: all tests passed\n");
    else
        printf("icu shim: %d failure(s)\n", failures);
    return failures != 0;
}
