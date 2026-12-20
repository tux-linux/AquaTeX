/* Exercise the warm compile snapshot with changing in-memory sources. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/time.h>
#include "aqx_compile.h"

static double wall_ms(void)
{
  struct timeval tv;
  gettimeofday(&tv, NULL);
  return (double)tv.tv_sec * 1000.0 + (double)tv.tv_usec / 1000.0;
}

static unsigned char *read_file(const char *path, size_t *len)
{
  FILE *f = fopen(path, "rb");
  long sz;
  unsigned char *buf;
  if (!f) return NULL;
  fseek(f, 0, SEEK_END);
  sz = ftell(f);
  rewind(f);
  if (sz < 0) { fclose(f); return NULL; }
  buf = (unsigned char *)malloc((size_t)sz + 1);
  if (!buf) { fclose(f); return NULL; }
  if (fread(buf, 1, (size_t)sz, f) != (size_t)sz)
  {
    free(buf);
    fclose(f);
    return NULL;
  }
  fclose(f);
  buf[sz] = 0;
  *len = (size_t)sz;
  return buf;
}

int main(int argc, char **argv)
{
  const char *engine, *doc, *texmf, *mode;
  unsigned char *base;
  size_t base_len, cut;
  char *marker = "\n\\end{document}\n";
  int runs, i;

  if (argc < 5)
  {
    fprintf(stderr, "usage: %s engine doc.tex texmf runs [end|start|middle|preamble|cycle|error]\n", argv[0]);
    return 2;
  }
  engine = argv[1];
  doc = argv[2];
  texmf = argv[3];
  runs = atoi(argv[4]);
  mode = argc > 5 ? argv[5] : "end";
  if (runs < 1) runs = 1;

  base = read_file(doc, &base_len);
  if (!base) { perror(doc); return 1; }
  cut = base_len;
  for (i = (int)base_len - (int)strlen(marker); i >= 0; i--)
  {
    if (memcmp(base + i, marker, strlen(marker)) == 0)
    {
      cut = (size_t)i + 1;
      break;
    }
  }
  if (cut == base_len)
  {
    fprintf(stderr, "no \\end{document} found\n");
    free(base);
    return 1;
  }

  for (i = 1; i <= runs; i++)
  {
    char line[128];
    char name[128];
    const char *use_mode = mode;
    int inject_error = 0, expect_ok = 1;
    size_t line_len, total, at;
    unsigned char *src;
    aqx_compile_result r;
    unsigned long hash = 2166136261u;
    double t0, elapsed_ms, elapsed;
    int rc;
    FILE *f;
    size_t k;

    if (strcmp(mode, "cycle") == 0)
    {
      static const char *modes[] = {"start", "middle", "end"};
      use_mode = modes[(i - 1) % 3];
    }
    if (strcmp(mode, "error") == 0)
    {
      use_mode = "end";
      inject_error = (i == 2);
      expect_ok = -1; /* error run: accept either status, but must not crash */
    }
    if (strcmp(use_mode, "start") == 0)
    {
      char begin[] = "\\begin{document}";
      size_t blen = strlen(begin);
      at = 0;
      for (k = 0; k + blen <= base_len; k++)
      {
        if (memcmp(base + k, begin, blen) == 0)
        {
          at = k + blen;
          while (at < base_len && base[at] != '\n') at++;
          if (at < base_len) at++;
          break;
        }
      }
      if (at == 0) at = 1;
    }
    else if (strcmp(use_mode, "middle") == 0)
    {
      at = base_len / 2;
      while (at < base_len && base[at] != '\n') at++;
      if (at < base_len) at++;
    }
    else if (strcmp(use_mode, "preamble") == 0)
    {
      at = 0;
      for (k = 0; k + 16 <= base_len; k++)
        if (memcmp(base + k, "\\begin{document}", 16) == 0)
        {
          at = k;
          break;
        }
      if (at == 0) at = 1;
    }
    else
      at = cut;

    if (inject_error)
      sprintf(line, "\\undefinedmacro\\par\n");
    else if (strcmp(mode, "error") == 0)
      sprintf(line, "Run 1: $x^2 + y^2 = z^2$\\par\n");
    else
      sprintf(line, "Run %d: $x^2 + y^2 = z^2$\\par\n", i);
    line_len = strlen(line);
    total = base_len + line_len;
    src = (unsigned char *)malloc(total + 1);
    if (!src) { free(base); return 1; }
    memcpy(src, base, at);
    memcpy(src + at, line, line_len);
    memcpy(src + at + line_len, base + at, base_len - at);
    src[total] = 0;

    t0 = wall_ms();
    rc = aqx_compile(engine, doc, doc, src, total, texmf, &r);
    elapsed_ms = wall_ms() - t0;
    elapsed = elapsed_ms / 1000.0;
    if (r.xdv)
      for (k = 0; k < r.xdv_len; k++)
      {
        hash ^= r.xdv[k];
        hash *= 16777619u;
      }
    fprintf(stderr, "run %d mode=%s rc=%d ok=%d xdv=%lu hash=%08lx time=%.3fs\n",
            i, use_mode, rc, r.ok, (unsigned long)r.xdv_len,
            hash, elapsed);
    if (rc != 0 || (expect_ok >= 0 && (r.ok ? 1 : 0) != expect_ok))
    {
      if (r.error) fprintf(stderr, "error: %s\n", r.error);
      if (r.log) fwrite(r.log, 1, r.log_len, stderr);
      free(src);
      aqx_compile_result_free(&r);
      break;
    }
    if (r.ok)
    {
      sprintf(name, "/tmp/aqx-vary-%d.xdv", i);
      f = fopen(name, "wb");
      if (f)
      {
        fwrite(r.xdv, 1, r.xdv_len, f);
        fclose(f);
      }
    }
    free(src);
    aqx_compile_result_free(&r);
  }

  aqx_compile_shutdown();
  free(base);
  return 0;
}
