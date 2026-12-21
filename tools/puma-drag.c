/*
 * puma-drag.c -- synthetic mouse drag helper for Puma GUI tests.
 *
 * Compile on the Puma guest:
 *   cc -O2 -o puma-drag tools/puma-drag.c -framework Carbon \
 *      -framework ApplicationServices -framework CoreFoundation
 *
 * Usage:
 *   ./puma-drag <pid> <x1> <y1> <x2> <y2>
 *
 * Brings <pid> to the front, presses at (x1, y1), moves in 20 steps to
 * (x2, y2) while holding the button, then releases.  Used to exercise
 * splitters, sliders, text selection and window resizing.
 */
#include <Carbon/Carbon.h>
#include <ApplicationServices/ApplicationServices.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    ProcessSerialNumber psn;
    pid_t pid;
    CGPoint a, b, p;
    int i, steps;
    if (argc < 6) return 2;
    pid = (pid_t)atoi(argv[1]);
    a.x = (float)atoi(argv[2]); a.y = (float)atoi(argv[3]);
    b.x = (float)atoi(argv[4]); b.y = (float)atoi(argv[5]);
    steps = 20;
    if (GetProcessForPID(pid, &psn) == noErr) SetFrontProcess(&psn);
    usleep(200000);
    CGPostMouseEvent(a, true, 1, true, true);
    usleep(80000);
    for (i = 1; i <= steps; i++) {
        p.x = a.x + (b.x - a.x) * (float)i / (float)steps;
        p.y = a.y + (b.y - a.y) * (float)i / (float)steps;
        CGPostMouseEvent(p, true, 1, true, false);
        usleep(25000);
    }
    CGPostMouseEvent(b, true, 1, false, false);
    usleep(150000);
    return 0;
}
