#!/bin/sh
# Apply the Mac OS X 10.1 (Puma) compatibility patches to a LibreSSL tree.
#
# Usage: patch-libressl.sh /path/to/libressl-<version>
#
# The patches are intentionally small and idempotent:
#   - provide libkern/OSByteOrder.h byte-order macros
#   - make compat/time.h see struct timespec via <sys/time.h>
#   - include <sys/types.h> before <sys/socket.h> and <sys/uio.h>
#   - define socklen_t/in_addr_t and declare/provide getnameinfo()
#   - provide internal inet_pton()/inet_ntop() (10.1 has neither)
#   - provide LLONG_MIN/MAX and map strtoll()/strtoull() to strtoq()/strtouq()
#   - replace getentropy_osx.c (CommonCrypto) with a /dev/urandom reader
#   - disable pthread_atfork() (not present in 10.1)
set -e

if [ $# -ne 1 ]; then
    echo "usage: $0 /path/to/libressl" >&2
    exit 2
fi
DIR=$1
HERE=$(cd "$(dirname "$0")" && pwd)

cd "$DIR"

# 1. libkern/OSByteOrder.h
mkdir -p include/libkern
cp "$HERE/libkern/OSByteOrder.h" include/libkern/OSByteOrder.h

# 2. compat/time.h: struct timespec comes from <sys/time.h> on 10.1.
if ! grep -q '^#include <sys/time.h>' include/compat/time.h; then
    awk '/^#include_next <time\.h>/{print "#include_next <time.h>"; print "#include <sys/time.h>"; next} {print}' \
        include/compat/time.h > include/compat/time.h.fixed
    mv include/compat/time.h.fixed include/compat/time.h
fi

# 3. compat/sys/socket.h and compat/sys/uio.h include <sys/types.h> before
# the system headers (10.1's headers rely on the caller for size_t/socklen_t).
if ! grep -q '^#include <sys/types.h>' include/compat/sys/socket.h; then
    awk '/^#include_next <sys\/socket\.h>/{print "#include <sys/types.h>"; print; next} {print}' \
        include/compat/sys/socket.h > include/compat/sys/socket.h.fixed
    mv include/compat/sys/socket.h.fixed include/compat/sys/socket.h
fi
if ! grep -q 'AQT_PUMA_UIO_TYPES' include/compat/sys/uio.h; then
    awk '/^#include_next <sys\/uio\.h>/{print "/* AQT_PUMA_UIO_TYPES */"; print "#include <sys/types.h>"; print; next} {print}' \
        include/compat/sys/uio.h > include/compat/sys/uio.h.fixed
    mv include/compat/sys/uio.h.fixed include/compat/sys/uio.h
fi

# 4. defs missing from 10.1 headers (guarded so the patch is idempotent).
if ! grep -q 'AQT_PUMA_TYPES' include/compat/sys/types.h; then
    awk '
        { print }
        /^#include <stdint.h>/ {
            print ""
            print "/* Mac OS X 10.1 compatibility types. */"
            print "#ifndef AQT_PUMA_TYPES"
            print "#define AQT_PUMA_TYPES 1"
            print "typedef unsigned int socklen_t;"
            print "typedef uint32_t in_addr_t;"
            print "#endif"
        }
    ' include/compat/sys/types.h > include/compat/sys/types.h.fixed
    mv include/compat/sys/types.h.fixed include/compat/sys/types.h
fi

# 5. getnameinfo() declaration (not in 10.1's <netdb.h>).
if ! grep -q 'AQT_PUMA_GETNAMEINFO' include/compat/netdb.h; then
    cat >> include/compat/netdb.h <<'EOF'

/* Mac OS X 10.1 has no getnameinfo(); use an internal helper so we do not
   export a conflicting libc symbol. */
#ifndef AQT_PUMA_GETNAMEINFO
#define AQT_PUMA_GETNAMEINFO 1
#include <stddef.h>
#define getnameinfo aqt_getnameinfo
int aqt_getnameinfo(const struct sockaddr *, size_t, char *, size_t,
    char *, size_t, int);
#endif
EOF
fi


# 5b. inet_pton()/inet_ntop() declarations (not in 10.1's <arpa/inet.h>).
if ! grep -q 'AQT_PUMA_INET' include/compat/arpa/inet.h; then
    cat >> include/compat/arpa/inet.h <<'EOF'

/* Mac OS X 10.1 has no inet_pton()/inet_ntop(); use internal helpers so we
   do not export conflicting libc symbols. */
#ifndef AQT_PUMA_INET
#define AQT_PUMA_INET 1
#include <sys/types.h>
#define inet_pton aqt_inet_pton
#define inet_ntop aqt_inet_ntop
int aqt_inet_pton(int, const char *, void *);
const char *aqt_inet_ntop(int, const void *, char *, socklen_t);
#endif
EOF
fi

