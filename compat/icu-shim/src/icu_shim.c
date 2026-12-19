/*
 * Minimal ICU replacement for Mac OS X 10.1 (Puma).
 *
 * This is a small, C89-clean implementation of the ICU entry points used by
 * TeXpresso's XeTeX engine: character conversion (ucnv), a simple line-break
 * iterator (ubrk) and a single-run bidi stub (ubidi).
 *
 * It is intentionally not a general Unicode library. The engine performs its
 * own normalization and shaping elsewhere; this shim only bridges file
 * encodings and the few ICU helpers XeTeX calls.
 */

#include <stdlib.h>
#include <string.h>

#include <unicode/umachine.h>
#include <unicode/utypes.h>
#include <unicode/ucnv.h>
#include <unicode/ubrk.h>
#include <unicode/ubidi.h>

/* ------------------------------------------------------------------ */
/* MacRoman upper half (0x80-0xFF); lower half is ASCII.               */
/* ------------------------------------------------------------------ */

static const unsigned short macroman_high[128] = {
    0x00C4, 0x00C5, 0x00C7, 0x00C9, 0x00D1, 0x00D6, 0x00DC, 0x00E1,
    0x00E0, 0x00E2, 0x00E4, 0x00E3, 0x00E5, 0x00E7, 0x00E9, 0x00E8,
    0x00EA, 0x00EB, 0x00ED, 0x00EC, 0x00EE, 0x00EF, 0x00F1, 0x00F3,
    0x00F2, 0x00F4, 0x00F6, 0x00F5, 0x00FA, 0x00F9, 0x00FB, 0x00FC,
    0x2020, 0x00B0, 0x00A2, 0x00A3, 0x00A7, 0x2022, 0x00B6, 0x00DF,
    0x00AE, 0x00A9, 0x2122, 0x00B4, 0x00A8, 0x2260, 0x00C6, 0x00D8,
    0x221E, 0x00B1, 0x2264, 0x2265, 0x00A5, 0x00B5, 0x2202, 0x2211,
    0x220F, 0x03C0, 0x222B, 0x00AA, 0x00BA, 0x03A9, 0x00E6, 0x00F8,
    0x00BF, 0x00A1, 0x00AC, 0x221A, 0x0192, 0x2248, 0x2206, 0x00AB,
    0x00BB, 0x2026, 0x00A0, 0x00C0, 0x00C3, 0x00D5, 0x0152, 0x0153,
    0x2013, 0x2014, 0x201C, 0x201D, 0x2018, 0x2019, 0x00F7, 0x25CA,
    0x00FF, 0x0178, 0x2044, 0x20AC, 0x2039, 0x203A, 0xFB01, 0xFB02,
    0x2021, 0x00B7, 0x201A, 0x201E, 0x2030, 0x00C2, 0x00CA, 0x00C1,
    0x00CB, 0x00C8, 0x00CD, 0x00CE, 0x00CF, 0x00CC, 0x00D3, 0x00D4,
    0xF8FF, 0x00D2, 0x00DA, 0x00DB, 0x00D9, 0x0131, 0x02C6, 0x02DC,
    0x00AF, 0x02D8, 0x02D9, 0x02DA, 0x00B8, 0x02DD, 0x02DB, 0x02C7
};

/* Windows-1252 upper half differs from Latin-1 only in 0x80-0x9F. */
static const unsigned short cp1252_80[32] = {
    0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
    0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178
};

/* ------------------------------------------------------------------ */
/* ucnv                                                               */
/* ------------------------------------------------------------------ */

enum enc_kind {
    ENC_UTF8,
    ENC_UTF16BE,
    ENC_UTF16LE,
    ENC_UTF32BE,
    ENC_UTF32LE,
    ENC_ASCII,
    ENC_LATIN1,
    ENC_MACROMAN,
    ENC_CP1252
};

struct UConverter {
    enum enc_kind kind;
};

