/*
 * MIT License
 *
 * Copyright (c) 2023 Frédéric Bour <frederic.bour@lakaban.net>
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to
 * deal in the Software without restriction, including without limitation the
 * rights to use, copy, modify, merge, publish, distribute, sublicense, and/or
 * sell copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
 * FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
 * IN THE SOFTWARE.
 */

#include <math.h>
#include <string.h>
#include "synctex.h"
#include "editor.h"
#include "myabort.h"

struct int_buffer
{
  int *ptr, len, cap;
};

enum kind {
  STEX_ENTER_V,
  STEX_ENTER_H,
  STEX_LEAVE_V,
  STEX_LEAVE_H,
  STEX_CURRENT,
  STEX_KERN,
  STEX_GLUE,
  STEX_MATH,
  STEX_OTHER,
};

struct link
{
  int tag, line, column;
};

struct point
{
  int x, y;
};

struct size
{
  int width, height, depth;
};

struct record
{
  enum kind kind;
  struct link link;
  struct point point;
  struct size size;
};

static bool synctex_input_closed(fz_context *ctx, synctex_t *stx, unsigned index);

static void ib_init(struct int_buffer *ob)
{
  *ob = (struct int_buffer){.ptr = NULL, .len = 0, .cap = 0};
}

static void ib_free(fz_context *ctx, struct int_buffer *ib)
{
  if (ib->ptr)
    fz_free(ctx, ib->ptr);
  ib_init(ib);
}

static int int_abs(int i)
{
  return (i < 0) ? -i : i;
}

static void ib_rollback(fz_context *ctx, struct int_buffer *ib, int offset)
{
  while (ib->len > 0 && int_abs(ib->ptr[ib->len - 1]) >= offset)
    ib->len -= 1;
}

static void ib_append(fz_context *ctx, struct int_buffer *ib, int offset)
{
  if (ib->len >= ib->cap)
  {
    if (ib->len != 0)
    {
      int cap = ib->cap * 2;
      int *ptr = fz_malloc_array(ctx, cap, int);
      memcpy(ptr, ib->ptr, sizeof(int) * ib->cap);
      fz_free(ctx, ib->ptr);
      ib->ptr = ptr;
      ib->cap = cap;
    }
    else
    {
      ib->ptr = fz_malloc_array(ctx, 32, int);
      ib->cap = 32;
    }
  }
  ib->ptr[ib->len] = offset;
  ib->len += 1;
}

struct synctex_s
{
  struct int_buffer input_off, page_off, close_off, close_inp;
  int bol, cur;

  /* Backward search state */

  /* Step 0. Initiating search. */

  /* The file:line being searched for, or target_path[0] == 0 if there is no
     search going on. */
  char target_path[1024];
  int target_line;

  /* The page that was being displayed when the search started.
     The heuristics uses it to pick the match closest to the current page when
     there are multiple matches. */
  int target_current_page;

  /* Step 1. Finding input file. */

  /* Find the SyncTeX input tag corresponding to target_path (if there is a search going on).

     If input_found, then the input tag is in input_tag.
     If !input_found, then input_tag is the number of inputs that have already been checked.
     Search should resume from inputs.ptr[input_tag].
   */
  int input_tag, input_found;

  /* Step 2. Scanning pages. */

  /* The number of pages that have been scanned so far.
     Search should resume from pages.ptr[scanned_pages * 2]. */
  int scanned_pages;

  /* Best candidate so far (or candidate_page == -1 if there has been no match). */
  int candidate_page, candidate_line, candidate_x, candidate_y;
};

synctex_t *synctex_new(fz_context *ctx)
{
  synctex_t *stx = fz_malloc_struct(ctx, synctex_t);
  ib_init(&stx->input_off);
  ib_init(&stx->page_off);
  ib_init(&stx->close_off);
  ib_init(&stx->close_inp);
  stx->cur = 0;
  stx->target_path[0] = 0;
  return stx;
}

void synctex_free(fz_context *ctx, synctex_t *stx)
{
  ib_free(ctx, &stx->input_off);
  ib_free(ctx, &stx->page_off);
  ib_free(ctx, &stx->close_off);
  ib_free(ctx, &stx->close_inp);
  fz_free(ctx, stx);
}

int synctex_has_target(synctex_t *stx)
{
  return stx && (stx->target_path[0] != 0);
}

