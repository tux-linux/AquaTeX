/*
 * aqx_format.c -- deterministic LaTeX indentation fallback.
 */
#include "aqx_format.h"
#include <stdlib.h>
#include <string.h>

typedef struct
{
  char *data;
  size_t len;
  size_t cap;
} fbuf;

static int fb_reserve(fbuf *b, size_t need)
{
  size_t ncap;
  char *nd;
  if (need <= b->cap) return 0;
  ncap = b->cap ? b->cap : 512;
  while (ncap < need) ncap *= 2;
  nd = (char *)realloc(b->data, ncap);
  if (!nd) return -1;
  b->data = nd;
  b->cap = ncap;
  return 0;
}

static int fb_append(fbuf *b, const char *s, size_t n)
{
  if (fb_reserve(b, b->len + n + 1) != 0) return -1;
  if (n) memcpy(b->data + b->len, s, n);
  b->len += n;
  b->data[b->len] = 0;
  return 0;
}

static int fb_putc(fbuf *b, char c)
{
  return fb_append(b, &c, 1);
}

static int is_verbatim_env(const char *name, size_t n)
{
  static const char *const names[] = {
    "verbatim", "verbatim*", "Verbatim", "Verbatim*",
    "lstlisting", "minted", "alltt", "comment", "filecontents",
    "filecontents*", NULL
  };
  int i;
  for (i = 0; names[i]; i++)
    if (strlen(names[i]) == n && memcmp(names[i], name, n) == 0)
      return 1;
  return 0;
}

/* True when the backslash at s[i] is escaped (even number of preceding
   backslashes means the command starts a token). */
static int is_command_start(const char *s, size_t i)
{
  if (s[i] != '\\') return 0;
  return 1;
}

/* Try to parse \begin{name} or \end{name} at s[i].  Returns length consumed
   and sets *is_begin and the name span; returns 0 if not a match. */
static size_t env_token(const char *s, size_t len, size_t i,
                        int *is_begin, const char **name, size_t *name_len)
{
  int begin;
  size_t j, start;
  if (i + 7 > len) return 0;
  if (!is_command_start(s, i)) return 0;
  if (memcmp(s + i + 1, "begin{", 6) == 0)
    begin = 1;
  else if (memcmp(s + i + 1, "end{", 4) == 0)
    begin = 0;
  else
    return 0;
  start = i + (begin ? 7 : 5);
  for (j = start; j < len; j++)
  {
    if (s[j] == '}') break;
    if (s[j] == '\n' || s[j] == '\r') return 0;
  }
  if (j >= len || j == start) return 0;
  *is_begin = begin;
  *name = s + start;
  *name_len = j - start;
  return j + 1 - i;
}

/* Find an unescaped percent sign (start of a TeX comment). */
static size_t find_comment(const char *s, size_t len)
{
  size_t i;
  for (i = 0; i < len; i++)
  {
    if (s[i] == '%')
    {
      size_t bs = 0, k = i;
      while (k > 0 && s[k - 1] == '\\')
      {
        bs++;
        k--;
      }
      if ((bs % 2) == 0) return i;
    }
  }
  return len;
}

/* Scan a formatted line for \begin/\end tokens, ignoring comments. */
static void scan_envs(const char *s, size_t len, int *depth,
                      int *verbatim_depth, char *vname, size_t *vname_len)
{
  size_t i = 0, end = find_comment(s, len);
  while (i < end)
  {
    int begin;
    const char *name;
    size_t nlen;
    size_t used;
    if (s[i] == '\\' && i + 1 < end)
    {
      used = env_token(s, end, i, &begin, &name, &nlen);
      if (used > 0)
      {
        if (begin)
        {
          (*depth)++;
          if (is_verbatim_env(name, nlen))
          {
            *verbatim_depth = *depth;
            if (vname && vname_len)
            {
              size_t cp = nlen < 127 ? nlen : 127;
              memcpy(vname, name, cp);
              vname[cp] = 0;
              *vname_len = cp;
            }
          }
        }
        else
        {
          if (*depth > 0) (*depth)--;
          if (*verbatim_depth > *depth)
          {
            *verbatim_depth = 0;
            if (vname && vname_len) { vname[0] = 0; *vname_len = 0; }
          }
        }
        i += used;
        continue;
      }
      /* skip escaped character (e.g. \\) so we don't see a false token */
      i += 2;
      continue;
    }
    i++;
  }
}

