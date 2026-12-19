/*
 * aqx_log.c -- lightweight TeX log error parser.
 */
#include "aqx_log.h"
#include <stdlib.h>
#include <string.h>

static char *dup_range(const char *s, size_t n)
{
  char *p;
  while (n > 0 && (s[n - 1] == '\r' || s[n - 1] == ' ' || s[n - 1] == '\t'))
    n--;
  while (n > 0 && (*s == ' ' || *s == '\t'))
  {
    s++;
    n--;
  }
  p = (char *)malloc(n + 1);
  if (!p) return NULL;
  if (n) memcpy(p, s, n);
  p[n] = 0;
  return p;
}

void aqx_error_list_init(aqx_error_list *list)
{
  if (!list) return;
  memset(list, 0, sizeof(*list));
}

void aqx_error_list_free(aqx_error_list *list)
{
  int i;
  if (!list) return;
  for (i = 0; i < list->count; i++)
  {
    if (list->items[i].file) free(list->items[i].file);
    if (list->items[i].message) free(list->items[i].message);
  }
  if (list->items) free(list->items);
  memset(list, 0, sizeof(*list));
}

static int add_error(aqx_error_list *list, int line, char *file, char *msg)
{
  int i;
  if (!msg) return -1;
  for (i = 0; i < list->count; i++)
  {
    if (list->items[i].line == line && list->items[i].message &&
        strcmp(list->items[i].message, msg) == 0 &&
        ((!file && !list->items[i].file) ||
         (file && list->items[i].file &&
          strcmp(file, list->items[i].file) == 0)))
    {
      free(msg);
      if (file) free(file);
      return 0;
    }
  }
  if (list->count >= 200)
  {
    free(msg);
    if (file) free(file);
    return 0;
  }
  if (list->count >= list->cap)
  {
    int ncap = list->cap ? list->cap * 2 : 8;
    aqx_tex_error *ni = (aqx_tex_error *)realloc(list->items,
                                (size_t)ncap * sizeof(aqx_tex_error));
    if (!ni) { free(msg); if (file) free(file); return -1; }
    list->items = ni;
    list->cap = ncap;
  }
  list->items[list->count].line = line;
  list->items[list->count].file = file;
  list->items[list->count].message = msg;
  list->count++;
  return 0;
}

/* Guess the currently open source file from TeX's "(./file.tex" traces. */
static void update_current_file(const char *line, size_t n, char **cur)
{
  size_t i = 0;
  while (i < n)
  {
    if (line[i] == '(')
    {
      size_t j = i + 1;
      size_t start;
      while (j < n && (line[j] == '.' || line[j] == '/' || line[j] == ' '))
        j++;
      start = j;
      while (j < n && line[j] != ')' && line[j] != ' ' && line[j] != '\t' &&
             line[j] != '(' && line[j] != '[' && line[j] != '\r')
        j++;
      if (j > start && (line[j - 1] == 'x' || line[j - 1] == 'y' ||
                        line[j - 1] == 'b') &&
          j - start > 4)
      {
        size_t k;
        int has_tex = 0;
        for (k = start; k + 4 <= j; k++)
          if (memcmp(line + k, ".tex", 4) == 0) { has_tex = 1; break; }
        if (has_tex)
        {
          size_t flen = 0;
          const char *f = line + start;
          /* strip ./ prefix */
          if (j - start > 2 && f[0] == '.' && f[1] == '/')
          {
            f += 2;
            flen = j - start - 2;
          }
          else
          {
            flen = j - start;
          }
          if (flen > 0)
          {
            char *s = dup_range(f, flen);
            if (s)
            {
              if (*cur) free(*cur);
              *cur = s;
            }
            i = j;
            continue;
          }
        }
      }
    }
    i++;
  }
}

int aqx_parse_tex_log(const char *log, size_t len, aqx_error_list *list)
{
  size_t pos = 0;
  char *cur_file = NULL;
  if (!list) return -1;
  aqx_error_list_init(list);
  if (!log || len == 0) return 0;

  while (pos < len)
  {
    size_t start = pos, end, next;
    const char *line;
    size_t n;
    while (pos < len && log[pos] != '\n') pos++;
    end = pos;
    next = (pos < len && log[pos] == '\n') ? pos + 1 : pos;
    line = log + start;
    n = end - start;
    while (n > 0 && line[n - 1] == '\r') n--;

    update_current_file(line, n, &cur_file);

    if (n >= 2 && line[0] == '!' && line[1] == ' ')
    {
      char *msg = dup_range(line + 2, n - 2);
      int line_no = 0;
      size_t p = next;
      int look;
      /* look ahead for "l.<number>" */
      for (look = 0; look < 35 && p < len; look++)
      {
        size_t ls = p, le;
        while (p < len && log[p] != '\n') p++;
        le = p;
        if (p < len && log[p] == '\n') p++;
        while (le > ls && log[le - 1] == '\r') le--;
        if (le - ls >= 2 && log[ls] == 'l' && log[ls + 1] == '.')
        {
          size_t q = ls + 2;
          int v = 0, has = 0;
          while (q < le && log[q] >= '0' && log[q] <= '9')
          {
            v = v * 10 + (log[q] - '0');
            has = 1;
            q++;
          }
          if (has)
          {
            line_no = v;
            break;
          }
        }
        /* stop looking if another error starts */
        if (le - ls >= 2 && log[ls] == '!' && log[ls + 1] == ' ')
          break;
      }
      if (msg)
      {
        char *file = cur_file ? dup_range(cur_file, strlen(cur_file)) : NULL;
        /* Skip the generic emergency-stop banner when a real error exists
           earlier; if it is the only error keep it with line 0. */
        int is_banner = (strcmp(msg, "Emergency stop.") == 0 ||
                         strncmp(msg, "==> Fatal error occurred", 23) == 0);
        if (!(is_banner && line_no == 0 && list->count > 0))
          add_error(list, line_no, file, msg);
        else
        {
          if (file) free(file);
          free(msg);
        }
      }
    }

    pos = next;
  }
  if (cur_file) free(cur_file);
  return 0;
}