/* Compare a converter name ignoring case and punctuation. */
static int name_eq(const char *name, const char *ref)
{
    while (*name && *ref) {
        unsigned char a = (unsigned char) *name++;
        unsigned char b = (unsigned char) *ref++;
        if (a >= 'A' && a <= 'Z') a = (unsigned char) (a - 'A' + 'a');
        if (b >= 'A' && b <= 'Z') b = (unsigned char) (b - 'A' + 'a');
        while (*name && (*name == '-' || *name == '_' || *name == ' ' ||
                         *name == '.' || *name == ':'))
            name++;
        while (*ref && (*ref == '-' || *ref == '_' || *ref == ' ')) ref++;
        if (a != b) return 0;
    }
    while (*name == '-' || *name == '_' || *name == ' ') name++;
    return *name == 0 && *ref == 0;
}

UConverter *ucnv_open(const char *name, UErrorCode *err)
{
    UConverter *cnv;
    enum enc_kind kind;

    if (err) *err = U_ZERO_ERROR;
    if (name == NULL) {
        if (err) *err = U_ILLEGAL_ARGUMENT_ERROR;
        return NULL;
    }

    if (name_eq(name, "UTF-8"))                 kind = ENC_UTF8;
    else if (name_eq(name, "UTF-16"))           kind = U_IS_BIG_ENDIAN ? ENC_UTF16BE : ENC_UTF16LE;
    else if (name_eq(name, "UTF-16BE"))         kind = ENC_UTF16BE;
    else if (name_eq(name, "UTF-16LE"))         kind = ENC_UTF16LE;
    else if (name_eq(name, "UTF-32"))           kind = U_IS_BIG_ENDIAN ? ENC_UTF32BE : ENC_UTF32LE;
    else if (name_eq(name, "UTF-32BE"))         kind = ENC_UTF32BE;
    else if (name_eq(name, "UTF-32LE"))         kind = ENC_UTF32LE;
    else if (name_eq(name, "US-ASCII") || name_eq(name, "ASCII")) kind = ENC_ASCII;
    else if (name_eq(name, "ISO-8859-1") || name_eq(name, "LATIN1") ||
             name_eq(name, "L1"))              kind = ENC_LATIN1;
    else if (name_eq(name, "MACINTOSH") || name_eq(name, "MACROMAN")) kind = ENC_MACROMAN;
    else if (name_eq(name, "WINDOWS-1252") || name_eq(name, "CP1252")) kind = ENC_CP1252;
    else {
        if (err) *err = U_MISSING_RESOURCE_ERROR;
        return NULL;
    }

    cnv = (UConverter *) malloc(sizeof(*cnv));
    if (cnv == NULL) {
        if (err) *err = U_MEMORY_ALLOCATION_ERROR;
        return NULL;
    }
    cnv->kind = kind;
    return cnv;
}

void ucnv_close(UConverter *cnv)
{
    free(cnv);
}

static int emit_utf16(UChar *dest, int32_t cap, int32_t *n, unsigned long cp)
{
    if (cp < 0x10000UL) {
        if (*n >= cap) return 0;
        dest[(*n)++] = (UChar) cp;
    } else {
        if (*n + 1 >= cap) return 0;
        cp -= 0x10000UL;
        dest[(*n)++] = (UChar) (0xD800UL + (cp >> 10));
        dest[(*n)++] = (UChar) (0xDC00UL + (cp & 0x3FFUL));
    }
    return 1;
}

