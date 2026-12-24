/*
 * aqx_sync.c -- SyncTeX forward search (source line to page position).
 */
#include "aqx_sync.h"
#include <mupdf/fitz.h>
#include "synctex.h"
#include <stdlib.h>
#include <string.h>

struct aqx_sync
{
  fz_context *ctx;
  fz_buffer *buf;
  synctex_t *stx;
  float tex_scale;
};

aqx_sync *aqx_sync_new(const unsigned char *data, size_t len, float tex_scale)
{
  aqx_sync *s;
  if (!data || len == 0)
    return NULL;
  s = (aqx_sync *)calloc(1, sizeof(*s));
  if (!s)
    return NULL;
  s->tex_scale = tex_scale > 0.0f ? tex_scale : 1.0f;
  s->ctx = fz_new_context();
  if (!s->ctx)
  {
    free(s);
    return NULL;
  }
  s->buf = fz_new_buffer_from_copied_data(s->ctx, data, len);
  s->stx = synctex_new(s->ctx);
  if (!s->buf || !s->stx)
  {
    aqx_sync_free(s);
    return NULL;
  }
  synctex_update(s->ctx, s->stx, s->buf);
  return s;
}

void aqx_sync_free(aqx_sync *s)
{
  if (!s)
    return;
  if (s->stx && s->ctx)
    synctex_free(s->ctx, s->stx);
  if (s->buf && s->ctx)
    fz_drop_buffer(s->ctx, s->buf);
  if (s->ctx)
    fz_drop_context(s->ctx);
  free(s);
}

int aqx_sync_forward(aqx_sync *s, const char *path, int line,
                     int current_page, int *page, float *x, float *y)
{
  int p = -1, px = 0, py = 0;
  if (!s || !path || !path[0])
    return 0;
  /* If the requested source line is also rendered on the page currently
     shown, keep the preview on that page (continuation across a page
     break) instead of jumping back to an earlier occurrence. */
  if (current_page >= 0) {
    int col = 0;
    if (synctex_page_line_position(s->ctx, s->stx, s->buf,
                                   (unsigned)current_page, path, line,
                                   &px, &py, &col)) {
      if (page) *page = current_page;
      if (x) *x = (float)px * s->tex_scale;
      if (y) *y = (float)py * s->tex_scale;
      return 1;
    }
  }
  synctex_set_target(s->stx, current_page, path, line);
  if (!synctex_find_target(s->ctx, s->stx, s->buf, &p, &px, &py))
    return 0;
  if (p < 0)
    return 0;
  if (page) *page = p;
  if (x) *x = (float)px * s->tex_scale;
  if (y) *y = (float)py * s->tex_scale;
  return 1;
}

static int aqx_is_display_math_env(const char *name, size_t n)
{
  static const char *const envs[] = {
    "align", "align*", "alignat", "alignat*", "flalign", "flalign*",
    "gather", "gather*", "multline", "multline*", "equation", "equation*",
    "displaymath", "eqnarray", "eqnarray*", "math"
  };
  size_t i;
  for (i = 0; i < sizeof(envs) / sizeof(envs[0]); i++)
  {
    size_t m = strlen(envs[i]);
    if (m == n && memcmp(envs[i], name, n) == 0) return 1;
  }
  return 0;
}

static size_t aqx_line_start_offset(const char *src, size_t len, int line)
{
  size_t i = 0;
  int cur = 1;
  if (line <= 1) return 0;
  while (i < len && cur < line)
  {
    if (src[i] == '\n') cur++;
    i++;
  }
  return i;
}

static int aqx_line_number_at(const char *src, size_t offset)
{
  size_t i;
  int line = 1;
  for (i = 0; i < offset; i++)
    if (src[i] == '\n') line++;
  return line;
}

/* Blank and comment-only source lines produce no glyph records of their own.
   The second blank line before \end{document} previously fell through the
   next-record heuristic to the \end{document} shipout record at the bottom
   of the page. */
static int aqx_source_line_is_blank(const char *src, size_t len, int line)
{
  size_t i, end;
  if (!src || line <= 0) return 0;
  i = aqx_line_start_offset(src, len, line);
  end = i;
  while (end < len && src[end] != '\n') end++;
  while (i < end && (src[i] == ' ' || src[i] == '\t' || src[i] == '\r'))
    i++;
  if (i >= end) return 1;
  return src[i] == '%';
}

static int aqx_source_prev_nonblank_line(const char *src, size_t len,
                                         int line)
{
  int l;
  for (l = line - 1; l >= 1; l--)
    if (!aqx_source_line_is_blank(src, len, l)) return l;
  return 0;
}