void synctex_rollback(fz_context *ctx, synctex_t *stx, size_t offset)
{
  ib_rollback(ctx, &stx->page_off, offset);
  ib_rollback(ctx, &stx->input_off, offset);
  ib_rollback(ctx, &stx->close_off, offset);

  while (stx->close_inp.len > stx->close_off.len)
  {
    stx->close_inp.len -= 1;
    int index = stx->close_inp.ptr[stx->close_inp.len];
    if (index < stx->input_off.len)
    {
      if (!synctex_input_closed(ctx, stx, index))
        myabort();
      stx->input_off.ptr[index] = -stx->input_off.ptr[index];
    }
  }

  if (stx->cur > offset)
    stx->cur = offset;

  if (synctex_has_target(stx))
  {
    if (stx->input_tag >= stx->input_off.len)
    {
      stx->input_tag = stx->input_off.len;
      stx->input_found = 0;
    }
    else
    {
      int pages = stx->page_off.len / 2;
      if (stx->scanned_pages > pages)
        stx->scanned_pages = pages;
      if (stx->candidate_page > pages)
        stx->candidate_page = -1;
    }
  }
}

static const uint8_t *string_parse_int(const uint8_t *string, int *i)
{
  *i = 0;
  int neg = 0;
  if (*string == '-')
  {
    neg = 1;
    string += 1;
  }
  while (*string >= '0' && *string <= '9')
  {
    *i = *i * 10 + (*string - '0');
    string += 1;
  }
  if (neg)
    *i = - *i;
  return string;
}

static const uint8_t *string_skip_prefix(const uint8_t *string, const char *prefix)
{
  const uint8_t *ptr = (void *)prefix;
  while (*ptr)
  {
    if (*ptr == *string)
    {
      ptr += 1;
      string += 1;
    }
    else
      return NULL;
  }
  return string;
}

static void synctex_process_line(fz_context *ctx, synctex_t *stx, int offset, const uint8_t *bol, uint8_t *eol)
{
  int index = 0;
  uint8_t c = *bol;
  bol += 1;

  switch (c)
  {
    case '{': case '}':
    {
      int is_closing = (c == '}');
      if (!(bol = string_parse_int(bol, &index))) break;
      if (index != stx->page_off.len / 2 + 1 || is_closing != (stx->page_off.len & 1))
      {
        fprintf(stderr, "[synctex] Invalid page index: index=%d/is_closing=%d expected=%d/%d\n",
                index, is_closing, stx->page_off.len / 2 + 1, stx->page_off.len & 1);
        myabort();
      }
      ib_append(ctx, &stx->page_off, offset);
      break;
    }

    case 'I':
    {
      if (!(bol = string_skip_prefix(bol, "nput:"))) break;
      if (!(bol = string_parse_int(bol, &index))) break;
      if (!(bol = string_skip_prefix(bol, ":"))) break;
      if (index != stx->input_off.len + 1)
      {
        fprintf(stderr, "[synctex] Invalid input index: index=%d expected=%d\n",
                index, stx->input_off.len + 1);
        myabort();
      }
      ib_append(ctx, &stx->input_off, offset);
      editor_notify_file_opened(index, (const char *)bol, eol - bol);
      break;
    }

    case '/':
    {
      if (!(bol = string_parse_int(bol, &index))) break;
      if (getenv("AQX_SYNCTEX_DEBUG"))
        fprintf(stderr, "[synctex] Closed input: %d\n", index);
      index -= 1;
      if (index < 0 || index >= stx->input_off.len) myabort();
      if (synctex_input_closed(ctx, stx, index))
        myabort();
      stx->input_off.ptr[index] = -stx->input_off.ptr[index];
      if (stx->close_off.len != stx->close_inp.len) myabort();
      ib_append(ctx, &stx->close_off, offset);
      ib_append(ctx, &stx->close_inp, index);
      break;
    }

    default:
      break;
  }
}

void synctex_update(fz_context *ctx, synctex_t *stx, fz_buffer *buf)
{
  int cur = stx->cur, len = buf->len;

  if (len <= cur)
  {
    if (len < cur)
      synctex_rollback(ctx, stx, len);
    return;
  }

  uint8_t *ptr = buf->data;
  int bol = stx->bol;

  if (bol > cur)
  {
    bol = cur;
    while (bol > 0 && ptr[bol - 1] != '\n')
      bol -= 1;
  }

  while (cur < len)
  {
    if (ptr[cur] == '\n')
    {
      if (cur > bol)
        synctex_process_line(ctx, stx, bol, ptr + bol, ptr + cur);
      cur += 1;
      // fprintf(stderr, "synctex: %.*s\n", (int)(cur - bol - 1), &ptr[bol]);
      bol = cur;
    }
    else
      cur += 1;
  }

  stx->bol = bol;
  stx->cur = cur;
}

