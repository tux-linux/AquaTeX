/*
 * Minimal ICU replacement: ubidi.h
 *
 * The shim reports a single left-to-right run.  That is correct for the
 * French/Latin documents AquaTeX targets, and keeps mixed-direction text
 * rendering in logical order (not visually reordered) rather than crashing.
 * Real RTL support would be a separate project.
 */
#ifndef AQUATEX_ICU_UBIDI_H
#define AQUATEX_ICU_UBIDI_H

#include "utypes.h"

typedef struct UBiDi UBiDi;

typedef enum {
    UBIDI_LTR     = 0,
    UBIDI_RTL     = 1,
    UBIDI_MIXED   = 2,
    UBIDI_NEUTRAL = 3
} UBiDiDirection;

typedef enum {
    UBIDI_LTR_LEVEL     = 0,
    UBIDI_RTL_LEVEL     = 1,
    UBIDI_DEFAULT_LTR   = 0xFE,
    UBIDI_DEFAULT_RTL   = 0xFF
} UBiDiLevel;

#ifdef __cplusplus
extern "C" {
#endif

UBiDi *ubidi_open(void);
void ubidi_close(UBiDi *pBiDi);
void ubidi_setPara(UBiDi *pBiDi, const UChar *text, int32_t length,
                   UBiDiLevel paraLevel, UChar *embeddingLevels,
                   UErrorCode *pErrorCode);
UBiDiDirection ubidi_getDirection(const UBiDi *pBiDi);
int32_t ubidi_countRuns(UBiDi *pBiDi, UErrorCode *pErrorCode);
UBiDiDirection ubidi_getVisualRun(UBiDi *pBiDi, int32_t runIndex,
                                  int32_t *logicalStart, int32_t *length);

#ifdef __cplusplus
}
#endif

#endif /* AQUATEX_ICU_UBIDI_H */