/* Returns 1 on success, 0 on malformed input. */
static int decode_to_utf16(enum enc_kind kind, const unsigned char *src,
                           int32_t len, UChar *dest, int32_t cap, int32_t *out)
{
    int32_t i = 0;
    *out = 0;

    switch (kind) {
    case ENC_UTF8:
        while (i < len) {
            unsigned long cp;
            unsigned char c = src[i++];
            if (c < 0x80) cp = c;
            else if ((c & 0xE0) == 0xC0 && i < len) {
                cp = ((unsigned long) (c & 0x1F) << 6) | (src[i++] & 0x3F);
            } else if ((c & 0xF0) == 0xE0 && i + 1 < len) {
                cp = ((unsigned long) (c & 0x0F) << 12) |
                     ((unsigned long) (src[i] & 0x3F) << 6) | (src[i + 1] & 0x3F);
                i += 2;
            } else if ((c & 0xF8) == 0xF0 && i + 2 < len) {
                cp = ((unsigned long) (c & 0x07) << 18) |
                     ((unsigned long) (src[i] & 0x3F) << 12) |
                     ((unsigned long) (src[i + 1] & 0x3F) << 6) | (src[i + 2] & 0x3F);
                i += 3;
            } else {
                return 0;
            }
            if (!emit_utf16(dest, cap, out, cp)) return 0;
        }
        return 1;

    case ENC_UTF16BE:
    case ENC_UTF16LE:
        if (len & 1) return 0;
        while (i + 1 < len) {
            unsigned v = (unsigned char) src[i];
            unsigned w = (unsigned char) src[i + 1];
            UChar u = (kind == ENC_UTF16BE) ? (UChar) ((v << 8) | w)
                                           : (UChar) ((w << 8) | v);
            if (*out >= cap) return 0;
            dest[(*out)++] = u;
            i += 2;
        }
        return 1;

    case ENC_UTF32BE:
    case ENC_UTF32LE:
        if (len & 3) return 0;
        while (i + 3 < len) {
            unsigned long cp;
            unsigned char b0 = src[i], b1 = src[i + 1], b2 = src[i + 2], b3 = src[i + 3];
            if (kind == ENC_UTF32BE)
                cp = ((unsigned long) b0 << 24) | ((unsigned long) b1 << 16) | ((unsigned long) b2 << 8) | b3;
            else
                cp = ((unsigned long) b3 << 24) | ((unsigned long) b2 << 16) | ((unsigned long) b1 << 8) | b0;
            if (!emit_utf16(dest, cap, out, cp)) return 0;
            i += 4;
        }
        return 1;

    case ENC_ASCII:
        while (i < len) {
            if (src[i] >= 0x80) return 0;
            if (*out >= cap) return 0;
            dest[(*out)++] = src[i++];
        }
        return 1;

    case ENC_LATIN1:
        while (i < len) {
            if (*out >= cap) return 0;
            dest[(*out)++] = src[i++];
        }
        return 1;

    case ENC_MACROMAN:
        while (i < len) {
            unsigned char b = src[i++];
            if (*out >= cap) return 0;
            dest[(*out)++] = (b < 0x80) ? b : macroman_high[b - 0x80];
        }
        return 1;

    case ENC_CP1252:
        while (i < len) {
            unsigned char b = src[i++];
            unsigned short u;
            if (b < 0x80) u = b;
            else if (b < 0xA0) u = cp1252_80[b - 0x80];
            else u = b;
            if (*out >= cap) return 0;
            dest[(*out)++] = u;
        }
        return 1;
    }
    return 0;
}

int32_t ucnv_toUChars(UConverter *cnv, UChar *dest, int32_t destCapacity,
                      const char *src, int32_t srcLength, UErrorCode *err)
{
    int32_t out = 0;
    int ok;

    if (err) *err = U_ZERO_ERROR;
    if (cnv == NULL || src == NULL || dest == NULL || destCapacity < 0) {
        if (err) *err = U_ILLEGAL_ARGUMENT_ERROR;
        return 0;
    }
    if (srcLength < 0) srcLength = (int32_t) strlen(src);

    ok = decode_to_utf16(cnv->kind, (const unsigned char *) src, srcLength,
                         dest, destCapacity, &out);
    if (!ok && out == 0 && err) {
        /* Distinguish overflow from malformed input as well as we can. */
        *err = U_INVALID_CHAR_FOUND;
    }
    return out;
}

