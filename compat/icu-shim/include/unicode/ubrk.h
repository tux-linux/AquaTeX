/*
 * Minimal ICU replacement: ubrk.h
 *
 * XeTeX uses ICU's line-break iterator only when a document requests a
 * line-break locale (\XeTeXlinebreaklocale).  The shim provides a simple
 * space/newline-based iterator; TeX does its own paragraph breaking for
 * Latin-script documents, and for French documents this path is normally
 * never used.
 */
#ifndef AQUATEX_ICU_UBRK_H
#define AQUATEX_ICU_UBRK_H

#include "utypes.h"

typedef struct UBreakIterator UBreakIterator;

typedef enum {
    UBRK_CHARACTER = 0,
    UBRK_WORD      = 1,
    UBRK_LINE      = 2,
    UBRK_SENTENCE  = 3
} UBreakIteratorType;

#define UBRK_DONE ((int32_t) -1)

UBreakIterator *ubrk_open(UBreakIteratorType type, const char *locale,
                          const UChar *text, int32_t textLength,
                          UErrorCode *status);
#ifdef __cplusplus
extern "C" {
#endif

void ubrk_close(UBreakIterator *bi);
void ubrk_setText(UBreakIterator *bi, const UChar *text,
                  int32_t textLength, UErrorCode *status);
int32_t ubrk_next(UBreakIterator *bi);
int32_t ubrk_first(UBreakIterator *bi);

#ifdef __cplusplus
}
#endif

#endif /* AQUATEX_ICU_UBRK_H */