/* Locate a \[ ... \] display-math block containing target_line (including
   its opening and closing lines).  XeTeX/LaTeX often attributes the display
   equation to the closing \] line, so mapping the whole block to that line's
   position keeps forward search on the equation instead of the paragraph
   baseline above it.  Comments and \\[..] line-break options are ignored. */
static int aqx_source_bracket_math_end(const char *src, size_t len,
                                       int target_line, int *out_end_line)
{
  size_t i = 0;
  while (i < len)
  {
    unsigned char c = (unsigned char)src[i];
    if (c == '%')
    {
      while (i < len && src[i] != '\n') i++;
      continue;
    }
    if (c == '\\')
    {
      if (i + 1 < len && src[i + 1] == '\\')
      {
        i += 2;
        continue;
      }
      if (i + 1 < len && src[i + 1] == '[')
      {
        int begin_line = aqx_line_number_at(src, i);
        int end_line = -1;
        size_t k = i + 2;
        while (k < len)
        {
          unsigned char e = (unsigned char)src[k];
          if (e == '%')
          {
            while (k < len && src[k] != '\n') k++;
            continue;
          }
          if (e == '\\' && k + 1 < len && src[k + 1] == ']')
          {
            end_line = aqx_line_number_at(src, k);
            k += 2;
            break;
          }
          if (e == '\\' && k + 1 < len && src[k + 1] == '\\')
          {
            k += 2;
            continue;
          }
          k++;
        }
        if (end_line >= begin_line && target_line >= begin_line &&
            target_line <= end_line)
        {
          *out_end_line = end_line;
          return 1;
        }
        if (end_line >= 0)
        {
          i = k;
          continue;
        }
        i += 2;
        continue;
      }
      i += (i + 1 < len) ? 2 : 1;
      continue;
    }
    i++;
  }
  return 0;
}

/* Locate the display math environment containing target_line, if any, and
   compute its 0-based row index from top-level `\\` row separators. */
static int aqx_source_env_row(const char *src, size_t len, int target_line,
                              int *out_end_line, int *out_row)
{
  size_t i = 0;
  while (i < len)
  {
    unsigned char c = (unsigned char)src[i];
    if (c == '%')
    {
      while (i < len && src[i] != '\n') i++;
      continue;
    }
    if (c == '\\')
    {
      if (i + 1 < len && src[i + 1] == '%')
      {
        i += 2;
        continue;
      }
      if (i + 7 <= len && memcmp(src + i, "\\begin{", 7) == 0)
      {
        size_t name_start = i + 7, name_end = name_start;
        size_t env_len, k;
        int begin_line, end_line = -1;
        size_t end_pos = 0;
        while (name_end < len && src[name_end] != '}' &&
               src[name_end] != '\n' && src[name_end] != '\r')
          name_end++;
        env_len = name_end - name_start;
        if (name_end < len && src[name_end] == '}' &&
            aqx_is_display_math_env(src + name_start, env_len))
        {
          begin_line = aqx_line_number_at(src, i);
          k = name_end + 1;
          while (k < len)
          {
            unsigned char e = (unsigned char)src[k];
            if (e == '%')
            {
              while (k < len && src[k] != '\n') k++;
              continue;
            }
            if (e == '\\' && k + 1 < len && src[k + 1] == '%')
            {
              k += 2;
              continue;
            }
            if (e == '\\' && k + 6 + env_len + 1 <= len &&
                memcmp(src + k, "\\end{", 5) == 0 &&
                memcmp(src + k + 5, src + name_start, env_len) == 0 &&
                src[k + 5 + env_len] == '}')
            {
              end_pos = k;
              end_line = aqx_line_number_at(src, k);
              break;
            }
            k++;
          }
          if (end_line > begin_line &&
              target_line > begin_line && target_line < end_line)
          {
            size_t stop = aqx_line_start_offset(src, len, target_line);
            size_t p = name_end + 1;
            int depth = 0, rows = 0;
            if (stop > len) stop = len;
            while (p < stop)
            {
              unsigned char q = (unsigned char)src[p];
              if (q == '%')
              {
                while (p < stop && src[p] != '\n') p++;
                continue;
              }
              if (q == '\\')
              {
                if (p + 1 < stop && src[p + 1] == '%')
                {
                  p += 2;
                  continue;
                }
                if (p + 1 < stop && src[p + 1] == '\\')
                {
                  if (depth == 0) rows++;
                  p += 2;
                  continue;
                }
                p += 2;
                continue;
              }
              if (q == '{') depth++;
              else if (q == '}' && depth > 0) depth--;
              p++;
            }
            *out_end_line = end_line;
            *out_row = rows;
            return 1;
          }
          if (end_line > 0)
          {
            i = end_pos + 1;
            continue;
          }
        }
        i = name_end;
        continue;
      }
      if (i + 1 < len && src[i + 1] == '\\')
      {
        i += 2;
        continue;
      }
      i += (i + 1 < len) ? 2 : 1;
      continue;
    }
    i++;
  }
  return 0;
}

