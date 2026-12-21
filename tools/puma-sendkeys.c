/*
 * puma-sendkeys.c - synthetic keyboard input helper for Mac OS X 10.1 tests.
 *
 * Compile on the Puma guest:
 *   cc -o puma-sendkeys puma-sendkeys.c -framework Carbon -framework ApplicationServices
 *
 * Usage:
 *   ./puma-sendkeys <pid> [-a] <text>
 *
 * Brings the process with <pid> to the front, then posts US-keyboard events
 * for <text>.  With -a, Return is appended (handy for typing a shell command).
 *
 * Escapes and key names:
 *   \n \r \t \e \b \\          newline, return, tab, escape, backspace, backslash
 *   {enter} {tab} {esc} {delete} {space}
 *   {up} {down} {left} {right} {home} {end} {pageup} {pagedown}
 *   {cmd+t} {cmd+shift+d} {ctrl+c} {alt+left}  modifier chords (cmd/shift/alt/ctrl)
 *
 * Example:
 *   ./puma-sendkeys 2395 -a 'ls -lg /usr/bin; touch /tmp/done'
 *   ./puma-sendkeys 2395 '{cmd+t}'
 *   ./puma-sendkeys 2395 '{cmd+shift+d}'
 *
 * Notes:
 * - On OS X 10.1 (Puma) this uses the old Carbon Process Manager and
 *   CGPostKeyboardEvent(); it must run in the logged-in GUI session.  It works
 *   over SSH when launched as the same user, but the WindowServer must be
 *   reachable and AquaTerm/event target must accept synthetic events.
 * - The target app needs to be frontmost for key events to reach it; this
 *   helper calls SetFrontProcess().  There may be a short delay before the
 *   WindowServer routes events to the newly active app.
 * - TIOCSTI injection into a pty failed with EPERM on Puma, so posting
 *   keyboard events is the reliable alternative for GUI testing.
 */
#include <Carbon/Carbon.h>
#include <ApplicationServices/ApplicationServices.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct {
    int keycode;
    int shift;
} KeyInfo;

static const int letter_codes[26] = {
    0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46,
    45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6
};

static const int digit_codes[10] = {
    29, 18, 19, 20, 21, 23, 22, 26, 28, 25
};

static KeyInfo key_for_char(unsigned char c)
{
    KeyInfo k = { -1, 0 };
    if (c >= 'a' && c <= 'z') {
        k.keycode = letter_codes[c - 'a'];
        return k;
    }
    if (c >= 'A' && c <= 'Z') {
        k.keycode = letter_codes[c - 'A'];
        k.shift = 1;
        return k;
    }
    if (c >= '0' && c <= '9') {
        k.keycode = digit_codes[c - '0'];
        return k;
    }
    switch (c) {
    case '-': k.keycode = 27; break;
    case '_': k.keycode = 27; k.shift = 1; break;
    case '=': k.keycode = 24; break;
    case '+': k.keycode = 24; k.shift = 1; break;
    case '[': k.keycode = 33; break;
    case '{': k.keycode = 33; k.shift = 1; break;
    case ']': k.keycode = 30; break;
    case '}': k.keycode = 30; k.shift = 1; break;
    case '\\': k.keycode = 42; break;
    case '|': k.keycode = 42; k.shift = 1; break;
    case ';': k.keycode = 41; break;
    case ':': k.keycode = 41; k.shift = 1; break;
    case '\'': k.keycode = 39; break;
    case '"': k.keycode = 39; k.shift = 1; break;
    case ',': k.keycode = 43; break;
    case '<': k.keycode = 43; k.shift = 1; break;
    case '.': k.keycode = 47; break;
    case '>': k.keycode = 47; k.shift = 1; break;
    case '/': k.keycode = 44; break;
    case '?': k.keycode = 44; k.shift = 1; break;
    case '`': k.keycode = 50; break;
    case '~': k.keycode = 50; k.shift = 1; break;
    case ' ': k.keycode = 49; break;
    default:
        if (c >= '!' && c <= ')') {
            /* US layout: !..) are the 1..9,0 keys. */
            static const char shifted[] = "!@#$%^&*()";
            const char *p = strchr(shifted, (int)c);
            if (p) {
                int digit = (int)(p - shifted) + 1;
                if (digit == 10) digit = 0;
                k.keycode = digit_codes[digit];
                k.shift = 1;
            }
        }
        break;
    }
    return k;
}

static void post_key(int keycode, unsigned char ch, int down)
{
    CGPostKeyboardEvent((CGCharCode)ch, (CGKeyCode)keycode, down ? true : false);
}

static void post_char(unsigned char c)
{
    KeyInfo k = key_for_char(c);
    if (k.keycode < 0) return;
    if (k.shift) post_key(56, 0, 1);
    post_key(k.keycode, c, 1);
    post_key(k.keycode, c, 0);
    if (k.shift) post_key(56, 0, 0);
    usleep(10000);
}

static void post_named_key(const char *name, unsigned char ch)
{
    static const struct { const char *name; int keycode; } keys[] = {
        { "enter", 36 }, { "return", 36 }, { "tab", 48 },
        { "space", 49 }, { "delete", 51 }, { "backspace", 51 },
        { "esc", 53 }, { "escape", 53 },
        { "home", 115 }, { "pageup", 116 }, { "del", 117 },
        { "end", 119 }, { "pagedown", 121 },
        { "left", 123 }, { "right", 124 }, { "down", 125 }, { "up", 126 },
        { "f1", 122 }, { "f2", 120 }, { "f3", 99 }, { "f4", 118 },
        { "f5", 96 }, { "f6", 97 }, { "f7", 98 }, { "f8", 100 },
        { "f9", 101 }, { "f10", 109 }, { "f11", 103 }, { "f12", 111 }
    };
    unsigned int i;
    for (i = 0; i < sizeof(keys) / sizeof(keys[0]); i++) {
        if (strcmp(name, keys[i].name) == 0) {
            post_key(keys[i].keycode, ch, 1);
            post_key(keys[i].keycode, ch, 0);
            usleep(30000);
            return;
        }
    }
}

