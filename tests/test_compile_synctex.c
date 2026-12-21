/* Integration regression test: compile through the snapshot barrier and check
 * SyncTeX forward search before and after a warm edit. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "aqx_compile.h"
#include "aqx_sync.h"

static int failures = 0;

static void expect(int ok, const char *what)
{
  if (ok)
    printf("ok %s\n", what);
  else
  {
    printf("FAIL %s\n", what);
    failures++;
  }
}

static unsigned char *read_file(const char *path, size_t *out_len)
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
    free(buf); fclose(f); return NULL;
  }
  fclose(f);
  buf[sz] = 0;
  *out_len = (size_t)sz;
  return buf;
}

static int contains_bytes(const unsigned char *data, size_t len,
                          const char *needle)
{
  size_t nlen = strlen(needle), i;
  if (!data || !nlen || len < nlen) return 0;
  for (i = 0; i + nlen <= len; i++)
    if (memcmp(data + i, needle, nlen) == 0)
      return 1;
  return 0;
}

static unsigned long fnv1a(const unsigned char *data, size_t len)
{
  unsigned long h = 2166136261u;
  size_t i;
  for (i = 0; i < len; i++)
  {
    h ^= data[i];
    h *= 16777619u;
  }
  return h;
}

static void check_forward(aqx_sync *sync, const char *label)
{
  static const struct { int line; int page; } cases[] = {
    {3, 0}, {5, 1}, {7, 2}
  };
  int i;
  for (i = 0; i < (int)(sizeof(cases) / sizeof(cases[0])); i++)
  {
    int page = -1;
    float x = -1.0f, y = -1.0f;
    int ret = aqx_sync_forward(sync, "multi.tex", cases[i].line, 0,
                               &page, &x, &y);
    char what[128];
    sprintf(what, "%s line %d -> page %d", label, cases[i].line,
            cases[i].page);
    if (ret != 1 || page != cases[i].page)
    {
      printf("FAIL %s (got ret=%d page=%d)\n", what, ret, page);
      failures++;
    }
    else
      printf("ok %s\n", what);
    {
      int fline = 0, fcol = 0;
      int pret = aqx_sync_page_first_line(sync, cases[i].page, "multi.tex",
                                          &fline, &fcol);
      sprintf(what, "%s page %d first line %d", label, cases[i].page,
              cases[i].line);
      if (pret != 1 || fline != cases[i].line)
      {
        printf("FAIL %s (got ret=%d line=%d)\n", what, pret, fline);
        failures++;
      }
      else
        printf("ok %s\n", what);
    }
  }
}

static void check_result(const aqx_compile_result *r, const char *label,
                         unsigned long *hash_out)
{
  aqx_sync *sync;
  char what[160];
  if (!r->ok || !r->xdv || r->xdv_len == 0)
  {
    printf("FAIL %s: compile failed (ok=%d error=%s)\n", label, r->ok,
           r->error ? r->error : "(none)");
    failures++;
    return;
  }
  sprintf(what, "%s compile produces XDV", label);
  expect(1, what);
  sprintf(what, "%s log hides barrier filename", label);
  expect(!contains_bytes((const unsigned char *)r->log, r->log_len,
                         "aqx-snapshot-barrier"), what);
  sprintf(what, "%s synctex hides barrier filename", label);
  expect(!contains_bytes(r->synctex, r->synctex_len,
                         "aqx-snapshot-barrier"), what);
  sprintf(what, "%s synctex names root document", label);
  expect(contains_bytes(r->synctex, r->synctex_len, "multi.tex"), what);
  if (hash_out) *hash_out = fnv1a(r->xdv, r->xdv_len);

  sync = aqx_sync_new(r->synctex, r->synctex_len, r->tex_scale);
  sprintf(what, "%s synctex parses", label);
  expect(sync != NULL, what);
  if (sync)
  {
    check_forward(sync, label);
    aqx_sync_free(sync);
  }
}

int main(int argc, char **argv)
{
  const char *engine, *doc, *texmf;
  unsigned char *base, *edited, *p;
  size_t base_len, edited_len, mark = 0, tail;
  static const char marker[] = "\\end{document}";
  static const char insert[] = "Warm edit line.\n";
  const char *hit;
  aqx_compile_result r1, r2;
  unsigned long hash1 = 0, hash2 = 0;

  if (argc < 4)
  {
    fprintf(stderr, "usage: %s engine doc.tex texmf\n", argv[0]);
    return 2;
  }
  engine = argv[1];
  doc = argv[2];
  texmf = argv[3];
  base = read_file(doc, &base_len);
  if (!base)
  {
    perror(doc);
    return 1;
  }
  memset(&r1, 0, sizeof(r1));
  memset(&r2, 0, sizeof(r2));

  if (aqx_compile(engine, doc, doc, base, base_len, texmf, &r1) != 0)
  {
    printf("FAIL cold compile setup: %s\n",
           r1.error ? r1.error : "(none)");
    free(base);
    return 1;
  }
  check_result(&r1, "cold", &hash1);
  aqx_compile_result_free(&r1);

  hit = strstr((const char *)base, marker);
  if (hit)
    mark = (size_t)(hit - (const char *)base);
  if (!hit)
  {
    printf("FAIL fixture has no \\end{document}\n");
    free(base);
    aqx_compile_shutdown();
    return 1;
  }
  tail = base_len - mark;
  edited_len = mark + sizeof(insert) - 1 + tail;
  edited = (unsigned char *)malloc(edited_len + 1);
  if (!edited)
  {
    free(base);
    aqx_compile_shutdown();
    return 1;
  }
  p = edited;
  memcpy(p, base, mark); p += mark;
  memcpy(p, insert, sizeof(insert) - 1); p += sizeof(insert) - 1;
  memcpy(p, base + mark, tail);
  edited[edited_len] = 0;

  if (aqx_compile(engine, doc, doc, edited, edited_len, texmf, &r2) != 0)
  {
    printf("FAIL warm compile setup: %s\n",
           r2.error ? r2.error : "(none)");
    free(base);
    free(edited);
    aqx_compile_shutdown();
    return 1;
  }
  check_result(&r2, "warm", &hash2);
  expect(hash1 != hash2, "warm edit changes XDV");
  aqx_compile_result_free(&r2);

  free(base);
  free(edited);
  aqx_compile_shutdown();
  if (failures)
  {
    printf("%d compile/synctex test(s) failed\n", failures);
    return 1;
  }
  printf("all compile/synctex tests passed\n");
  return 0;
}