/* Locate a recorded SyncTeX line on the current page (continuation) or on
   any page via an exact link-line match.  This never uses the next-line
   attribution fallback. */
static int aqx_sync_locate_line_exact(aqx_sync *s, const char *path, int line,
                                      int current_page, int *out_page,
                                      int *out_x, int *out_y, int *out_col)
{
  int pages, i;
  int px = 0, py = 0, col = 0;
  if (!s || !s->stx || !s->buf || !path || !path[0] || line <= 0)
    return 0;
  pages = synctex_page_count(s->stx);
  if (pages <= 0) return 0;
  if (current_page >= 0 && current_page < pages &&
      synctex_page_line_position(s->ctx, s->stx, s->buf,
                                 (unsigned)current_page, path, line,
                                 &px, &py, &col))
  {
    if (out_page) *out_page = current_page;
    if (out_x) *out_x = px;
    if (out_y) *out_y = py;
    if (out_col) *out_col = col;
    return 1;
  }
  for (i = 0; i < pages; i++)
  {
    if (i == current_page) continue;
    if (synctex_page_line_position(s->ctx, s->stx, s->buf, (unsigned)i,
                                   path, line, &px, &py, &col))
    {
      if (out_page) *out_page = i;
      if (out_x) *out_x = px;
      if (out_y) *out_y = py;
      if (out_col) *out_col = col;
      return 1;
    }
  }
  return 0;
}

/* Locate a recorded SyncTeX line across the whole document.  Prefer an
   exact record on the current page (continuation across a page break),
   then an exact record on any other page, and only then the closest
   following recorded line (the next-line attribution used around lists
   and display math).  Restricting the next-line fallback to the current
   page made a page-1 source line jump to unrelated page-2 content when
   the preview was already showing page 2. */
static int aqx_sync_locate_line(aqx_sync *s, const char *path, int line,
                                int current_page, int *out_page,
                                int *out_x, int *out_y, int *out_col)
{
  int pages, i;
  int px = 0, py = 0, col = 0;
  int best_page = -1, best_line = 0, best_x = 0, best_y = 0, best_col = 0;
  if (!s || !s->stx || !s->buf || !path || !path[0] || line <= 0)
    return 0;
  if (aqx_sync_locate_line_exact(s, path, line, current_page,
                                 out_page, out_x, out_y, out_col))
    return 1;
  pages = synctex_page_count(s->stx);
  if (pages <= 0) return 0;
  for (i = 0; i < pages; i++)
  {
    int matched = 0;
    if (!synctex_page_line_next(s->ctx, s->stx, s->buf, (unsigned)i,
                                path, line, &matched, &px, &py, &col))
      continue;
    if (best_page < 0 || matched < best_line ||
        (matched == best_line && i == current_page))
    {
      best_page = i;
      best_line = matched;
      best_x = px;
      best_y = py;
      best_col = col;
    }
  }
  if (best_page < 0) return 0;
  if (out_page) *out_page = best_page;
  if (out_x) *out_x = best_x;
  if (out_y) *out_y = best_y;
  if (out_col) *out_col = best_col;
  return 1;
}

/* Pick the page containing the row positions of an align/gather end line,
   again preferring the visible page only when it really has those rows. */
static int aqx_sync_locate_env_row(aqx_sync *s, const char *path,
                                   int env_end_line, int row,
                                   int current_page, int *out_page,
                                   int *out_x, int *out_y)
{
  int pages, i, n;
  int xs[64], ys[64];
  if (!s || !s->stx || !s->buf || !path || !path[0] || env_end_line <= 0)
    return 0;
  pages = synctex_page_count(s->stx);
  if (pages <= 0) return 0;
  if (current_page >= 0 && current_page < pages)
  {
    n = synctex_page_line_row_positions(s->ctx, s->stx, s->buf,
                                        (unsigned)current_page, path,
                                        env_end_line, xs, ys, 64);
    if (n > 0)
    {
      if (row < 0) row = 0;
      if (row >= n) row = n - 1;
      if (out_page) *out_page = current_page;
      if (out_x) *out_x = xs[row];
      if (out_y) *out_y = ys[row];
      return 1;
    }
  }
  for (i = 0; i < pages; i++)
  {
    if (i == current_page) continue;
    n = synctex_page_line_row_positions(s->ctx, s->stx, s->buf, (unsigned)i,
                                        path, env_end_line, xs, ys, 64);
    if (n > 0)
    {
      if (row < 0) row = 0;
      if (row >= n) row = n - 1;
      if (out_page) *out_page = i;
      if (out_x) *out_x = xs[row];
      if (out_y) *out_y = ys[row];
      return 1;
    }
  }
  return 0;
}

