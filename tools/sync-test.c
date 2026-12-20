/* Query a dumped SyncTeX file: sync-test <synctex> <path> <line>... */
#include <stdio.h>
#include <stdlib.h>
#include "aqx_sync.h"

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
  buf = (unsigned char *)malloc((size_t)sz);
  if (!buf) { fclose(f); return NULL; }
  if (fread(buf, 1, (size_t)sz, f) != (size_t)sz)
  {
    free(buf);
    fclose(f);
    return NULL;
  }
  fclose(f);
  *len = (size_t)sz;
  return buf;
}

int main(int argc, char **argv)
{
  size_t len;
  unsigned char *data;
  aqx_sync *sync;
  int i;
  if (argc < 4)
  {
    fprintf(stderr, "usage: %s synctex path line...\n", argv[0]);
    return 2;
  }
  data = read_file(argv[1], &len);
  if (!data) { perror(argv[1]); return 1; }
  sync = aqx_sync_new(data, len, 0.0000152590219f);
  if (!sync) { fprintf(stderr, "cannot parse synctex\n"); return 1; }
  for (i = 3; i < argc; i++)
  {
    int line = atoi(argv[i]);
    int page = 0;
    float x = 0, y = 0;
    if (aqx_sync_forward(sync, argv[2], line, 0, &page, &x, &y))
      printf("line %d -> page %d at %.1f,%.1f\n", line, page, x, y);
    else
      printf("line %d -> no match\n", line);
  }
  aqx_sync_free(sync);
  free(data);
  return 0;
}