static int emit_byte(enum enc_kind kind, char *dest, int32_t cap, int32_t *n,
                     unsigned long cp)
{
    switch (kind) {
    case ENC_UTF8:
        if (cp < 0x80) {
            if (*n >= cap) return 0;
            dest[(*n)++] = (char) cp;
        } else if (cp < 0x800) {
            if (*n + 1 >= cap) return 0;
            dest[(*n)++] = (char) (0xC0 | (cp >> 6));
            dest[(*n)++] = (char) (0x80 | (cp & 0x3F));
        } else if (cp < 0x10000) {
            if (*n + 2 >= cap) return 0;
            dest[(*n)++] = (char) (0xE0 | (cp >> 12));
            dest[(*n)++] = (char) (0x80 | ((cp >> 6) & 0x3F));
            dest[(*n)++] = (char) (0x80 | (cp & 0x3F));
        } else {
            if (*n + 3 >= cap) return 0;
            dest[(*n)++] = (char) (0xF0 | (cp >> 18));
            dest[(*n)++] = (char) (0x80 | ((cp >> 12) & 0x3F));
            dest[(*n)++] = (char) (0x80 | ((cp >> 6) & 0x3F));
            dest[(*n)++] = (char) (0x80 | (cp & 0x3F));
        }
        return 1;
    case ENC_UTF16BE:
    case ENC_UTF16LE:
        if (cp >= 0x10000) return 0;
        if (*n + 1 >= cap) return 0;
        if (kind == ENC_UTF16BE) {
            dest[(*n)++] = (char) ((cp >> 8) & 0xFF);
            dest[(*n)++] = (char) (cp & 0xFF);
        } else {
            dest[(*n)++] = (char) (cp & 0xFF);
            dest[(*n)++] = (char) ((cp >> 8) & 0xFF);
        }
        return 1;
    case ENC_UTF32BE:
    case ENC_UTF32LE:
        if (*n + 3 >= cap) return 0;
        if (kind == ENC_UTF32BE) {
            dest[(*n)++] = (char) ((cp >> 24) & 0xFF);
            dest[(*n)++] = (char) ((cp >> 16) & 0xFF);
            dest[(*n)++] = (char) ((cp >> 8) & 0xFF);
            dest[(*n)++] = (char) (cp & 0xFF);
        } else {
            dest[(*n)++] = (char) (cp & 0xFF);
            dest[(*n)++] = (char) ((cp >> 8) & 0xFF);
            dest[(*n)++] = (char) ((cp >> 16) & 0xFF);
            dest[(*n)++] = (char) ((cp >> 24) & 0xFF);
        }
        return 1;
    case ENC_ASCII:
        if (cp >= 0x80 || *n >= cap) return 0;
        dest[(*n)++] = (char) cp;
        return 1;
    case ENC_LATIN1:
        if (cp > 0xFF || *n >= cap) return 0;
        dest[(*n)++] = (char) cp;
        return 1;
    case ENC_MACROMAN: {
        int i;
        if (cp < 0x80) {
            if (*n >= cap) return 0;
            dest[(*n)++] = (char) cp;
            return 1;
        }
        for (i = 0; i < 128; i++)
            if (macroman_high[i] == cp) {
                if (*n >= cap) return 0;
                dest[(*n)++] = (char) (0x80 + i);
                return 1;
            }
        return 0;
    }
    case ENC_CP1252: {
        int i;
        if (cp < 0x80) {
            if (*n >= cap) return 0;
            dest[(*n)++] = (char) cp;
            return 1;
        }
        if (cp >= 0xA0 && cp <= 0xFF) {
            if (*n >= cap) return 0;
            dest[(*n)++] = (char) cp;
            return 1;
        }
        for (i = 0; i < 32; i++)
            if (cp1252_80[i] == cp) {
                if (*n >= cap) return 0;
                dest[(*n)++] = (char) (0x80 + i);
                return 1;
            }
        return 0;
    }
    }
    return 0;
}