# 5c. 10.1's <limits.h> lacks LLONG_MIN/MAX/ULLONG_MAX and libc has
# strtoq()/strtouq() (64-bit) instead of strtoll()/strtoull().
if ! grep -q 'AQT_PUMA_LLONG' include/compat/limits.h; then
    cat >> include/compat/limits.h <<'EOF'

/* Mac OS X 10.1 compatibility limits. */
#ifndef AQT_PUMA_LLONG
#define AQT_PUMA_LLONG 1
#ifndef LLONG_MAX
#define LLONG_MAX 9223372036854775807LL
#define LLONG_MIN (-LLONG_MAX - 1LL)
#define ULLONG_MAX 18446744073709551615ULL
#endif
#endif
EOF
fi
if ! grep -q 'AQT_PUMA_STRTOLL' include/compat/stdlib.h; then
    awk '
        { print }
        /^#include_next <stdlib\.h>/ {
            print ""
            print "/* Mac OS X 10.1: 64-bit strtoq()/strtouq() instead of strtoll()/strtoull(). */"
            print "#ifndef AQT_PUMA_STRTOLL"
            print "#define AQT_PUMA_STRTOLL 1"
            print "#define strtoll strtoq"
            print "#define strtoull strtouq"
            print "#endif"
        }
    ' include/compat/stdlib.h > include/compat/stdlib.h.fixed
    touch -r include/compat/stdlib.h include/compat/stdlib.h.fixed
    mv include/compat/stdlib.h.fixed include/compat/stdlib.h
fi

# 6. getnameinfo() implementation, compiled into libcrypto via b_sock.c.
if ! grep -q 'AQT_PUMA_GETNAMEINFO_IMPL' crypto/bio/b_sock.c; then
    cat >> crypto/bio/b_sock.c <<'EOF'

/* AQT_PUMA_GETNAMEINFO_IMPL: Mac OS X 10.1 fallback (IPv4). */
#ifndef HAVE_GETNAMEINFO
int
aqt_getnameinfo(const struct sockaddr *sa, size_t salen, char *host,
    size_t hostlen, char *serv, size_t servlen, int flags)
{
    const struct sockaddr_in *sin;
    struct hostent *hp;
    const char *name;
    char num[64];
    size_t n;
    uint32_t addr;

    if (sa == NULL)
        return EAI_FAIL;
    if (sa->sa_family != AF_INET || salen < sizeof(struct sockaddr_in))
        return EAI_FAMILY;
    sin = (const struct sockaddr_in *)sa;

    if (host != NULL) {
        if (hostlen == 0)
            return EAI_MEMORY;
        name = NULL;
        if (!(flags & NI_NUMERICHOST)) {
            hp = gethostbyaddr((const char *)&sin->sin_addr,
                sizeof(sin->sin_addr), AF_INET);
            if (hp != NULL && hp->h_name != NULL)
                name = hp->h_name;
            else if (flags & NI_NAMEREQD)
                return EAI_NONAME;
        }
        if (name == NULL) {
            addr = ntohl(sin->sin_addr.s_addr);
            snprintf(num, sizeof(num), "%u.%u.%u.%u",
                (unsigned)((addr >> 24) & 0xff),
                (unsigned)((addr >> 16) & 0xff),
                (unsigned)((addr >> 8) & 0xff),
                (unsigned)(addr & 0xff));
            name = num;
        }
        n = strlen(name);
        if (n + 1 > hostlen)
            return EAI_MEMORY;
        memcpy(host, name, n + 1);
    }

    if (serv != NULL) {
        if (servlen == 0)
            return EAI_MEMORY;
        snprintf(num, sizeof(num), "%u",
            (unsigned)ntohs(sin->sin_port));
        n = strlen(num);
        if (n + 1 > servlen)
            return EAI_MEMORY;
        memcpy(serv, num, n + 1);
    }
    return 0;
}
#endif
EOF
fi


# 6b. inet_pton()/inet_ntop() implementations, compiled into libcrypto via
# b_sock.c.  The names are remapped by compat/arpa/inet.h.
if ! grep -q 'AQT_PUMA_INET_IMPL' crypto/bio/b_sock.c; then
    cat >> crypto/bio/b_sock.c <<'EOF'

