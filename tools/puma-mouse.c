/*
 * puma-mouse.c -- synthetic single mouse down/up helper for Puma GUI tests.
 *
 * Compile on the Puma guest:
 *   cc -O2 -o puma-mouse tools/puma-mouse.c -framework Carbon \
 *      -framework ApplicationServices -framework CoreFoundation
 *
 * Usage:
 *   ./puma-mouse <pid> <x> <y> <1|0>
 *
 * Brings <pid> to the front, then posts one CGPostMouseEvent at screen
 * coordinates (x, y) with button down (1) or up (0).  Call twice to click.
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
    CGPoint p;
    int down;
    if (argc < 5) return 2;
    pid = (pid_t)atoi(argv[1]);
    p.x = (float)atoi(argv[2]);
    p.y = (float)atoi(argv[3]);
    down = atoi(argv[4]);
    if (GetProcessForPID(pid, &psn) == noErr) SetFrontProcess(&psn);
    usleep(200000);
    CGPostMouseEvent(p, true, 1, down ? true : false, down ? true : false);
    usleep(150000);
    return 0;
}