int synctex_page_count(synctex_t *stx)
{
  return stx ? stx->page_off.len / 2 : 0;
}

int synctex_input_count(synctex_t *stx)
{
  return stx ? stx->input_off.len : 0;
}

void synctex_page_offset(fz_context *ctx, synctex_t *stx, unsigned index, int *bop, int *eop)
{
  if (index * 2 + 1 >= stx->page_off.len)
    myabort();

  *bop = stx->page_off.ptr[2 * index + 0];
  *eop = stx->page_off.ptr[2 * index + 1];
}

int synctex_input_offset(fz_context *ctx, synctex_t *stx, unsigned index)
{
  if (index >= stx->input_off.len)
    myabort();

  return int_abs(stx->input_off.ptr[index]);
}

static bool synctex_input_closed(fz_context *ctx, synctex_t *stx, unsigned index)
{
  if (index >= stx->input_off.len)
    myabort();

  return stx->input_off.ptr[index] < 0;
}

static const uint8_t *nextline(const uint8_t *ptr)
{
  while (*ptr != '\n')
    ptr++;
  return ptr + 1;
}

static const uint8_t *
skip_tree(const uint8_t *ptr, uint8_t open, uint8_t close)
{
  int nest = 1;
  while (nest > 0)
  {
    if (*ptr == open)
      nest += 1;
    else if (*ptr == close)
      nest -= 1;
    else if (*ptr == '}')
      break;
    ptr = nextline(ptr);
  }
  return ptr;
}

static const uint8_t *
skip_record(const uint8_t *ptr, struct record *r)
{
  switch (r->kind)
  {
    case STEX_ENTER_H:
      return skip_tree(ptr, '(', ')');
    case STEX_ENTER_V:
      return skip_tree(ptr, '[', ']');
    default:
      return ptr;
  }
}

static _Bool
parse_link(const uint8_t **ptr, struct link *link)
{
  *ptr = string_parse_int(*ptr, &link->tag);
  if (**ptr != ',')
    return 0;
  *ptr = string_parse_int(*ptr + 1, &link->line);
  if (**ptr == ',')
    *ptr = string_parse_int(*ptr + 1, &link->column);
  else
    link->column = -1;
  return 1;
}

static _Bool
parse_point(const uint8_t **ptr, struct point *point)
{
  *ptr = string_parse_int(*ptr, &point->x);
  if (**ptr != ',')
    return 0;
  if (**ptr == '=')
    *ptr += 1;
  else
    *ptr = string_parse_int(*ptr + 1, &point->y);
  return 1;
}

static _Bool
parse_size(const uint8_t **ptr, struct size *size)
{
  *ptr = string_parse_int(*ptr, &size->width);
  if (**ptr != ',')
    return 0;
  *ptr = string_parse_int(*ptr + 1, &size->height);
  if (**ptr != ',')
    return 0;
  *ptr = string_parse_int(*ptr + 1, &size->depth);
  return 1;
}

static const uint8_t *
parse_line(const uint8_t *ptr, struct record *r)
{
  if (!ptr) return NULL;
  if (ptr[-1] != '\n') myabort();

  int has_link = 0, has_point = 0, has_size = 0, has_width = 0;

  *r = (struct record){0, };

  switch (*ptr)
  {
    case 'x':
      r->kind = STEX_CURRENT;
      has_link = has_point = 1;
      break;

    case 'k':
      r->kind = STEX_KERN;
      has_link = has_point = has_width = 1;
      break;

    case 'g':
      r->kind = STEX_GLUE;
      has_link = has_point = 1;
      break;

    case '$':
      r->kind = STEX_MATH;
      has_link = has_point = 1;
      break;

    case '(':
      r->kind = STEX_ENTER_H;
      has_link = has_point = has_size = 1;
      break;

    case ')':
      r->kind = STEX_LEAVE_H;
      break;

    case '[':
      r->kind = STEX_ENTER_V;
      has_link = has_point = has_size = 1;
      break;

    case ']':
      r->kind = STEX_LEAVE_V;
      break;

    case '}':
      return NULL;

    default:
      r->kind = STEX_OTHER;
      break;
  }

  ptr += 1;

  if (has_link && !parse_link(&ptr, &r->link))
    myabort();

  if (has_point && ((*ptr++ != ':') || !parse_point(&ptr, &r->point)))
    myabort();

  if (has_size && ((*ptr++ != ':') || !parse_size(&ptr, &r->size)))
    myabort();

  if (has_width)
  {
    if (*ptr++ != ':')
      myabort();
    ptr = string_parse_int(ptr, &r->size.width);
  }

  return nextline(ptr);
}

