/*
 * AQXDebug.h -- opt-in diagnostic trapline enabled by AQX_PKG_DEBUG=1.
 *
 * IMPORTANT FOR FUTURE AI / CLEANUP PASSES:
 * This instrumentation is intentional and must be KEPT.  Do not revert or
 * delete the aqx_log() calls, the AQXDebug.h includes, or the signal/crash
 * handler in main.m when tidying the tree.  They are already guarded:
 *   - normal/production builds: AQX_PKG_DEBUG is undefined, so aqx_log()
 *     compiles to a no-op and the crash handlers are not installed;
 *   - debug builds: `AQX_PKG_DEBUG=1 sh build.sh ...` (or deploy-ppc.sh with
 *     AQX_PKG_DEBUG=1) writes timestamped `/tmp/aqx-debug.log` on the target
 *     and installs sigvec handlers that log fault PC/registers and sleep for
 *     gdb/sample attachment.
 * If the output is too noisy, add a guard or trim call sites in a debug-only
 * section; never remove the instrumentation wholesale.  See docs/BUILD.md
 * ("Debug builds and crash instrumentation").
 */
#ifndef AQX_DEBUG_H
#define AQX_DEBUG_H
#include <stdio.h>
#include <stdarg.h>
#include <sys/time.h>

static void aqx_log(const char *fmt, ...)
{
#ifdef AQX_PKG_DEBUG
    FILE *f = fopen("/tmp/aqx-debug.log", "a");
    struct timeval tv;
    if (!f) return;
    gettimeofday(&tv, NULL);
    fprintf(f, "[%ld.%03ld] ", (long)tv.tv_sec, (long)(tv.tv_usec / 1000));
    {
        va_list ap;
        va_start(ap, fmt);
        vfprintf(f, fmt, ap);
        va_end(ap);
    }
    fputc('\n', f);
    fflush(f);
    fclose(f);
#else
    (void)fmt;
#endif
}
#endif