int32_t ucnv_fromUChars(UConverter *cnv, char *dest, int32_t destCapacity,
                        const UChar *src, int32_t srcLength, UErrorCode *err)
{
    int32_t i = 0, out = 0;

    if (err) *err = U_ZERO_ERROR;
    if (cnv == NULL || src == NULL || dest == NULL || destCapacity < 0) {
        if (err) *err = U_ILLEGAL_ARGUMENT_ERROR;
        return 0;
    }
    if (srcLength < 0) {
        srcLength = 0;
        while (src[srcLength] != 0) srcLength++;
    }

    while (i < srcLength) {
        unsigned long cp = src[i++];
        if (cp >= 0xD800 && cp <= 0xDBFF && i < srcLength &&
            src[i] >= 0xDC00 && src[i] <= 0xDFFF) {
            cp = 0x10000UL + ((cp - 0xD800UL) << 10) + (src[i] - 0xDC00UL);
            i++;
        }
        if (!emit_byte(cnv->kind, dest, destCapacity, &out, cp)) {
            if (err) *err = U_BUFFER_OVERFLOW_ERROR;
            break;
        }
    }
    return out;
}

int32_t ucnv_toAlgorithmic(UConverterType type, UConverter *cnv,
                           char *dest, int32_t destCapacity,
                           const char *src, int32_t srcLength,
                           UErrorCode *err)
{
    UChar *tmp;
    int32_t n, i, out = 0;
    int big;
    int32_t tmpCap;

    if (err) *err = U_ZERO_ERROR;
    if (cnv == NULL || src == NULL || dest == NULL) {
        if (err) *err = U_ILLEGAL_ARGUMENT_ERROR;
        return 0;
    }
    if (srcLength < 0) srcLength = (int32_t) strlen(src);

    if (type != UCNV_UTF32_BigEndian && type != UCNV_UTF32_LittleEndian) {
        if (err) *err = U_UNSUPPORTED_ERROR;
        return 0;
    }
    big = (type == UCNV_UTF32_BigEndian);

    tmpCap = srcLength + 1;
    tmp = (UChar *) malloc((size_t) tmpCap * sizeof(UChar));
    if (tmp == NULL) {
        if (err) *err = U_MEMORY_ALLOCATION_ERROR;
        return 0;
    }

    n = ucnv_toUChars(cnv, tmp, tmpCap, src, srcLength, err);
    if (U_FAILURE(*err)) {
        free(tmp);
        return 0;
    }

    for (i = 0; i < n; i++) {
        unsigned long cp = tmp[i];
        if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < n &&
            tmp[i + 1] >= 0xDC00 && tmp[i + 1] <= 0xDFFF) {
            cp = 0x10000UL + ((cp - 0xD800UL) << 10) + (tmp[i + 1] - 0xDC00UL);
            i++;
        }
        if (out + 4 > destCapacity) {
            if (err) *err = U_BUFFER_OVERFLOW_ERROR;
            break;
        }
        if (big) {
            dest[out++] = (char) ((cp >> 24) & 0xFF);
            dest[out++] = (char) ((cp >> 16) & 0xFF);
            dest[out++] = (char) ((cp >> 8) & 0xFF);
            dest[out++] = (char) (cp & 0xFF);
        } else {
            dest[out++] = (char) (cp & 0xFF);
            dest[out++] = (char) ((cp >> 8) & 0xFF);
            dest[out++] = (char) ((cp >> 16) & 0xFF);
            dest[out++] = (char) ((cp >> 24) & 0xFF);
        }
    }

    free(tmp);
    return out;
}

/* ------------------------------------------------------------------ */
/* ubrk                                                               */
/* ------------------------------------------------------------------ */

struct UBreakIterator {
    const UChar *text;
    int32_t length;
    int32_t pos;
    int32_t done_emitted;
};

