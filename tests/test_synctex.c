/* Unit test for SyncTeX forward search with duplicate input paths.
 *
 * The snapshot barrier splits the root document into a synthetic preamble
 * head and a body; both SyncTeX input entries are renamed back to the root
 * basename.  Forward search must continue past an input entry that has no
 * records instead of stopping at the first matching filename.
 */
#include <stdio.h>
#include <string.h>
#include "aqx_sync.h"

/* No compile session in this unit test: myabort should simply abort. */
int aqx_engine_abort_trap(void) { return 0; }

/* Stubs for the editor hooks referenced by the vendored synctex parser. */
void editor_synctex(const char *dirname, const char *basename,
                    int basename_len, int line, int column)
{
  (void)dirname; (void)basename; (void)basename_len;
  (void)line; (void)column;
}
void editor_reset_sync(void) {}
void editor_notify_file_opened(int index, const char *path, int len)
{
  (void)index; (void)path; (void)len;
}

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

static void expect_page(aqx_sync *sync, const char *path, int line,
                        int want_ret, int want_page, const char *what)
{
  int page = -1;
  float x = -1.0f, y = -1.0f;
  int ret = aqx_sync_forward(sync, path, line, 0, &page, &x, &y);
  if (ret != want_ret || (want_ret && page != want_page))
  {
    printf("FAIL %s: ret=%d page=%d (want ret=%d page=%d)\n",
           what, ret, page, want_ret, want_page);
    failures++;
  }
  else
    printf("ok %s\n", what);
}

int main(void)
{
  /* Two inputs share "dup.tex": input 1 is the empty preamble head, input 2
     has the actual page records (lines 7 and 9). */
  static const char fixture[] =
    "SyncTeX Version:1\n"
    "Input:1:dup.tex\n"
    "Input:2:dup.tex\n"
    "Output:pdf\n"
    "Magnification:1000\n"
    "Unit:1\n"
    "X Offset:0\n"
    "Y Offset:0\n"
    "Content:\n"
    "!100\n"
    "{1\n"
    "[2,7:100,1000:2000,500,0\n"
    "x2,7:100,1000\n"
    "]\n"
    "}1\n"
    "{2\n"
    "[2,9:100,1000:2000,500,0\n"
    "x2,9:100,1000\n"
    "]\n"
    "}2\n";
  aqx_sync *sync = aqx_sync_new((const unsigned char *)fixture,
                                strlen(fixture), 1.0f);
  expect(sync != NULL, "parse duplicate-input synctex");
  if (sync)
  {
    expect_page(sync, "dup.tex", 7, 1, 0, "line 7 skips empty head -> page 0");
    expect_page(sync, "dup.tex", 9, 1, 1, "line 9 finds body record -> page 1");
    expect_page(sync, "other.tex", 7, 0, -1, "unknown path has no match");
    aqx_sync_free(sync);
  }
  if (failures)
  {
    printf("%d synctex test(s) failed\n", failures);
    return 1;
  }
  printf("all synctex tests passed\n");
  return 0;
}
