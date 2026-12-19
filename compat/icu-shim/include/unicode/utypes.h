/*
 * Minimal ICU replacement: utypes.h
 *
 * Error codes keep ICU's numeric values for the ones we define. The engine
 * only checks zero/non-zero and prints the value, so the exact numbers are
 * not critical, but matching ICU avoids surprises in diagnostics.
 */
#ifndef AQUATEX_ICU_UTYPES_H
#define AQUATEX_ICU_UTYPES_H

#include "umachine.h"

typedef enum {
    U_ZERO_ERROR                = 0,
    U_ILLEGAL_ARGUMENT_ERROR     = 1,
    U_MISSING_RESOURCE_ERROR     = 2,
    U_INVALID_FORMAT_ERROR      = 3,
    U_FILE_ACCESS_ERROR         = 4,
    U_INTERNAL_PROGRAM_ERROR    = 5,
    U_MESSAGE_PARSE_ERROR       = 6,
    U_MEMORY_ALLOCATION_ERROR   = 7,
    U_INDEX_OUTOFBOUNDS_ERROR   = 8,
    U_PARSE_ERROR               = 9,
    U_INVALID_CHAR_FOUND        = 10,
    U_TRUNCATED_CHAR_FOUND      = 11,
    U_ILLEGAL_CHAR_FOUND        = 12,
    U_INVALID_TABLE_FORMAT      = 13,
    U_INVALID_TABLE_FILE        = 14,
    U_BUFFER_OVERFLOW_ERROR     = 15,
    U_UNSUPPORTED_ERROR         = 16,
    U_RESOURCE_TYPE_MISMATCH     = 17,
    U_ILLEGAL_ESCAPE_SEQUENCE    = 18,
    U_UNSUPPORTED_ESCAPE_SEQUENCE = 19,
    U_NO_SPACE_AVAILABLE         = 20,
    U_CE_NOT_FOUND_ERROR        = 21,
    U_PRIMARY_TOO_LONG_ERROR    = 22
} UErrorCode;

#define U_SUCCESS(x) ((x) <= U_ZERO_ERROR)
#define U_FAILURE(x) ((x) >  U_ZERO_ERROR)

#endif /* AQUATEX_ICU_UTYPES_H */
