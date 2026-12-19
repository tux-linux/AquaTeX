/* Self-test for the native formatter and TeX log parser (host or Puma). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "aqx_format.h"
#include "aqx_log.h"

static int failures = 0;

static void expect_fmt(const char *name, const char *in, const char *want)
{
  char *out = NULL;
  size_t n = 0;
  if (aqx_format_latex(in, strlen(in), 2, &out, &n) != 0 || !out)
  {
    printf("FAIL %s: formatter error\n", name);
    failures++;
    return;
  }
  if (strcmp(out, want) != 0)
  {
    printf("FAIL %s:\n--- want ---\n%s--- got ---\n%s---\n", name, want, out);
    failures++;
  }
  else
    printf("ok %s\n", name);
  free(out);
}

int main(void)
{
  const char *sample =
    "\\documentclass{article}\n"
    "\\begin{document}\n"
    "   \\begin{itemize}\n"
    "  \\item  one   \n"
    "       \\begin{verbatim}\n"
    "   raw   line\n"
    "       \\end{verbatim}\n"
    "\\item two\n"
    "\\end{itemize}\n"
    "   text % \\begin{notreal}\n"
    "\\end{document}\n";
  const char *want =
    "\\documentclass{article}\n"
    "\\begin{document}\n"
    "  \\begin{itemize}\n"
    "    \\item  one\n"
    "    \\begin{verbatim}\n"
    "   raw   line\n"
    "    \\end{verbatim}\n"
    "    \\item two\n"
    "  \\end{itemize}\n"
    "  text % \\begin{notreal}\n"
    "\\end{document}\n";
  const char *log =
    "(./simple.tex\n"
    "LaTeX2e <2026-11-01>\n"
    "! Undefined control sequence.\n"
    "l.12 \\foo\n"
    "\n"
    "! LaTeX Error: Missing \\begin{document}.\n"
    "l.3 \\documentclass\n"
    "\n"
    "! Emergency stop.\n";
  aqx_error_list list;
  aqx_parse_tex_log(log, strlen(log), &list);
  if (list.count != 2 || list.items[0].line != 12 ||
      strcmp(list.items[0].message, "Undefined control sequence.") != 0 ||
      list.items[1].line != 3)
  {
    printf("FAIL log parser: count=%d\n", list.count);
    failures++;
  }
  else
    printf("ok log parser\n");
  aqx_error_list_free(&list);

  expect_fmt("nested environments", sample, want);
  expect_fmt("leading end", "\\begin{a}\n\\end{a}\n", "\\begin{a}\n\\end{a}\n");
  expect_fmt("inline begin end", "\\begin{a}x\\end{a}\n", "\\begin{a}x\\end{a}\n");
  return failures ? 1 : 0;
}