/* AQT_PUMA_INET_IMPL: Mac OS X 10.1 inet_pton()/inet_ntop() fallback. */
static int
aqt_inet_pton4(const char *src, unsigned char *dst)
{
    unsigned char tmp[4];
    const char *p;
    int octets, digits;
    unsigned int val;

    p = src;
    octets = 0;
    if (*p == '\0')
        return 0;
    while (*p != '\0') {
        if (*p < '0' || *p > '9')
            return 0;
        val = 0;
        digits = 0;
        while (*p >= '0' && *p <= '9') {
            if (++digits > 3)
                return 0;
            val = val * 10 + (unsigned int)(*p - '0');
            if (val > 255)
                return 0;
            p++;
        }
        if (octets >= 4)
            return 0;
        tmp[octets++] = (unsigned char)val;
        if (*p == '.') {
            p++;
            if (*p == '\0' || octets >= 4)
                return 0;
        } else if (*p != '\0')
            return 0;
    }
    if (octets != 4)
        return 0;
    memcpy(dst, tmp, 4);
    return 1;
}

static int
aqt_inet_pton6_parse(const char *start, const char *end,
    unsigned char *out, int outmax, int allow_ipv4, int *outlen)
{
    const char *p, *tok_start, *tok_end;
    int n, is_last, len, i, digits, v;
    unsigned int val;
    char buf[16];

    p = start;
    n = 0;
    if (start == end) {
        *outlen = 0;
        return 1;
    }
    for (;;) {
        tok_start = p;
        while (p < end && *p != ':')
            p++;
        tok_end = p;
        if (tok_end == tok_start)
            return 0;
        is_last = (p == end);
        len = 0;
        for (i = 0; tok_start + i < tok_end; i++) {
            if (tok_start[i] == '.')
                len = 1;
        }
        if (len) {
            if (!allow_ipv4 || !is_last)
                return 0;
            len = (int)(tok_end - tok_start);
            if (len >= (int)sizeof(buf) || n + 4 > outmax)
                return 0;
            memcpy(buf, tok_start, (size_t)len);
            buf[len] = '\0';
            if (!aqt_inet_pton4(buf, out + n))
                return 0;
            n += 4;
        } else {
            val = 0;
            digits = 0;
            for (i = 0; tok_start + i < tok_end; i++) {
                char c = tok_start[i];
                if (c >= '0' && c <= '9')
                    v = c - '0';
                else if (c >= 'a' && c <= 'f')
                    v = c - 'a' + 10;
                else if (c >= 'A' && c <= 'F')
                    v = c - 'A' + 10;
                else
                    return 0;
                if (++digits > 4)
                    return 0;
                val = (val << 4) | (unsigned int)v;
            }
            if (n + 2 > outmax)
                return 0;
            out[n++] = (unsigned char)(val >> 8);
            out[n++] = (unsigned char)(val & 0xff);
        }
        if (is_last)
            break;
        p++;
        if (p == end)
            return 0;
    }
    *outlen = n;
    return 1;
}

int
aqt_inet_pton(int af, const char *src, void *dst)
{
    unsigned char *d = (unsigned char *)dst;
    const char *dbl;
    const char *end;
    unsigned char left[16], right[16], tmp[16];
    int llen, rlen;

    if (af == AF_INET)
        return aqt_inet_pton4(src, d);
#ifdef AF_INET6
    if (af == AF_INET6) {
        end = src + strlen(src);
        dbl = strstr(src, "::");
        if (dbl != NULL) {
            if (strstr(dbl + 1, "::") != NULL)
                return 0;
            if (!aqt_inet_pton6_parse(src, dbl, left, (int)sizeof(left),
                0, &llen))
                return 0;
            if (!aqt_inet_pton6_parse(dbl + 2, end, right,
                (int)sizeof(right), 1, &rlen))
                return 0;
            if (llen + rlen >= 16)
                return 0;
            memset(tmp, 0, sizeof(tmp));
            memcpy(tmp, left, (size_t)llen);
            memcpy(tmp + 16 - rlen, right, (size_t)rlen);
            memcpy(d, tmp, 16);
            return 1;
        }
        if (!aqt_inet_pton6_parse(src, end, tmp, (int)sizeof(tmp), 1,
            &llen))
            return 0;
        if (llen != 16)
            return 0;
        memcpy(d, tmp, 16);
        return 1;
    }
#endif
    errno = EAFNOSUPPORT;
    return -1;
}

static const char *
aqt_inet_copy_out(const char *tmp, char *dst, size_t size)
{
    size_t len;

    len = strlen(tmp);
    if (len + 1 > size) {
        errno = ENOSPC;
        return NULL;
    }
    memcpy(dst, tmp, len + 1);
    return dst;
}

static const char *
aqt_inet_ntop4(const unsigned char *src, char *dst, size_t size)
{
    char tmp[sizeof "255.255.255.255"];
    int l;

    l = snprintf(tmp, sizeof(tmp), "%u.%u.%u.%u",
        src[0], src[1], src[2], src[3]);
    if (l <= 0 || (size_t)l >= sizeof(tmp)) {
        errno = ENOSPC;
        return NULL;
    }
    return aqt_inet_copy_out(tmp, dst, size);
}

