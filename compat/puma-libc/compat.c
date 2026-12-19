/*
 * Functions present in Mac OS X 10.4 (Tiger) libc but missing from
 * Mac OS X 10.1 (Puma): strtoll, stpcpy, getline.
 *
 * AquaTeX links this into the TeXpresso engine on Puma. The
 * implementations are intentionally small and dependency-free.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>

char *stpcpy(char *dest, const char *src)
{
    while ((*dest = *src) != 0) {
        dest++;
        src++;
    }
    return dest;
}

ssize_t getline(char **lineptr, size_t *n, FILE *stream)
{
    size_t len = 0;
    size_t cap;
    char *buf;
    int c = EOF;

    if (lineptr == NULL || n == NULL || stream == NULL)
        return -1;

    buf = *lineptr;
    cap = *n;
    if (buf == NULL || cap == 0) {
        cap = 128;
        buf = (char *) malloc(cap);
        if (buf == NULL)
            return -1;
        *lineptr = buf;
        *n = cap;
    }

    while ((c = fgetc(stream)) != EOF) {
        if (len + 1 >= cap) {
            size_t newcap = cap * 2;
            char *nbuf = (char *) realloc(buf, newcap);
            if (nbuf == NULL)
                return -1;
            buf = nbuf;
            cap = newcap;
            *lineptr = buf;
            *n = cap;
        }
        buf[len++] = (char) c;
        if (c == '\n')
            break;
    }

    if (len == 0 && c == EOF)
        return -1;

    buf[len] = '\0';
    return (ssize_t) len;
}

/*
 * 64-bit strtoll. On Puma/Darwin PPC `long` is 32-bit, so this cannot
 * delegate to strtol. Overflow clamps to the 64-bit limits.
 */
long long strtoll(const char *nptr, char **endptr, int base)
{
    const char *s = nptr;
    int neg = 0;
    int any = 0;
    int overflow = 0;
    unsigned long long v = 0;
    unsigned long long limit;

    while (*s == ' ' || *s == '\t' || *s == '\n' || *s == '\r' ||
           *s == '\v' || *s == '\f')
        s++;
    if (*s == '-') {
        neg = 1;
        s++;
    } else if (*s == '+') {
        s++;
    }
    if ((base == 0 || base == 16) && s[0] == '0' &&
        (s[1] == 'x' || s[1] == 'X') &&
        ((s[2] >= '0' && s[2] <= '9') ||
         (s[2] >= 'a' && s[2] <= 'f') ||
         (s[2] >= 'A' && s[2] <= 'F'))) {
        s += 2;
        base = 16;
    } else if (base == 0 && s[0] == '0') {
        base = 8;
    } else if (base == 0) {
        base = 10;
    }

    limit = neg ? 9223372036854775808ULL : 9223372036854775807ULL;

    for (;;) {
        char c = *s;
        int d;
        if (c >= '0' && c <= '9')
            d = c - '0';
        else if (c >= 'a' && c <= 'z')
            d = c - 'a' + 10;
        else if (c >= 'A' && c <= 'Z')
            d = c - 'A' + 10;
        else
            break;
        if (d >= base)
            break;
        if (v > (limit - (unsigned long long) d) / (unsigned long long) base)
            overflow = 1;
        else
            v = v * (unsigned long long) base + (unsigned long long) d;
        any = 1;
        s++;
    }

    if (endptr)
        *endptr = (char *) (any ? s : nptr);
    if (!any)
        return 0;
    if (overflow)
        return neg ? (-9223372036854775807LL - 1) : 9223372036854775807LL;
    return neg ? -(long long) v : (long long) v;
}

/*
 * strtof is also missing from Puma's libc; use the double parser.
 */
float strtof(const char *nptr, char **endptr)
{
    return (float) strtod(nptr, endptr);
}