UBreakIterator *ubrk_open(UBreakIteratorType type, const char *locale,
                          const UChar *text, int32_t textLength,
                          UErrorCode *status)
{
    UBreakIterator *bi = (UBreakIterator *) malloc(sizeof(*bi));
    (void) type;
    (void) locale;
    if (status) *status = U_ZERO_ERROR;
    if (bi == NULL) {
        if (status) *status = U_MEMORY_ALLOCATION_ERROR;
        return NULL;
    }
    bi->text = text;
    bi->length = textLength;
    bi->pos = 0;
    bi->done_emitted = 0;
    return bi;
}

void ubrk_close(UBreakIterator *bi)
{
    free(bi);
}

void ubrk_setText(UBreakIterator *bi, const UChar *text,
                  int32_t textLength, UErrorCode *status)
{
    if (status) *status = U_ZERO_ERROR;
    if (bi == NULL) {
        if (status) *status = U_ILLEGAL_ARGUMENT_ERROR;
        return;
    }
    bi->text = text;
    bi->length = textLength;
    bi->pos = 0;
    bi->done_emitted = 0;
}

int32_t ubrk_first(UBreakIterator *bi)
{
    if (bi == NULL) return UBRK_DONE;
    bi->pos = 0;
    bi->done_emitted = 0;
    return 0;
}

int32_t ubrk_next(UBreakIterator *bi)
{
    if (bi == NULL) return UBRK_DONE;

    while (bi->pos < bi->length) {
        UChar c = bi->text[bi->pos++];
        if (c == 0x0020 || c == 0x0009 || c == 0x000A || c == 0x000D ||
            c == 0x002D || c == 0x2010 || c == 0x2013 || c == 0x3000)
            return bi->pos;
    }

    if (!bi->done_emitted) {
        bi->done_emitted = 1;
        return bi->length;
    }
    return UBRK_DONE;
}

/* ------------------------------------------------------------------ */
/* ubidi                                                              */
/* ------------------------------------------------------------------ */

struct UBiDi {
    const UChar *text;
    int32_t length;
};

UBiDi *ubidi_open(void)
{
    UBiDi *b = (UBiDi *) malloc(sizeof(*b));
    if (b) {
        b->text = NULL;
        b->length = 0;
    }
    return b;
}

void ubidi_close(UBiDi *pBiDi)
{
    free(pBiDi);
}

void ubidi_setPara(UBiDi *pBiDi, const UChar *text, int32_t length,
                   UBiDiLevel paraLevel, UChar *embeddingLevels,
                   UErrorCode *pErrorCode)
{
    (void) paraLevel;
    (void) embeddingLevels;
    if (pErrorCode) *pErrorCode = U_ZERO_ERROR;
    if (pBiDi == NULL) {
        if (pErrorCode) *pErrorCode = U_ILLEGAL_ARGUMENT_ERROR;
        return;
    }
    pBiDi->text = text;
    pBiDi->length = length;
}

UBiDiDirection ubidi_getDirection(const UBiDi *pBiDi)
{
    (void) pBiDi;
    return UBIDI_LTR;
}

int32_t ubidi_countRuns(UBiDi *pBiDi, UErrorCode *pErrorCode)
{
    if (pErrorCode) *pErrorCode = U_ZERO_ERROR;
    return (pBiDi != NULL && pBiDi->length > 0) ? 1 : 0;
}

UBiDiDirection ubidi_getVisualRun(UBiDi *pBiDi, int32_t runIndex,
                                  int32_t *logicalStart, int32_t *length)
{
    if (pBiDi == NULL || runIndex != 0) {
        if (logicalStart) *logicalStart = 0;
        if (length) *length = 0;
        return UBIDI_NEUTRAL;
    }
    if (logicalStart) *logicalStart = 0;
    if (length) *length = pBiDi->length;
    return UBIDI_LTR;
}
