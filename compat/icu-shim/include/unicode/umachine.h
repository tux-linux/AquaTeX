/*
 * Minimal ICU replacement types for AquaTeX on Mac OS X 10.1 (Puma).
 *
 * Only the subset used by TeXpresso's XeTeX engine is provided.
 * This is not ICU: it is a small, portable shim.
 */
#ifndef AQUATEX_ICU_UMACHINE_H
#define AQUATEX_ICU_UMACHINE_H

#include <stdint.h>
#include <stddef.h>

typedef uint8_t  UBool;
typedef uint16_t UChar;
typedef int32_t  UChar32;

/* Defined in unicode/platform.h in real ICU; the engine needs it to pick
 * UTF-16/UTF-32 byte order at compile time. */
#if defined(__BIG_ENDIAN__) || defined(__ppc__) || defined(__POWERPC__)
# define U_IS_BIG_ENDIAN 1
#else
# define U_IS_BIG_ENDIAN 0
#endif

#endif /* AQUATEX_ICU_UMACHINE_H */