struct candidate {
  float area;
  fz_irect rect;
  struct link link;
  int len;
  const char *filename;
};

static float rect_area(fz_irect r)
{
  return (float)(r.y1 - r.y0) * (float)(r.x1 - r.x0);
}

static int get_filename(synctex_t *stx, fz_buffer *buf, struct candidate *c, int tag)
{
  if (tag <= 0)
    return 0;

  const uint8_t *filename = &buf->data[int_abs(stx->input_off.ptr[tag - 1])];
  while (*filename != ':')
    filename++;
  filename++;
  while (*filename != ':')
    filename++;
  filename++;
  const uint8_t *fend = filename;
  while (*fend != '\n')
    fend++;
  int len = (fend - filename);

  if (len)
  {
    c->filename = (const char *)filename;
    c->len = len;
  }

  // fprintf(stderr, "tag:%d, filename:%.*s\n", tag, len, filename);

  return len;
}

static void
parse_tree(synctex_t *stx, fz_buffer *buf, const uint8_t *ptr, int x, int y, struct candidate *c)
{
  int nest = 0;
  struct size saved[256];

  struct record r = {0,};
  while ((ptr = parse_line(ptr, &r)))
  {
    fz_irect rect;
    rect.x0 = r.point.x;
    rect.x1 = r.point.x + r.size.width;
    rect.y0 = r.point.y - r.size.height;
    rect.y1 = r.point.y + r.size.depth;
    switch (r.kind)
    {
      case STEX_CURRENT:
      case STEX_KERN:
      case STEX_GLUE:
      case STEX_MATH:
        if (rect.y0 <= y && y <= rect.y1)
        {
          if (rect.x0 < x)
            rect.x1 = x;
          else
          {
            rect.x1 = rect.x0;
            rect.x0 = x;
          }
          float area = rect_area(rect);
          // fprintf(stderr, "synctex pre-candidate area:%.2f (current:%.2f)\n", area, c->area);
          if (area < c->area && get_filename(stx, buf, c, r.link.tag))
          {
            // fprintf(stderr, "synctex candidate\n");
            c->area = area;
            c->rect = rect;
            c->link = r.link;
          }
        }
        break;
      case STEX_ENTER_H:
      case STEX_ENTER_V:
        if (fz_is_point_inside_irect(x, y, rect))
        {
          // fprintf(stderr, "synctex pre-candidate\n");
          float area = rect_area(rect);
          if (area < c->area && get_filename(stx, buf, c, r.link.tag))
          {
            // fprintf(stderr, "synctex candidate\n");
            c->area = area;
            c->rect = rect;
            c->link = r.link;
          }
          saved[nest] = r.size;
          nest += 1;
        }
        else
          ptr = skip_record(ptr, &r);
        break;
      case STEX_LEAVE_H:
      case STEX_LEAVE_V:
        nest -= 1;
        if (nest < 0)
          return;
        r.size = saved[nest];
      case STEX_OTHER:
        continue;
    }
  }
}

static int get_input(fz_buffer *buf,
                      synctex_t *stx,
                      int index,
                      const char **name)
{
  const char *filename =
    (const char *)&buf->data[int_abs(stx->input_off.ptr[index])];
  while (*filename != ':')
    filename++;
  filename++;
  while (*filename != ':')
    filename++;
  filename++;
  *name = filename;
  const char *fend = filename;
  while (*fend != '\n')
    fend++;
  return (fend - filename);
}

void synctex_scan(fz_context *ctx,
                  synctex_t *stx,
                  fz_buffer *buf,
                  const char *doc_dir,
                  unsigned page,
                  int x,
                  int y)
{
  if (synctex_page_count(stx) <= page)
    return;

  int bop, eop;
  synctex_page_offset(ctx, stx, page, &bop, &eop);

  const uint8_t *ptr = &buf->data[bop];

  struct candidate c = {0,};
  c.area = INFINITY;

  parse_tree(stx, buf, ptr, x, y, &c);
  if (c.link.tag)
  {
    const char *fname;
    int len = get_input(buf, stx, c.link.tag-1, &fname);
    fprintf(stderr,
            "synctex best candidate: (%d,%d)-(%d,%d) "
            "file:%.*s line:%d column:%d\n",
            c.rect.x0, c.rect.y0, c.rect.x1, c.rect.y1,
            len, fname,
            c.link.line, c.link.column);
    editor_synctex(doc_dir, fname, len, c.link.line, c.link.column);
  }
}

