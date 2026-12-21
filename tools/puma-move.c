/*
 * puma-move.c -- move the cursor over a view for Puma cursor-rect tests.
 *
 * Compile on the Puma guest:
 *   cc -O2 -o puma-move tools/puma-move.c -framework Carbon \
 *      -framework ApplicationServices -framework CoreFoundation
 *
 * Usage:
 *   ./puma-move <pid> <x> <y>
 *
 * Brings <pid> to the front, warps the cursor to (x, y), posts a synthetic
 * mouse-move/up event so AppKit updates cursor rects, and waits briefly.
 * Used to verify native resize cursors over the splitters.
 */
#include <Carbon/Carbon.h>
#include <ApplicationServices/ApplicationServices.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    ProcessSerialNumber psn;
    CGPoint p;
    if (argc < 4) return 2;
    p.x = (float)atoi(argv[2]);
    p.y = (float)atoi(argv[3]);
    if (GetProcessForPID((pid_t)atoi(argv[1]), &psn) == noErr)
        SetFrontProcess(&psn);
    usleep(300000);
    CGWarpMouseCursorPosition(p);
    CGPostMouseEvent(p, true, 1, false, false);
    usleep(600000);
    return 0;
}
