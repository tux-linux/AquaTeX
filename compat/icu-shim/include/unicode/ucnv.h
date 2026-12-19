/*
 * Minimal ICU replacement: ucnv.h
 *
 * Supported encodings in the shim implementation:
 *   UTF-8, UTF-16 (native/BE/LE), UTF-32 (BE/LE), US-ASCII,
 *   ISO-8859-1 (Latin-1), MacRoman and Windows-1252.
 *
 * The engine uses ucnv for TeX input/output encodings and font names, never
 * for shaping, so this narrow set covers normal documents. Unknown names
 * make ucnv_open return NULL, which the engine already treats as "read raw
 * bytes" with a diagnostic.
 */
#ifndef AQUATEX_ICU_UCNV_H
#define AQUATEX_ICU_UCNV_H

#include "utypes.h"

typedef struct UConverter UConverter;

typedef enum {
    UCNV_UNSUPPORTED_CONVERTER = -1,
    UCNV_SBCS                  = 0,
    UCNV_DBCS,
    UCNV_MBCS,
    UCNV_LATIN_1,
    UCNV_UTF8,
    UCNV_UTF16_BigEndian,
    UCNV_UTF16_LittleEndian,
    UCNV_UTF32_BigEndian,
    UCNV_UTF32_LittleEndian,
    UCNV_EBCDIC_STATEFUL,
    UCNV_ISO_2022,
    UCNV_LMBCS_1,
    UCNV_LMBCS_LAST = UCNV_LMBCS_1 + 100
} UConverterType;

#ifndef UCNV_UTF32_NativeEndian
# if U_IS_BIG_ENDIAN
#  define UCNV_UTF32_NativeEndian UCNV_UTF32_BigEndian
# else
#  define UCNV_UTF32_NativeEndian UCNV_UTF32_LittleEndian
# endif
#endif

#ifdef __cplusplus
extern "C" {
#endif

UConverter *ucnv_open(const char *name, UErrorCode *err);
void        ucnv_close(UConverter *cnv);

int32_t ucnv_toUChars(UConverter *cnv, UChar *dest, int32_t destCapacity,
                      const char *src, int32_t srcLength, UErrorCode *err);
int32_t ucnv_fromUChars(UConverter *cnv, char *dest, int32_t destCapacity,
                        const UChar *src, int32_t srcLength, UErrorCode *err);

/* Convert bytes through the converter to a UTF-32 buffer in the requested
 * byte order.  Only the UTF-32 types are implemented; used by xetex-io.c. */
int32_t ucnv_toAlgorithmic(UConverterType type, UConverter *cnv,
                           char *dest, int32_t destCapacity,
                           const char *src, int32_t srcLength,
                           UErrorCode *err);

#ifdef __cplusplus
}
#endif

#endif /* AQUATEX_ICU_UCNV_H */