int aqx_format_latex(const char *input, size_t input_len, int indent_width,
                     char **output, size_t *output_len)
{
  fbuf out;
  size_t pos = 0;
  int depth = 0;
  int verbatim_depth = 0;
  char vname[128];
  size_t vname_len = 0;
  vname[0] = 0;

  if (!output || !output_len) return -1;
  *output = NULL;
  *output_len = 0;
  if (indent_width < 1) indent_width = 2;
  if (indent_width > 16) indent_width = 16;
  memset(&out, 0, sizeof(out));
  if (fb_reserve(&out, 64) != 0) return -1;
  out.data[0] = 0;

  while (pos < input_len)
  {
    size_t line_start = pos, line_end;
    size_t n;
    int had_nl = 0;
    const char *line;
    size_t i, first;

    while (pos < input_len && input[pos] != '\n') pos++;
    line_end = pos;
    if (pos < input_len && input[pos] == '\n')
    {
      had_nl = 1;
      pos++;
    }
    n = line_end - line_start;
    line = input + line_start;
    /* strip trailing CR and trailing spaces/tabs */
    while (n > 0 && (line[n - 1] == '\r' || line[n - 1] == ' ' ||
                     line[n - 1] == '\t'))
      n--;

    if (verbatim_depth > 0)
    {
      const char *raw = input + line_start;
      size_t scan_len = line_end - line_start;
      size_t rf;
      int closes = 0;
      while (scan_len > 0 && raw[scan_len - 1] == '\r') scan_len--;
      for (rf = 0; rf < scan_len; rf++)
        if (raw[rf] != ' ' && raw[rf] != '\t') break;
      /* A line whose first token is the matching \end{verbatim} closes the
         block and is indented at the outer level; body lines stay verbatim. */
      if (vname_len > 0 && rf < scan_len && raw[rf] == '\\' &&
          rf + 5 + vname_len <= scan_len &&
          memcmp(raw + rf, "\\end{", 5) == 0 &&
          memcmp(raw + rf + 5, vname, vname_len) == 0 &&
          raw[rf + 5 + vname_len] == '}')
      {
        closes = 1;
        if (depth > 0) depth--;
        verbatim_depth = 0;
        vname_len = 0;
        vname[0] = 0;
        for (i = 0; i < (size_t)depth * (size_t)indent_width; i++)
          if (fb_putc(&out, ' ') != 0) goto oom;
        if (fb_append(&out, raw + rf, scan_len - rf) != 0) goto oom;
      }
      else
      {
        if (fb_append(&out, raw, scan_len) != 0) goto oom;
      }
      (void)closes;
      if (had_nl && fb_putc(&out, '\n') != 0) goto oom;
      continue;
    }

    /* blank line: keep it empty */
    for (first = 0; first < n; first++)
      if (line[first] != ' ' && line[first] != '\t') break;
    if (first >= n)
    {
      if (had_nl && fb_putc(&out, '\n') != 0) goto oom;
      continue;
    }

    /* check for leading \end{...} */
    {
      int starts_end = 0;
      if (line[first] == '\\' && first + 5 < n &&
          memcmp(line + first, "\\end{", 5) == 0)
        starts_end = 1;
      if (starts_end && depth > 0) depth--;

      for (i = 0; i < (size_t)depth * (size_t)indent_width; i++)
        if (fb_putc(&out, ' ') != 0) goto oom;

      /* emit trimmed line (leading whitespace replaced) */
      if (fb_append(&out, line + first, n - first) != 0) goto oom;

      /* scan environments after the formatted content */
      {
        const char *trim = line + first;
        size_t tlen = n - first;
        if (starts_end)
        {
          /* the leading \end token was already accounted for; skip it */
          int begin;
          const char *name;
          size_t nlen;
          size_t used = env_token(trim, tlen, 0, &begin, &name, &nlen);
          if (used > 0)
          {
            int dummy_verbatim = verbatim_depth;
            if (used < tlen)
              scan_envs(trim + used, tlen - used, &depth, &verbatim_depth, vname, &vname_len);
            else
              (void)dummy_verbatim;
            /* if this end closed the verbatim env, depth already adjusted
               by the pre-decrement above */
          }
          else
          {
            scan_envs(trim, tlen, &depth, &verbatim_depth, vname, &vname_len);
          }
        }
        else
        {
          scan_envs(trim, tlen, &depth, &verbatim_depth, vname, &vname_len);
        }
      }
      if (had_nl && fb_putc(&out, '\n') != 0) goto oom;
    }
  }

  *output = out.data;
  *output_len = out.len;
  return 0;

oom:
  if (out.data) free(out.data);
  return -1;
}