int synctex_page_first_line(fz_context *ctx, synctex_t *stx, fz_buffer *buf,
                            unsigned page, const char *doc_name,
                            int *out_line, int *out_column)
{
  int bop, eop;
  const uint8_t *ptr, *end;
  struct record r;
  const char *base = doc_name;
  size_t base_len;
  int found = 0, best_y = 0, best_line = 0, best_col = 0;
  int have_shipout = 0, shipout_tag = 0, shipout_line = 0;
  if (!stx || !buf || !doc_name || synctex_page_count(stx) <= (int)page)
    return 0;
  {
    const char *slash = strrchr(doc_name, '/');
    if (slash) base = slash + 1;
  }
  base_len = strlen(base);
  synctex_page_offset(ctx, stx, page, &bop, &eop);
  if (bop < 0 || eop < bop || (size_t)eop > buf->len)
    return 0;
  ptr = &buf->data[bop];
  end = &buf->data[eop];
  for (;;) {
    const uint8_t *next;
    if (ptr >= end) break;
    next = parse_line(ptr, &r);
    if (!next) break;
    ptr = next;
    /* The first box on a page is the shipout location (the line that
       triggered the page break), not the content at the top of the page.
       Remember it so its records are ignored below. */
    if (!have_shipout && (r.kind == STEX_ENTER_H || r.kind == STEX_ENTER_V)) {
      have_shipout = 1;
      shipout_tag = r.link.tag;
      shipout_line = r.link.line;
    }
    if ((r.kind == STEX_CURRENT || r.kind == STEX_KERN ||
         r.kind == STEX_GLUE || r.kind == STEX_MATH) &&
        r.link.tag > 0 && r.link.line > 0) {
      const char *fname = NULL;
      int flen, y;
      if (have_shipout && r.link.tag == shipout_tag &&
          r.link.line == shipout_line)
        continue;
      flen = get_input(buf, stx, r.link.tag - 1, &fname);
      if (flen >= (int)base_len &&
          memcmp(fname + flen - base_len, base, base_len) == 0 &&
          (flen == (int)base_len ||
           fname[flen - (int)base_len - 1] == '/' ||
           fname[flen - (int)base_len - 1] == '\\')) {
        y = r.point.y;
        if (!found || y < best_y) {
          found = 1;
          best_y = y;
          best_line = r.link.line;
          best_col = r.link.column;
        }
      }
    }
  }
  if (!found) return 0;
  if (out_line) *out_line = best_line;
  if (out_column) *out_column = best_col;
  return 1;
}

int synctex_page_line_position(fz_context *ctx, synctex_t *stx, fz_buffer *buf,
                               unsigned page, const char *doc_name, int line,
                               int *out_x, int *out_y, int *out_column)
{
  int bop, eop;
  const uint8_t *ptr, *end;
  struct record r;
  const char *base = doc_name;
  size_t base_len;
  int found = 0, best_y = 0, best_x = 0, best_col = 0;
  int have_shipout = 0, shipout_tag = 0, shipout_line = 0;
  if (!stx || !buf || !doc_name || line <= 0 ||
      page >= (unsigned)synctex_page_count(stx))
    return 0;
  {
    const char *slash = strrchr(doc_name, '/');
    if (slash) base = slash + 1;
  }
  base_len = strlen(base);
  synctex_page_offset(ctx, stx, page, &bop, &eop);
  if (bop < 0 || eop < bop || (size_t)eop > buf->len)
    return 0;
  ptr = &buf->data[bop];
  end = &buf->data[eop];
  for (;;) {
    const uint8_t *next;
    if (ptr >= end) break;
    next = parse_line(ptr, &r);
    if (!next) break;
    ptr = next;
    if (!have_shipout && (r.kind == STEX_ENTER_H || r.kind == STEX_ENTER_V)) {
      have_shipout = 1;
      shipout_tag = r.link.tag;
      shipout_line = r.link.line;
    }
    if ((r.kind == STEX_CURRENT || r.kind == STEX_KERN ||
         r.kind == STEX_GLUE || r.kind == STEX_MATH) &&
        r.link.tag > 0 && r.link.line == line) {
      const char *fname = NULL;
      int flen;
      if (have_shipout && r.link.tag == shipout_tag &&
          r.link.line == shipout_line)
        continue;
      flen = get_input(buf, stx, r.link.tag - 1, &fname);
      if (flen >= (int)base_len &&
          memcmp(fname + flen - base_len, base, base_len) == 0 &&
          (flen == (int)base_len ||
           fname[flen - (int)base_len - 1] == '/' ||
           fname[flen - (int)base_len - 1] == '\\')) {
        if (!found || r.point.x < best_x ||
            (r.point.x == best_x && r.point.y < best_y)) {
          found = 1;
          best_y = r.point.y;
          best_x = r.point.x;
          best_col = r.link.column;
        }
      }
    }
  }
  if (!found) return 0;
  if (out_x) *out_x = best_x;
  if (out_y) *out_y = best_y;
  if (out_column) *out_column = best_col;
  return 1;
}

