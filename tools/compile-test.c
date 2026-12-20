/* Headless test for the AquaTeX compile client. */
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include "aqx_compile.h"

int main(int argc, char **argv)
{
  aqx_compile_result r;
  const char *engine, *doc, *texmf;
  unsigned char *override = 0;
  size_t override_len = 0;
  FILE *f;
  int repeat = 1;
  int run;

  if (argc < 3)
  {
    fprintf(stderr,
            "usage: %s engine doc.tex [texmf] [override.tex] [repeat]\n",
            argv[0]);
    return 2;
  }
  engine = argv[1];
  doc = argv[2];
  texmf = argc > 3 ? argv[3] : getenv("AQ_TEXMF");
  if (argc > 4)
  {
    long sz;
    f = fopen(argv[4], "rb");
    if (!f) { perror(argv[4]); return 1; }
    fseek(f, 0, SEEK_END); sz = ftell(f); rewind(f);
    override = (unsigned char *)malloc((size_t)sz);
    if (!override || fread(override, 1, (size_t)sz, f) != (size_t)sz)
    { fprintf(stderr, "read failed\n"); return 1; }
    fclose(f);
    override_len = (size_t)sz;
  }
  if (argc > 5)
  {
    repeat = atoi(argv[5]);
    if (repeat < 1) repeat = 1;
  }

  for (run = 1; run <= repeat; run++)
  {
    clock_t t0 = clock();
    int rc = aqx_compile(engine, doc, argc > 4 ? doc : NULL,
                         override, override_len, texmf, &r);
    double elapsed = (double)(clock() - t0) / (double)CLOCKS_PER_SEC;
    if (rc != 0)
    {
      fprintf(stderr, "run %d compile setup failed: %s\n", run,
              r.error ? r.error : "?");
      return 1;
    }
    fprintf(stderr,
            "run %d ok=%d exit=%d xdv=%lu log=%lu error=%s time=%.2fs\n",
            run, r.ok, r.exit_code, (unsigned long)r.xdv_len,
            (unsigned long)r.log_len, r.error ? r.error : "(none)",
            elapsed);
    if (r.xdv)
    {
      f = fopen("/tmp/aqx-compile-test.xdv", "wb");
      if (f) { fwrite(r.xdv, 1, r.xdv_len, f); fclose(f); }
    }
    if (r.synctex)
    {
      f = fopen("/tmp/aqx-compile-test.synctex", "wb");
      if (f) { fwrite(r.synctex, 1, r.synctex_len, f); fclose(f); }
      fprintf(stderr, "synctex=%lu scale=%f\n",
              (unsigned long)r.synctex_len, (double)r.tex_scale);
    }
    if (r.log) fwrite(r.log, 1, r.log_len, stderr);
    aqx_compile_result_free(&r);
  }
  aqx_compile_shutdown();
  if (override) free(override);
  return 0;
}