int aqx_sync_forward_source(aqx_sync *s, const char *path,
                            const char *source, size_t source_len,
                            int line, int current_page,
                            int *page, float *x, float *y)
{
  int px = 0, py = 0, col = 0;
  if (!s || !path || !path[0])
    return 0;
  if (source && source_len > 0 && current_page >= 0)
  {
    int env_end_line = 0, row = 0;
    int bracket_end_line = 0;
    int found_page = -1;
    if (aqx_source_bracket_math_end(source, source_len, line,
                                    &bracket_end_line))
    {
      if (aqx_sync_locate_line(s, path, bracket_end_line, current_page,
                               &found_page, &px, &py, &col))
      {
        if (page) *page = found_page;
        if (x) *x = (float)px * s->tex_scale;
        if (y) *y = (float)py * s->tex_scale;
        return 1;
      }
    }
    if (aqx_source_env_row(source, source_len, line,
                           &env_end_line, &row))
    {
      if (aqx_sync_locate_env_row(s, path, env_end_line, row,
                                  current_page, &found_page, &px, &py))
      {
        if (page) *page = found_page;
        if (x) *x = (float)px * s->tex_scale;
        if (y) *y = (float)py * s->tex_scale;
        return 1;
      }
    }
    if (aqx_source_line_is_blank(source, source_len, line))
    {
      int l;
      if (aqx_sync_locate_line_exact(s, path, line, current_page,
                                     &found_page, &px, &py, &col))
      {
        if (page) *page = found_page;
        if (x) *x = (float)px * s->tex_scale;
        if (y) *y = (float)py * s->tex_scale;
        return 1;
      }
      l = aqx_source_prev_nonblank_line(source, source_len, line);
      while (l > 0)
      {
        if (aqx_sync_locate_line_exact(s, path, l, current_page,
                                       &found_page, &px, &py, &col))
        {
          if (page) *page = found_page;
          if (x) *x = (float)px * s->tex_scale;
          if (y) *y = (float)py * s->tex_scale;
          return 1;
        }
        l = aqx_source_prev_nonblank_line(source, source_len, l);
      }
      /* No previous recorded line: fall through to the normal lookup. */
    }
    if (aqx_sync_locate_line(s, path, line, current_page,
                             &found_page, &px, &py, &col))
    {
      if (page) *page = found_page;
      if (x) *x = (float)px * s->tex_scale;
      if (y) *y = (float)py * s->tex_scale;
      return 1;
    }
  }
  return aqx_sync_forward(s, path, line, current_page, page, x, y);
}

int aqx_sync_inverse(aqx_sync *s, int page, float px, float py,
                     char *out_path, size_t out_cap,
                     int *out_line, int *out_column)
{
  const char *fname = NULL;
  int flen = 0, line = 0, col = 0;
  int x, y;
  if (!s || !s->stx || !s->buf || s->tex_scale <= 0.0f) return 0;
  x = (int)(px / s->tex_scale + 0.5f);
  y = (int)(py / s->tex_scale + 0.5f);
  if (!synctex_inverse_search(s->ctx, s->stx, s->buf, (unsigned)page,
                              x, y, &fname, &flen, &line, &col))
    return 0;
  if (out_line) *out_line = line;
  if (out_column) *out_column = col;
  if (out_path && out_cap > 0) {
    size_t n = (flen > 0) ? (size_t)flen : 0;
    if (n >= out_cap) n = out_cap - 1;
    memcpy(out_path, fname, n);
    out_path[n] = 0;
  }
  return 1;
}

int aqx_sync_page_first_line(aqx_sync *s, int page, const char *doc_name,
                             int *out_line, int *out_column)
{
  if (!s || !s->stx || !s->buf || !doc_name) return 0;
  return synctex_page_first_line(s->ctx, s->stx, s->buf, (unsigned)page,
                                 doc_name, out_line, out_column);
}