static int synctex_doc_tag_matches(fz_context *ctx, synctex_t *stx,
                                   fz_buffer *buf, int tag,
                                   const char *base, int base_len)
{
  const char *fname = NULL;
  int flen = get_input(buf, stx, tag - 1, &fname);
  return flen >= base_len &&
         memcmp(fname + flen - base_len, base, base_len) == 0 &&
         (flen == base_len ||
          fname[flen - base_len - 1] == '/' ||
          fname[flen - base_len - 1] == '\\');
}

int synctex_page_line_next(fz_context *ctx, synctex_t *stx, fz_buffer *buf,
                           unsigned page, const char *doc_name, int line,
                           int *out_line, int *out_x, int *out_y, int *out_column)
{
  int bop, eop;
  const uint8_t *ptr, *end;
  struct record r;
  const char *base = doc_name;
  size_t base_len;
  int found_exact = 0, exact_x = 0, exact_y = 0, exact_col = 0, exact_line = 0;
  int found_next = 0, next_x = 0, next_y = 0, next_col = 0, next_line = 0;
  int chosen_line, chosen_x, chosen_y, chosen_col;

  if (!stx || !buf || !doc_name || line <= 0 ||
      page >= (unsigned)synctex_page_count(stx))
    return 0;
  {
    const char *slash = strrchr(doc_name, '/');
    if (slash) base = slash + 1;
  }
  base_len = strlen(base);
  synctex_page_offset(ctx, stx, page, &bop, &eop);
  if (bop < 0 || eop < bop || (size_t)eop > buf->len)
    return 0;
  ptr = &buf->data[bop];
  end = &buf->data[eop];
  for (;;)
  {
    const uint8_t *next;
    if (ptr >= end) break;
    next = parse_line(ptr, &r);
    if (!next) break;
    ptr = next;
    if ((r.kind == STEX_CURRENT || r.kind == STEX_KERN ||
         r.kind == STEX_GLUE || r.kind == STEX_MATH) &&
        r.link.tag > 0 && r.link.line > 0)
    {
      if (!synctex_doc_tag_matches(ctx, stx, buf, r.link.tag, base, base_len))
        continue;
      if (r.link.line == line)
      {
        if (!found_exact || r.point.x < exact_x ||
            (r.point.x == exact_x && r.point.y < exact_y))
        {
          found_exact = 1;
          exact_x = r.point.x;
          exact_y = r.point.y;
          exact_col = r.link.column;
          exact_line = r.link.line;
        }
      }
      else if (r.link.line > line)
      {
        if (!found_next || r.link.line < next_line ||
            (r.link.line == next_line && r.point.y < next_y))
        {
          found_next = 1;
          next_x = r.point.x;
          next_y = r.point.y;
          next_col = r.link.column;
          next_line = r.link.line;
        }
      }
    }
  }
  if (found_exact)
  {
    chosen_line = exact_line;
    chosen_x = exact_x;
    chosen_y = exact_y;
    chosen_col = exact_col;
  }
  else if (found_next)
  {
    chosen_line = next_line;
    chosen_x = next_x;
    chosen_y = next_y;
    chosen_col = next_col;
  }
  else
    return 0;
  if (out_line) *out_line = chosen_line;
  if (out_x) *out_x = chosen_x;
  if (out_y) *out_y = chosen_y;
  if (out_column) *out_column = chosen_col;
  return 1;
}

