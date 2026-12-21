/* Verify a crashing engine is trapped and failed restarts are rate-limited. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "aqx_compile.h"

static int failures = 0;

static void check(int ok, const char *what)
{
    if (ok)
        printf("ok %s\n", what);
    else
    {
        printf("FAIL %s\n", what);
        failures++;
    }
}

static int line_count(const char *path)
{
    FILE *f = fopen(path, "r");
    int lines = 0, c;
    if (!f) return 0;
    while ((c = fgetc(f)) != EOF)
        if (c == '\n') lines++;
    fclose(f);
    return lines;
}

int main(void)
{
    static const char doc[] =
        "\\documentclass{article}\n\\begin{document}\nhi\n\\end{document}\n";
    char script[256], count[256], cmd[600], err[512];
    FILE *f;
    int i, spawns = 0, saw_cooldown = 0;
    aqx_compile_result r;

    sprintf(script, "/tmp/aqx-crash-engine-%d.sh", (int)getpid());
    sprintf(count, "/tmp/aqx-crash-count-%d.txt", (int)getpid());
    unlink(count);
    f = fopen(script, "w");
    if (!f) { perror("script"); return 1; }
    fprintf(f, "#!/bin/sh\necho spawn >> %s\nexit 1\n", count);
    fclose(f);
    chmod(script, 0755);

    err[0] = 0;
    for (i = 0; i < 6; i++)
    {
        memset(&r, 0, sizeof(r));
        {
            int rc = aqx_compile_preview(script, script, script,
                                         (const unsigned char *)doc,
                                         sizeof(doc) - 1, "/tmp", &r);
            if (rc < 0)
            {
                check(1, "engine crash returns failure instead of aborting");
                if (r.error && strstr(r.error, "waiting before restart") &&
                    !saw_cooldown)
                    saw_cooldown = 1;
                if (r.error && i == 0)
                {
                    strncpy(err, r.error, sizeof(err) - 1);
                    err[sizeof(err) - 1] = 0;
                }
            }
            else
            {
                check(0, "engine crash returns failure instead of aborting");
            }
            aqx_compile_result_free(&r);
        }
    }
    spawns = line_count(count);
    {
        char what[160];
        sprintf(what, "repeated crashes use cooldown after %d spawn(s)", spawns);
        check(spawns >= 1 && spawns <= 2, what);
    }
    check(saw_cooldown, "cooldown message shown on repeated crash retries");

    aqx_compile_shutdown();
    unlink(script);
    unlink(count);
    if (failures)
    {
        printf("%d engine crash test(s) failed\n", failures);
        return 1;
    }
    printf("all engine crash tests passed\n");
    return 0;
}