static const char *
aqt_inet_ntop6(const unsigned char *src, char *dst, size_t size)
{
    char tmp[sizeof "ffff:ffff:ffff:ffff:ffff:ffff:255.255.255.255"];
    char *tp, *ep;
    struct { int base, len; } best, cur;
    unsigned int words[8];
    int i, advance;

    memset(words, 0, sizeof(words));
    for (i = 0; i < 16; i++)
        words[i / 2] |= (unsigned int)src[i] << ((1 - (i % 2)) << 3);
    best.base = -1;
    best.len = 0;
    cur.base = -1;
    cur.len = 0;
    for (i = 0; i < 8; i++) {
        if (words[i] == 0) {
            if (cur.base == -1) {
                cur.base = i;
                cur.len = 1;
            } else
                cur.len++;
        } else {
            if (cur.base != -1) {
                if (best.base == -1 || cur.len > best.len)
                    best = cur;
                cur.base = -1;
            }
        }
    }
    if (cur.base != -1) {
        if (best.base == -1 || cur.len > best.len)
            best = cur;
    }
    if (best.base != -1 && best.len < 2)
        best.base = -1;

    tp = tmp;
    ep = tmp + sizeof(tmp);
    for (i = 0; i < 8 && tp < ep; i++) {
        if (best.base != -1 && i >= best.base &&
            i < (best.base + best.len)) {
            if (i == best.base) {
                if (tp + 1 >= ep) {
                    errno = ENOSPC;
                    return NULL;
                }
                *tp++ = ':';
            }
            continue;
        }
        if (i != 0) {
            if (tp + 1 >= ep) {
                errno = ENOSPC;
                return NULL;
            }
            *tp++ = ':';
        }
        if (i == 6 && best.base == 0 &&
            (best.len == 6 || (best.len == 5 && words[5] == 0xffff))) {
            if (aqt_inet_ntop4(src + 12, tp, (size_t)(ep - tp)) == NULL)
                return NULL;
            tp += strlen(tp);
            break;
        }
        advance = snprintf(tp, (size_t)(ep - tp), "%x", words[i]);
        if (advance <= 0 || advance >= ep - tp) {
            errno = ENOSPC;
            return NULL;
        }
        tp += advance;
    }
    if (best.base != -1 && (best.base + best.len) == 8) {
        if (tp + 1 >= ep) {
            errno = ENOSPC;
            return NULL;
        }
        *tp++ = ':';
    }
    if (tp + 1 >= ep) {
        errno = ENOSPC;
        return NULL;
    }
    *tp++ = '\0';
    if ((size_t)(tp - tmp) > size) {
        errno = ENOSPC;
        return NULL;
    }
    return aqt_inet_copy_out(tmp, dst, size);
}

const char *
aqt_inet_ntop(int af, const void *src, char *dst, socklen_t size)
{
    if (af == AF_INET)
        return aqt_inet_ntop4((const unsigned char *)src, dst, (size_t)size);
#ifdef AF_INET6
    if (af == AF_INET6)
        return aqt_inet_ntop6((const unsigned char *)src, dst, (size_t)size);
#endif
    errno = EAFNOSUPPORT;
    return NULL;
}
EOF
fi

# 7. getentropy(): use /dev/urandom instead of CommonCrypto/sysctl.
if ! grep -q 'AQT_PUMA_GETENTROPY' crypto/compat/getentropy_osx.c; then
    {
        echo '/* AQT_PUMA_GETENTROPY: replaced for Mac OS X 10.1 by AquaTerm. */'
        cat "$HERE/getentropy_osx.c"
    } > crypto/compat/getentropy_osx.c.fixed
    mv crypto/compat/getentropy_osx.c.fixed crypto/compat/getentropy_osx.c
fi

# 8. pthread_atfork() is absent from 10.1; the pid check already detects forks.
if ! grep -q 'AQT_PUMA_NO_ATFORK' crypto/compat/arc4random_osx.h; then
    awk '
        /^#define _ARC4_ATFORK\(f\)/ {
            print "/* AQT_PUMA_NO_ATFORK: 10.1 has no pthread_atfork(); _rs_forkdetect() handles forked children. */"
            print "#define _ARC4_ATFORK(f) ((void)0)"
            next
        }
        { print }
    ' crypto/compat/arc4random_osx.h > crypto/compat/arc4random_osx.h.fixed
    mv crypto/compat/arc4random_osx.h.fixed crypto/compat/arc4random_osx.h
fi

echo "patched LibreSSL at $DIR for Mac OS X 10.1"
