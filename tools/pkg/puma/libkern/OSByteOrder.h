/*
 * Minimal libkern/OSByteOrder.h shim for Mac OS X 10.1 (PowerPC, big-endian).
 * LibreSSL's include/compat/endian.h includes this header on Apple platforms.
 */
#ifndef AQT_LIBKERN_OSBYTEORDER_H
#define AQT_LIBKERN_OSBYTEORDER_H
#include <stdint.h>

static __inline__ uint16_t
aqt_bswap16(uint16_t x)
{
    return (uint16_t)((x << 8) | (x >> 8));
}

static __inline__ uint32_t
aqt_bswap32(uint32_t x)
{
    return ((x & 0x000000ffU) << 24) |
           ((x & 0x0000ff00U) << 8) |
           ((x & 0x00ff0000U) >> 8) |
           ((x & 0xff000000U) >> 24);
}

static __inline__ uint64_t
aqt_bswap64(uint64_t x)
{
    return ((uint64_t)aqt_bswap32((uint32_t)(x & 0xffffffffULL)) << 32) |
           (uint64_t)aqt_bswap32((uint32_t)(x >> 32));
}

#define OSSwapBigToHostInt16(x) ((uint16_t)(x))
#define OSSwapHostToBigInt16(x) ((uint16_t)(x))
#define OSSwapLittleToHostInt16(x) aqt_bswap16((uint16_t)(x))
#define OSSwapHostToLittleInt16(x) aqt_bswap16((uint16_t)(x))

#define OSSwapBigToHostInt32(x) ((uint32_t)(x))
#define OSSwapHostToBigInt32(x) ((uint32_t)(x))
#define OSSwapLittleToHostInt32(x) aqt_bswap32((uint32_t)(x))
#define OSSwapHostToLittleInt32(x) aqt_bswap32((uint32_t)(x))

#define OSSwapBigToHostInt64(x) ((uint64_t)(x))
#define OSSwapHostToBigInt64(x) ((uint64_t)(x))
#define OSSwapLittleToHostInt64(x) aqt_bswap64((uint64_t)(x))
#define OSSwapHostToLittleInt64(x) aqt_bswap64((uint64_t)(x))
#endif