static int post_chord(const char *spec)
{
    char buf[64];
    char *parts[8];
    int nparts = 0;
    char *p;
    int mods[4];
    int nmods = 0;
    int keycode = -1;
    unsigned char ch = 0;
    int i;
    if (strlen(spec) >= sizeof(buf)) return 0;
    strcpy(buf, spec);
    p = buf;
    while (p && nparts < 8) {
        parts[nparts++] = p;
        p = strchr(p, '+');
        if (p) *p++ = '\0';
    }
    if (nparts < 2) return 0;
    for (i = 0; i < nparts - 1; i++) {
        if (strcmp(parts[i], "cmd") == 0 || strcmp(parts[i], "command") == 0)
            mods[nmods++] = 55;
        else if (strcmp(parts[i], "shift") == 0)
            mods[nmods++] = 56;
        else if (strcmp(parts[i], "opt") == 0 || strcmp(parts[i], "alt") == 0)
            mods[nmods++] = 58;
        else if (strcmp(parts[i], "ctrl") == 0 || strcmp(parts[i], "control") == 0)
            mods[nmods++] = 59;
        else
            return 0;
    }
    {
        char *part = parts[nparts - 1];
        KeyInfo k = key_for_char((unsigned char)part[0]);
        if (strlen(part) == 1 && k.keycode >= 0) {
            keycode = k.keycode;
            ch = (unsigned char)part[0];
        } else {
            static const struct { const char *name; int keycode; } keys[] = {
                { "enter", 36 }, { "return", 36 }, { "tab", 48 },
                { "space", 49 }, { "delete", 51 }, { "esc", 53 },
                { "left", 123 }, { "right", 124 },
                { "down", 125 }, { "up", 126 },
                { "home", 115 }, { "end", 119 }
            };
            unsigned int j;
            for (j = 0; j < sizeof(keys) / sizeof(keys[0]); j++) {
                if (strcmp(part, keys[j].name) == 0) {
                    keycode = keys[j].keycode;
                    ch = 0;
                    break;
                }
            }
        }
    }
    if (keycode < 0) return 0;
    for (i = 0; i < nmods; i++) post_key(mods[i], 0, 1);
    post_key(keycode, ch, 1);
    post_key(keycode, ch, 0);
    for (i = nmods - 1; i >= 0; i--) post_key(mods[i], 0, 0);
    usleep(60000);
    return 1;
}

static void type_text(const char *s, int append_return)
{
    while (*s) {
        if (*s == '\\' && s[1]) {
            s++;
            switch (*s) {
            case 'n':
            case 'r': post_key(36, '\r', 1); post_key(36, '\r', 0); break;
            case 't': post_key(48, '\t', 1); post_key(48, '\t', 0); break;
            case 'e': post_key(53, 27, 1); post_key(53, 27, 0); break;
            case 'b': post_key(51, 8, 1); post_key(51, 8, 0); break;
            case '\\': post_char('\\'); break;
            default: post_char((unsigned char)*s); break;
            }
            usleep(10000);
            s++;
        } else if (*s == '{') {
            const char *end = strchr(s + 1, '}');
            if (end) {
                char spec[64];
                size_t len = (size_t)(end - (s + 1));
                if (len < sizeof(spec)) {
                    memcpy(spec, s + 1, len);
                    spec[len] = '\0';
                    if (strchr(spec, '+')) {
                        if (!post_chord(spec))
                            fprintf(stderr, "unknown chord: {%s}\n", spec);
                    } else {
                        post_named_key(spec, 0);
                    }
                }
                s = end + 1;
            } else {
                post_char((unsigned char)*s++);
            }
        } else {
            post_char((unsigned char)*s++);
        }
    }
    if (append_return) {
        post_key(36, '\r', 1);
        post_key(36, '\r', 0);
        usleep(30000);
    }
}

int main(int argc, char **argv)
{
    ProcessSerialNumber psn;
    pid_t pid;
    int append_return = 0;
    const char *text;
    if (argc < 3) {
        fprintf(stderr,
            "usage: %s <pid> [-a] <text>\n"
            "  -a  append Return after text\n"
            "  escapes: \\n \\r \\t \\e \\b \\\\\n"
            "  keys/chords: {enter} {tab} {esc} {delete} {space} "
            "{up} {down} {left} {right} {home} {end} {cmd+t} {cmd+shift+d}\n",
            argv[0]);
        return 2;
    }
    pid = (pid_t)atoi(argv[1]);
    if (argc >= 4 && strcmp(argv[2], "-a") == 0) {
        append_return = 1;
        text = argv[3];
    } else {
        text = argv[2];
    }
    if (GetProcessForPID(pid, &psn) != noErr) {
        fprintf(stderr, "GetProcessForPID(%d) failed\n", (int)pid);
        return 1;
    }
    if (SetFrontProcess(&psn) != noErr) {
        fprintf(stderr, "SetFrontProcess failed\n");
        return 1;
    }
    usleep(350000);
    type_text(text, append_return);
    return 0;
}
