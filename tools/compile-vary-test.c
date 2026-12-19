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
  const char *engine, *doc, *texmf;
  unsigned char *base;
  size_t base_len, cut;
  char *marker = "\n\\end{document}\n";
  int runs, i;

  if (argc < 5)
  {
    fprintf(stderr, "usage: %s engine doc.tex texmf runs\n", argv[0]);
    return 2;
  }
  engine = argv[1];
  doc = argv[2];
  texmf = argv[3];
  runs = atoi(argv[4]);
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
    size_t line_len, total;
    unsigned char *src;
    aqx_compile_result r;
    double t0, elapsed_ms, elapsed;
    int rc;
    FILE *f;

    sprintf(line, "Run %d: $x^2 + y^2 = z^2$\\par\n", i);
    line_len = strlen(line);
    total = cut + line_len + (base_len - cut);
    src = (unsigned char *)malloc(total + 1);
    if (!src) { free(base); return 1; }
    memcpy(src, base, cut);
    memcpy(src + cut, line, line_len);
    memcpy(src + cut + line_len, base + cut, base_len - cut);
    src[total] = 0;

    t0 = wall_ms();
    rc = aqx_compile(engine, doc, doc, src, total, texmf, &r);
    elapsed_ms = wall_ms() - t0;
    elapsed = elapsed_ms / 1000.0;
    fprintf(stderr, "run %d rc=%d ok=%d xdv=%lu time=%.3fs\n",
            i, rc, r.ok, (unsigned long)r.xdv_len, elapsed);
    if (rc != 0 || !r.ok)
    {
      if (r.error) fprintf(stderr, "error: %s\n", r.error);
      if (r.log) fwrite(r.log, 1, r.log_len, stderr);
      free(src);
      aqx_compile_result_free(&r);
      break;
    }
    sprintf(name, "/tmp/aqx-vary-%d.xdv", i);
    f = fopen(name, "wb");
    if (f)
    {
      fwrite(r.xdv, 1, r.xdv_len, f);
      fclose(f);
    }
    free(src);
    aqx_compile_result_free(&r);
  }

  aqx_compile_shutdown();
  free(base);
  return 0;
}
