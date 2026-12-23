/*
 * Minimal /dev/urandom getentropy() replacement for Mac OS X 10.1.
 *
 * LibreSSL's upstream getentropy_osx.c uses CommonCrypto and sysctl state
 * that do not exist in 10.1.  OpenSSH only needs a reliable seed for
 * arc4random(), and /dev/urandom is present on Puma.
 */
#include <sys/types.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

int
getentropy(void *buf, size_t len)
{
    unsigned char *p = (unsigned char *)buf;
    size_t done = 0;
    int fd;

    if (len > 256) {
        errno = EIO;
        return -1;
    }
    fd = open("/dev/urandom", O_RDONLY);
    if (fd < 0)
        return -1;
    while (done < len) {
        ssize_t n = read(fd, p + done, len - done);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            close(fd);
            return -1;
        }
        if (n == 0) {
            close(fd);
            errno = EIO;
            return -1;
        }
        done += (size_t)n;
    }
    if (close(fd) != 0)
        return -1;
    return 0;
}