int synctex_page_line_row_positions(fz_context *ctx, synctex_t *stx,
                                    fz_buffer *buf, unsigned page,
                                    const char *doc_name, int line,
                                    int *out_xs, int *out_ys, int max_rows)
{
  int bop, eop, pass, count = 0, min_x = 0, have_min = 0;
  const uint8_t *ptr, *end;
  struct record r;
  const char *base = doc_name;
  size_t base_len;

  if (!stx || !buf || !doc_name || line <= 0 || max_rows <= 0 ||
      page >= (unsigned)synctex_page_count(stx))
    return 0;
  {
    const char *slash = strrchr(doc_name, '/');
    if (slash) base = slash + 1;
  }
  base_len = strlen(base);
  synctex_page_offset(ctx, stx, page, &bop, &eop);
  if (bop < 0 || eop < bop || (size_t)eop > buf->len)
    return 0;

  for (pass = 0; pass < 2; pass++)
  {
    ptr = &buf->data[bop];
    end = &buf->data[eop];
    for (;;)
    {
      const uint8_t *next;
      if (ptr >= end) break;
      next = parse_line(ptr, &r);
      if (!next) break;
      ptr = next;
      if (!((r.kind == STEX_CURRENT || r.kind == STEX_KERN ||
             r.kind == STEX_GLUE || r.kind == STEX_MATH) &&
            r.link.tag > 0 && r.link.line == line))
        continue;
      if (!synctex_doc_tag_matches(ctx, stx, buf, r.link.tag, base, base_len))
        continue;
      if (pass == 0)
      {
        if (!have_min || r.point.x < min_x)
        {
          have_min = 1;
          min_x = r.point.x;
        }
      }
      else if (r.point.x <= min_x + 1024)
      {
        int i, y = r.point.y;
        for (i = 0; i < count; i++)
          if (out_ys[i] == y) break;
        if (i < count) continue;
        if (count >= max_rows) continue;
        i = count;
        while (i > 0 && out_ys[i - 1] > y)
        {
          out_ys[i] = out_ys[i - 1];
          if (out_xs) out_xs[i] = out_xs[i - 1];
          i--;
        }
        out_ys[i] = y;
        if (out_xs) out_xs[i] = r.point.x;
        count++;
      }
    }
  }
  return count;
}

int synctex_inverse_search(fz_context *ctx, synctex_t *stx, fz_buffer *buf,
                           unsigned page, int x, int y,
                           const char **path, int *path_len,
                           int *line, int *column)
{
  int bop, eop;
  struct candidate c;
  if (!stx || !buf || synctex_page_count(stx) <= (int)page)
    return 0;
  synctex_page_offset(ctx, stx, page, &bop, &eop);
  memset(&c, 0, sizeof(c));
  c.area = INFINITY;
  parse_tree(stx, buf, &buf->data[bop], x, y, &c);
  if (!c.link.tag)
    return 0;
  {
    const char *fname;
    int len = get_input(buf, stx, c.link.tag - 1, &fname);
    if (line) *line = c.link.line;
    if (column) *column = c.link.column;
    if (path) *path = fname;
    if (path_len) *path_len = len;
  }
  return 1;
}

void synctex_set_target(synctex_t *stx, int current_page, const char *path, int line)
{
  if (!stx)
    return;

  if (!path)
  {
    stx->target_path[0] = 0;
    return;
  }

  int length = strlen(path);
  if (length >= sizeof(stx->target_path))
  {
    // FIXME: Warn about path too long?!
    abort();
  }

  memcpy(stx->target_path, path, length);
  stx->target_path[length] = 0;
  stx->target_line = line;
  stx->target_current_page = current_page;

  stx->input_tag = 0;
  stx->input_found = 0;
}

static bool is_oneliner(enum kind k)
{
  return (k >= STEX_CURRENT && k <= STEX_MATH);
}

static bool synctex_find_input(fz_context *ctx, synctex_t *stx, fz_buffer *buf)
{
  if (stx->input_found)
    return 1;

  if (stx->input_tag == stx->input_off.len)
    return 0;

  int plen = strlen(stx->target_path);
  while (stx->input_tag < stx->input_off.len)
  {
    const char *fname;
    if ((plen != get_input(buf, stx, stx->input_tag, &fname)) ||
        strncmp(stx->target_path, fname, plen) != 0)
    {
      stx->input_tag += 1;
      continue;
    }

    int page = 0, 
      pages = synctex_page_count(stx), 
      offset = int_abs(stx->input_off.ptr[stx->input_tag]);
    while (page < pages && stx->page_off.ptr[page * 2 + 1] < offset)
      page += 1;
    stx->scanned_pages = page;
    stx->input_found = 1;
    stx->candidate_page = -1;
    return 1;
  }

  return 0;
}

static const uint8_t *synctex_page_pointer(fz_context *ctx, synctex_t *stx, fz_buffer *buf, int page)
{
  int bop, eop;
  synctex_page_offset(ctx, stx, page, &bop, &eop);
  return &buf->data[bop];
}

static void synctex_clear_search(synctex_t *stx)
{
  stx->target_path[0] = 0;
}

static void
synctex_backscan_page(fz_context *ctx, synctex_t *stx, fz_buffer *buf, int page, int *updated_candidate)
{
  int tag = stx->input_tag + 1;
  int line = stx->target_line;
  const uint8_t *ptr = synctex_page_pointer(ctx, stx, buf, page);

  struct record r = {0,}, r0;
  r0.link.tag = -1;

  int had_record = 0;

  while ((ptr = parse_line(ptr, &r)))
  {
    // Remember the first location of the page to skip it:
    // it is the location where the shipout procedure was invoked
    // not the location of actual source contents
    if (r0.link.tag == -1 && (r.kind == STEX_ENTER_H || STEX_ENTER_V))
    {
      r0 = r;

      // Heuristic: if the targetted line is just at the beginning of the next
      // page and before and at the instruction that trigerred the flush, it is
      // useful to use the top of next page as an approximation.
      // (maybe there won't be any other synctex record to attach to).
      if (r0.link.tag == tag && r0.link.line < line)
        return;
      continue;
    }

    if (is_oneliner(r.kind) && r.link.tag == tag)
    {
      if (r.link.tag == r0.link.tag && r.link.line == r0.link.line)
        // Skip other occurrences of the first location of the page: it doesn't
        // belong to it.
        continue;

      // Remember we processed at least one record
      had_record = 1;

      // Remember that we have seen at least one record
      // Check if candidate
      if (r.link.line <= line || (r.link.line > line && stx->candidate_page == -1))
      {
        stx->candidate_page = page;
        stx->candidate_x = r.point.x;
        stx->candidate_y = r.point.y;
        stx->candidate_line = r.link.line;
        *updated_candidate = 1;
      }

      // Check if definitive match
      if (r.link.line >= line)
      {
        if (stx->candidate_page != page)
        {
          // The beginning and ending of the match crosses two (or more?) pages.
          // Use current page to decide which one to keep.
          if (stx->target_current_page == page)
          {
            stx->candidate_page = page;
            stx->candidate_x = r.point.x;
            stx->candidate_y = r.point.y;
            stx->candidate_line = r.link.line;
            *updated_candidate = 1;
          }
        }
        synctex_clear_search(stx);
        return;
      }
    }
  }

  // No record? Could be an empty page or a beamer page.
  if (!had_record)
  {
    // If it is ending after the target, we have a match or at least a candidate.
    if (r0.link.tag == tag && r0.link.line >= line)
    {
      // If we had no candidate, or the current record is not worse, update.
      if (stx->candidate_page == -1 ||
          (page <= stx->target_current_page && stx->candidate_line == r0.link.line))
      {
        stx->candidate_page = page;
        stx->candidate_x = r0.point.x;
        stx->candidate_y = r0.point.y;
        stx->candidate_line = r0.link.line;
        *updated_candidate = 1;
      }
    }
    // We have a candidate and future candidates cannot improve or we are past
    // the current page, consider it a match.
    // if (stx->candidate_page != -1 &&
    //     ((r0.link.tag == tag && r0.link.line > stx->candidate_line) ||
    //      (page >= stx->target_current_page)))
    //   synctex_clear_search(stx);
  }
}

int synctex_find_target(fz_context *ctx, synctex_t *stx, fz_buffer *buf, int *page, int *x, int *y)
{
  if (!stx || !stx->target_path[0])
    return 0;

  int updated_candidate = 0;
  int best_page = -1, best_x = 0, best_y = 0;
  for (;;)
  {
    if (!synctex_find_input(ctx, stx, buf))
      break;

    int pages = synctex_page_count(stx);
    int updated = 0;
    while (stx->target_path[0] && stx->scanned_pages < pages)
    {
      synctex_backscan_page(ctx, stx, buf, stx->scanned_pages, &updated);
      stx->scanned_pages += 1;
    }
    if (updated)
    {
      updated_candidate = 1;
      best_page = stx->candidate_page;
      best_x = stx->candidate_x;
      best_y = stx->candidate_y;
    }

    if (!stx->target_path[0])
      break;

    /* Several SyncTeX input entries can share the same path (the synthetic
       barrier splits the root into a preamble head and a body, both renamed
       back to the root basename).  If this entry produced no definitive
       match, continue with the next matching input entry. */
    stx->input_tag += 1;
    stx->input_found = 0;
    stx->candidate_page = -1;
  }

  if (updated_candidate)
  {
    if (page) *page = best_page;
    if (x) *x = best_x;
    if (y) *y = best_y;
  }

  if (stx->input_tag < stx->input_off.len &&
      synctex_input_closed(ctx, stx, stx->input_tag))
    synctex_clear_search(stx);

  return updated_candidate;
}
