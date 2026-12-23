/*
 * aqx_compile.c -- headless bridge to TeXpresso's incremental engine driver.
 *
 * Replaces the old custom protocol client with the frontend incremental
 * engine (engine_tex.c + state/fs/sprotocol/synctex).  The engine runs in
 * stream mode against an in-memory VFS entry for the root document, so
 * unsaved editor contents can be compiled without touching the file on disk.
 *
 * Each compile transaction diffs the root source into the VFS, lets the
 * engine roll back its fork-snapshot process stack, runs the document to
 * completion, then drives the aux-file convergence reruns synchronously.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <limits.h>
#include <signal.h>
#include <setjmp.h>
#include <sys/time.h>
#include <stdbool.h>
#include <mupdf/fitz.h>

#include "aqx_compile.h"
#include "engine.h"
#include "editor.h"

#define XPATHBUF 4096

/* ------------------- crash/hang containment policy --------------------- */
static jmp_buf aqx_compile_trap;
static volatile int aqx_compile_trap_active = 0;
static int aqx_failure_streak = 0;
static double aqx_last_failure_time = 0.0;
#define AQX_ENGINE_COOLDOWN_SECONDS 8.0

static double aqx_now_seconds_compile(void)
{
  struct timeval tv;
  gettimeofday(&tv, NULL);
  return (double)tv.tv_sec + (double)tv.tv_usec / 1000000.0;
}

/* Called by myabort_() / sprotocol mabort() when the engine protocol fails.
   If a compile is protected by setjmp, unwind to the compile worker instead
   of aborting the whole application. */
int aqx_engine_abort_trap(void)
{
  if (aqx_compile_trap_active)
  {
    aqx_compile_trap_active = 0;
    longjmp(aqx_compile_trap, 1);
  }
  return 0;
}

static void aqx_compile_note_failure(void)
{
  aqx_failure_streak++;
  aqx_last_failure_time = aqx_now_seconds_compile();
}

static void aqx_compile_note_success(void)
{
  aqx_failure_streak = 0;
}

/* ------------------------------ PID tracking ---------------------------- */

#define AQX_MAX_TRACKED_PIDS 512
static volatile pid_t aqx_tracked_pids[AQX_MAX_TRACKED_PIDS];
static volatile pid_t aqx_tracked_groups[AQX_MAX_TRACKED_PIDS];

void aqx_note_engine_group(pid_t pgid)
{
  int i;
  if (pgid <= 0) return;
  for (i = 0; i < AQX_MAX_TRACKED_PIDS; i++)
  {
    if (aqx_tracked_groups[i] == pgid) return;
    if (aqx_tracked_groups[i] == 0)
    {
      aqx_tracked_groups[i] = pgid;
      return;
    }
  }
}

void aqx_note_engine_pid(pid_t pid)
{
  int i, free_slot = -1;
  if (pid <= 0) return;
  for (i = 0; i < AQX_MAX_TRACKED_PIDS; i++)
  {
    pid_t p = aqx_tracked_pids[i];
    if (p == pid) return;
    if (p == 0 && free_slot < 0) free_slot = i;
  }
  if (free_slot >= 0) aqx_tracked_pids[free_slot] = pid;
}

void aqx_forget_engine_pid(pid_t pid)
{
  int i;
  if (pid <= 0) return;
  for (i = 0; i < AQX_MAX_TRACKED_PIDS; i++)
    if (aqx_tracked_pids[i] == pid)
      aqx_tracked_pids[i] = 0;
}

static void kill_tracked_engines(void)
{
  int i;
  for (i = 0; i < AQX_MAX_TRACKED_PIDS; i++)
  {
    pid_t pgid = aqx_tracked_groups[i];
    if (pgid > 0 && pgid != getpgrp())
      kill(-pgid, SIGKILL);
    aqx_tracked_groups[i] = 0;
  }
  for (i = 0; i < AQX_MAX_TRACKED_PIDS; i++)
  {
    pid_t pid = aqx_tracked_pids[i];
    if (pid > 0)
    {
      kill(-pid, SIGKILL);
      kill(pid, SIGKILL);
      aqx_tracked_pids[i] = 0;
    }
  }
}

/* --------------------------- headless editor hooks ---------------------- */

void editor_set_protocol(enum editor_protocol protocol) { (void)protocol; }
void editor_set_line_output(bool line) { (void)line; }

void editor_append(enum EDITOR_INFO_BUFFER name, fz_buffer *buf, int pos)
{
  (void)name; (void)buf; (void)pos;
}

void editor_truncate(enum EDITOR_INFO_BUFFER name, fz_buffer *buf)
{
  (void)name; (void)buf;
}

void editor_flush(void) {}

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

void editor_notify_lookup(const char *path, int len, bool read,
                          enum EDITOR_LOOKUP_STATUS status)
{
  (void)path; (void)len; (void)read; (void)status;
}

/* ------------------------------- helpers -------------------------------- */

static char *xstrdup(const char *s)
{
  size_t n = strlen(s) + 1;
  char *p = (char *)malloc(n);
  if (p) memcpy(p, s, n);
  return p;
}

static void set_error(aqx_compile_result *r, const char *msg)
{
  if (r && !r->error)
    r->error = xstrdup(msg);
}

static void result_clear(aqx_compile_result *r)
{
  memset(r, 0, sizeof(*r));
}

void aqx_compile_result_free(aqx_compile_result *r)
{
  if (!r) return;
  if (r->xdv) free(r->xdv);
  if (r->log) free(r->log);
  if (r->synctex) free(r->synctex);
  if (r->error) free(r->error);
  memset(r, 0, sizeof(*r));
}

static char *absolute_path(const char *path)
{
  char cwd[PATH_MAX];
  size_t n;
  char *out;
  if (!path) return NULL;
  if (path[0] == '/') return xstrdup(path);
  if (!getcwd(cwd, sizeof(cwd))) return NULL;
  n = strlen(cwd) + 1 + strlen(path) + 1;
  out = (char *)malloc(n);
  if (!out) return NULL;
  strcpy(out, cwd);
  strcat(out, "/");
  strcat(out, path);
  return out;
}

static void setup_child_env(const char *texmf_root)
{
  setenv("AQX_ENG_FASTEXIT", "1", 1);
  {
    const char *home = getenv("HOME");
    if (home && *home)
    {
      char usertex[XPATHBUF];
      snprintf(usertex, sizeof(usertex),
               "%s/Library/Application Support/AquaTeX/texmf", home);
      setenv("AQX_USER_TEXMF", usertex, 1);
    }
  }
  if (texmf_root && *texmf_root)
  {
    char kpse[XPATHBUF];
    const char *oldpath = getenv("PATH");
    size_t n;
    char *newpath;

    setenv("AQ_TEXMF", texmf_root, 1);
    n = strlen(texmf_root);
    if (n + 16 < sizeof(kpse))
    {
      strcpy(kpse, texmf_root);
      strcat(kpse, "/bin");
      if (access(kpse, X_OK) == 0 || access(kpse, R_OK) == 0)
      {
        n = strlen(kpse) + 1 + (oldpath ? strlen(oldpath) : 0) + 1;
        newpath = (char *)malloc(n);
        if (newpath)
        {
          strcpy(newpath, kpse);
          if (oldpath && *oldpath)
          {
            strcat(newpath, ":");
            strcat(newpath, oldpath);
          }
          setenv("PATH", newpath, 1);
          free(newpath);
        }
      }
    }
  }
}

static unsigned char *read_disk_file(const char *path, size_t *out_len)
{
  FILE *f;
  long sz;
  unsigned char *buf;
  *out_len = 0;
  f = fopen(path, "rb");
  if (!f) return NULL;
  if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return NULL; }
  sz = ftell(f);
  if (sz < 0) { fclose(f); return NULL; }
  rewind(f);
  buf = (unsigned char *)malloc((size_t)sz + 1);
  if (!buf) { fclose(f); return NULL; }
  if (sz > 0 && fread(buf, 1, (size_t)sz, f) != (size_t)sz)
  {
    free(buf);
    fclose(f);
    return NULL;
  }
  fclose(f);
  buf[sz] = 0;
  *out_len = (size_t)sz;
  return buf;
}

/* ----------------------------- compiler state --------------------------- */

struct aqx_compiler
{
  char *engine_path;
  char *doc_path;
  char *doc_dir;
  char *doc_name;
  char *override_path;
  char *texmf_root;
  char orig_cwd[PATH_MAX];
  int have_cwd;
  int started;
  int broken;
  fz_context *ctx;
  txp_engine *engine;
  int aux_start_state;
  unsigned long aux_start_hash;
  size_t aux_start_len;
  int aux_changed;
};

static unsigned long aqx_hash_bytes(const unsigned char *data, size_t len)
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

static void aqx_aux_signature(txp_engine *engine, int *state,
                              unsigned long *hash, size_t *len)
{
  int st = txp_engine_root_aux_state(engine);
  const unsigned char *data = NULL;
  size_t n = 0;
  *state = st;
  *hash = 0;
  *len = 0;
  if (st == 2)
  {
    data = txp_engine_root_aux_data(engine, &n);
    if (data && n > 0)
    {
      *hash = aqx_hash_bytes(data, n);
      *len = n;
    }
  }
}

static char aqx_last_open_error[512];

/* Provided by src/aqx_xdv.c. */
dvi_reshooks aqx_texmf_hooks(const char *root);

static void run_until_done(aqx_compiler *c)
{
  while (send(get_status, c->engine) == DOC_RUNNING)
  {
    if (!send(step, c->engine, c->ctx, false))
      ; /* step waits up to 10 ms for a query; loop until the run ends */
  }
}

/* ---------------------- after-\\begin{document} barrier --------------- */

/* Snapshot after the preamble: find the active \begin{document} and return
   the offset just past it.  Comments are skipped so a commented-out
   \begin{document} does not become the split point. */
static size_t snapshot_split(const unsigned char *data, size_t len,
                             size_t *out_start)
{
  static const char marker[] = "\\begin{document}";
  size_t mlen = sizeof(marker) - 1;
  size_t i, bs;

  *out_start = 0;
  if (!data || len < mlen) return 0;
  for (i = 0; i < len; i++)
  {
    unsigned char ch = data[i];
    if (ch == '%')
    {
      bs = 0;
      while (i > bs && data[i - bs - 1] == '\\') bs++;
      if ((bs & 1) == 0)
      {
        while (i < len && data[i] != '\n' && data[i] != '\r') i++;
        if (i >= len) break;
      }
      continue;
    }
    if (ch == '\\' && i + mlen <= len &&
        memcmp(data + i, marker, mlen) == 0)
    {
      *out_start = i;
      return i + mlen;
    }
  }
  return 0;
}

static size_t count_source_lines(const unsigned char *data, size_t len)
{
  size_t i, n = 0;
  for (i = 0; i < len; i++)
  {
    if (data[i] == '\n') n++;
    else if (data[i] == '\r')
    {
      n++;
      if (i + 1 < len && data[i + 1] == '\n') i++;
    }
  }
  return n;
}

static const char barrier_prelude[] =
  "\\makeatletter"
  "\\newbox\\aqx@preloadbox"
  "\\def\\aqxPreload{"
    "\\begingroup"
    "\\@ifundefined{bfseries}{\\let\\bfseries\\relax}{}"
    "\\@ifundefined{itshape}{\\let\\itshape\\relax}{}"
    "\\@ifundefined{slshape}{\\let\\slshape\\relax}{}"
    "\\@ifundefined{scshape}{\\let\\scshape\\relax}{}"
    "\\@ifundefined{LARGE}{\\let\\LARGE\\relax}{}"
    "\\@ifundefined{large}{\\let\\large\\relax}{}"
    "\\@ifundefined{Large}{\\let\\Large\\relax}{}"
    "\\@ifundefined{footnotesize}{\\let\\footnotesize\\relax}{}"
    "\\@ifundefined{displaystyle}{\\let\\displaystyle\\relax}{}"
    "\\@ifundefined{textstyle}{\\let\\textstyle\\relax}{}"
    "\\@ifundefined{scriptstyle}{\\let\\scriptstyle\\relax}{}"
    "\\@ifundefined{scriptscriptstyle}{\\let\\scriptscriptstyle\\relax}{}"
    "\\setbox\\aqx@preloadbox=\\hbox{"
      "\\everyhbox{}\\everymath{}\\everydisplay{}"
      "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
      "{\\bfseries abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789}"
      "{\\itshape abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789}"
      "{\\slshape abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789}"
      "{\\scshape abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789}"
      "{\\LARGE abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789}"
      "{\\LARGE\\bfseries abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789}"
      "{\\large\\bfseries abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789}"
      "{\\Large\\bfseries abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789}"
      "{\\footnotesize abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789}"
      "$\\displaystyle a^2+b_3+\\alpha\\beta\\gamma"
        "\\sum_{i=1}^{n}\\int_0^\\infty\\frac{1}{2}\\sqrt{x}$"
      "$\\textstyle a^2+b_3+\\alpha\\beta\\gamma"
        "\\sum_{i=1}^{n}\\int_0^\\infty\\frac{1}{2}\\sqrt{x}$"
      "$\\scriptstyle a^2+b_3+\\alpha\\beta\\gamma$"
      "$\\scriptscriptstyle a^2+b_3+\\alpha\\beta\\gamma$"
    "}"
    "\\endgroup"
  "}"
  "\\def\\aqx@labeldef#1#2#3{\\global\\@namedef{#1@#2}{#3}}"
  "\\def\\aqxRefreshAux{"
    "\\begingroup"
      "\\let\\@writefile\\@gobbletwo"
      "\\let\\@newl@bel\\aqx@labeldef"
      "\\makeatletter"
      "\\openin\\@inputcheck\\jobname.aux\\relax"
      "\\ifeof\\@inputcheck"
      "\\else"
        "\\closein\\@inputcheck"
        "\\@@input\\jobname.aux"
      "\\fi"
      "\\endgroup"
  "}"
  "\\def\\aqxRefreshAuxDirect{"
    "\\begingroup"
      "\\let\\@writefile\\@gobbletwo"
      "\\let\\@newl@bel\\aqx@labeldef"
      "\\makeatletter"
      "\\@@input\\jobname.aux"
    "\\endgroup"
  "}"
  "\\makeatother";

static unsigned char *build_barrier_head(const unsigned char *root,
                                         size_t mark_start, size_t mark_end,
                                         size_t *out_len)
{
  static const char cmd[] =
    "\n\\aqxPreload\n\\input{aqx-snapshot-barrier}\n";
  size_t plen = sizeof(barrier_prelude) - 1;
  size_t clen = sizeof(cmd) - 1;
  size_t total = mark_start + plen + (mark_end - mark_start) + clen;
  unsigned char *head = (unsigned char *)malloc(total ? total : 1);
  size_t i = 0;
  if (!head) return NULL;
  if (mark_start > 0)
  {
    memcpy(head, root, mark_start);
    i = mark_start;
  }
  memcpy(head + i, barrier_prelude, plen);
  i += plen;
  if (mark_end > mark_start)
  {
    memcpy(head + i, root + mark_start, mark_end - mark_start);
    i += mark_end - mark_start;
  }
  memcpy(head + i, cmd, clen);
  *out_len = total;
  return head;
}

static unsigned char *build_barrier_body(const unsigned char *root,
                                         size_t root_len, size_t split,
                                         const char *refresh,
                                         const unsigned char *aux,
                                         size_t aux_len,
                                         size_t *out_len)
{
  static const char aux_begin[] =
    "\\begingroup\\makeatletter"
    "\\let\\@writefile\\@gobbletwo"
    "\\let\\@newl@bel\\aqx@labeldef ";
  static const char aux_end[] = " \\endgroup";
  size_t rlen = refresh ? strlen(refresh) : 0;
  size_t alen = aux ? aux_len : 0;
  size_t begin_len = aux ? sizeof(aux_begin) - 1 : 0;
  size_t end_len = aux ? sizeof(aux_end) - 1 : 0;
  size_t pad = count_source_lines(root, split);
  size_t rest = root_len - split;
  size_t total = begin_len + alen + end_len + rlen + pad + rest;
  unsigned char *body = (unsigned char *)malloc(total ? total : 1);
  size_t i = 0;
  if (!body) return NULL;
  if (aux)
  {
    size_t k;
    memcpy(body + i, aux_begin, begin_len);
    i += begin_len;
    for (k = 0; k < alen; k++)
    {
      unsigned char ch = aux[k];
      body[i++] = (ch == '\n' || ch == '\r') ? ' ' : ch;
    }
    memcpy(body + i, aux_end, end_len);
    i += end_len;
  }
  if (rlen > 0)
  {
    memcpy(body + i, refresh, rlen);
    i += rlen;
  }
  if (pad > 0)
  {
    memset(body + i, '\n', pad);
    i += pad;
  }
  if (rest > 0)
  {
    memcpy(body + i, root + split, rest);
    i += rest;
  }
  *out_len = i;
  return body;
}

static int update_root_entry(aqx_compiler *c, fileentry_t *e,
                             const unsigned char *data, size_t len)
{
  fz_buffer *b = e->edit_data;
  if (b)
  {
    size_t common = b->len < len ? b->len : len;
    size_t i = 0;
    while (i < common && b->data[i] == data[i]) i++;
    if (i == common && b->len == len)
      return -1; /* unchanged */
    if (b->cap < len + 1)
      fz_resize_buffer(c->ctx, b, len + 128);
    if (len > 0)
      memcpy(b->data, data, len);
    b->len = len;
    b->data[len] = 0;
    return (int)i;
  }
  e->edit_data = fz_new_buffer_from_copied_data(c->ctx, data, len);
  if (e->fs_data)
  {
    size_t common = e->fs_data->len < len ? e->fs_data->len : len;
    size_t i = 0;
    while (i < common && e->fs_data->data[i] == data[i]) i++;
    return (int)i;
  }
  if (e->seen >= 0)
    return 0;
  return -1;
}

static void copy_buffer_out(fz_buffer *buf, unsigned char **out, size_t *out_len,
                            int nul_terminate)
{
  size_t n;
  unsigned char *copy;
  *out = NULL;
  *out_len = 0;
  if (!buf) return;
  n = buf->len;
  copy = (unsigned char *)malloc(n + (nul_terminate ? 1 : 0));
  if (!copy) return;
  if (n > 0) memcpy(copy, buf->data, n);
  if (nul_terminate) copy[n] = 0;
  *out = copy;
  *out_len = n;
}

static unsigned char *replace_bytes(const unsigned char *in, size_t len,
                                    const char *needle, const char *repl,
                                    size_t *out_len, int nul_terminate)
{
  size_t nlen = strlen(needle), rlen = strlen(repl);
  size_t count = 0, i = 0, o = 0, newlen;
  unsigned char *out;
  if (!in || !len || !nlen) return NULL;
  while (i + nlen <= len)
  {
    if (memcmp(in + i, needle, nlen) == 0)
    {
      count++;
      i += nlen;
    }
    else
      i++;
  }
  if (!count) return NULL;
  newlen = len - count * nlen + count * rlen;
  out = (unsigned char *)malloc(newlen + (nul_terminate ? 1 : 0));
  if (!out) return NULL;
  i = 0;
  while (i < len)
  {
    if (i + nlen <= len && memcmp(in + i, needle, nlen) == 0)
    {
      if (rlen > 0) memcpy(out + o, repl, rlen);
      o += rlen;
      i += nlen;
    }
    else
      out[o++] = in[i++];
  }
  if (nul_terminate) out[o] = 0;
  *out_len = o;
  return out;
}

static void rewrite_barrier_refs(aqx_compile_result *r, const char *doc_name)
{
  static const char hidden[] = "aqx-snapshot-barrier.tex";
  size_t n = 0;
  unsigned char *p;
  if (!r || !doc_name || !*doc_name) return;
  if (r->log && r->log_len > 0)
  {
    p = replace_bytes((const unsigned char *)r->log, r->log_len,
                      hidden, doc_name, &n, 1);
    if (p)
    {
      free(r->log);
      r->log = (char *)p;
      r->log_len = n;
    }
  }
  if (r->synctex && r->synctex_len > 0)
  {
    p = replace_bytes(r->synctex, r->synctex_len, hidden, doc_name, &n, 0);
    if (p)
    {
      free(r->synctex);
      r->synctex = p;
      r->synctex_len = n;
    }
  }
}

/* ----------------------------- public API ------------------------------- */

aqx_compiler *aqx_compiler_open(const char *engine_path, const char *doc_path,
                                const char *override_path,
                                const char *texmf_root)
{
  aqx_compiler *c;
  const char *slash;

  aqx_last_open_error[0] = 0;
  signal(SIGPIPE, SIG_IGN);
  if (!engine_path || !*engine_path || !doc_path || !*doc_path)
  {
    strcpy(aqx_last_open_error, "missing engine or document path");
    return NULL;
  }

  c = (aqx_compiler *)calloc(1, sizeof(*c));
  if (!c)
  {
    strcpy(aqx_last_open_error, "out of memory");
    return NULL;
  }
  c->engine_path = absolute_path(engine_path);
  c->doc_path = absolute_path(doc_path);
  c->override_path = override_path ? absolute_path(override_path) : NULL;
  c->texmf_root = texmf_root ? xstrdup(texmf_root) : NULL;
  if (!c->engine_path || !c->doc_path ||
      (override_path && !c->override_path) ||
      (texmf_root && !c->texmf_root))
  {
    strcpy(aqx_last_open_error, "out of memory resolving paths");
    aqx_compiler_close(c);
    return NULL;
  }
  if (getcwd(c->orig_cwd, sizeof(c->orig_cwd)))
    c->have_cwd = 1;

  slash = strrchr(c->doc_path, '/');
  if (slash)
  {
    size_t dlen = (size_t)(slash - c->doc_path);
    if (dlen == 0) dlen = 1;
    c->doc_dir = (char *)malloc(dlen + 1);
    if (c->doc_dir)
    {
      memcpy(c->doc_dir, c->doc_path, dlen);
      c->doc_dir[dlen] = 0;
    }
    c->doc_name = xstrdup(slash + 1);
  }
  else
  {
    c->doc_dir = xstrdup(".");
    c->doc_name = xstrdup(c->doc_path);
  }
  if (!c->doc_dir || !c->doc_name)
  {
    strcpy(aqx_last_open_error, "out of memory resolving document path");
    aqx_compiler_close(c);
    return NULL;
  }
  if (access(c->engine_path, X_OK) != 0)
  {
    strcpy(aqx_last_open_error, "engine executable not found");
    aqx_compiler_close(c);
    return NULL;
  }

  setup_child_env(c->texmf_root);
  if (chdir(c->doc_dir) != 0)
  {
    strcpy(aqx_last_open_error, "could not enter document directory");
    aqx_compiler_close(c);
    return NULL;
  }

  c->ctx = fz_new_context();
  if (!c->ctx)
  {
    strcpy(aqx_last_open_error, "could not create graphics context");
    aqx_compiler_close(c);
    return NULL;
  }

  c->engine = txp_create_tex_engine(
      c->ctx, c->engine_path, true /* use_texlive */, true /* stream_mode */,
      "", c->doc_name, aqx_texmf_hooks(c->texmf_root ? c->texmf_root : "."));
  if (!c->engine)
  {
    strcpy(aqx_last_open_error, "could not create compile engine");
    aqx_compiler_close(c);
    return NULL;
  }
  return c;
}

static int compiler_compile_impl(aqx_compiler *c,
                                 const unsigned char *override_data,
                                 size_t override_len,
                                 int want_synctex,
                                 aqx_compile_result *result)
{
  const unsigned char *root;
  size_t root_len;
  unsigned char *owned = NULL;
  fileentry_t *entry;
  int changed;
  int restarted;
  int reruns;
  int used_barrier = 0;
  fz_buffer *docbuf;
  fz_buffer *outbuf;

  if (!c || !result) return -1;
  result_clear(result);
  if (c->broken || !c->engine)
  {
    set_error(result, "compile session is broken");
    return -1;
  }

  if (override_data && c->override_path && c->doc_path &&
      strcmp(c->override_path, c->doc_path) == 0)
  {
    root = override_data;
    root_len = override_len;
  }
  else
  {
    owned = read_disk_file(c->doc_path, &root_len);
    if (owned)
      root = owned;
    else
    {
      root = (const unsigned char *)"";
      root_len = 0;
    }
  }

  txp_engine_set_doc_size(c->engine, root_len > 0 ? (int)root_len : 0);

  {
    static const char bname[] = "aqx-snapshot-barrier";
    size_t split = 0, mark_start = 0;
    unsigned char *head = NULL, *body = NULL;
    size_t head_len = 0, body_len = 0;
    int use_barrier = 0;

    if (root_len > 0)
    {
      split = snapshot_split(root, root_len, &mark_start);
      use_barrier = split > 0;
    }
    used_barrier = use_barrier;
    c->aux_start_state = 0;
    c->aux_start_hash = 0;
    c->aux_start_len = 0;
    if (use_barrier)
    {
      const char *refresh = "\\aqxRefreshAux{}";
      const unsigned char *aux = NULL;
      size_t aux_len = 0;
      int aux_state = txp_engine_root_aux_state(c->engine);
      aqx_aux_signature(c->engine, &c->aux_start_state,
                        &c->aux_start_hash, &c->aux_start_len);
      if (aux_state == 2)
      {
        const unsigned char *data = txp_engine_root_aux_data(c->engine,
                                                             &aux_len);
        int embed = data && aux_len > 0 && aux_len <= 8192;
        size_t k;
        if (embed)
        {
          for (k = 0; k < aux_len; k++)
          {
            if (data[k] == '%' || data[k] == 0)
            {
              embed = 0;
              break;
            }
          }
        }
        if (embed)
        {
          aux = data;
          refresh = "";
        }
        else
          refresh = "\\aqxRefreshAuxDirect{}";
      }
      else if (aux_state == 1)
        refresh = "";
      head = build_barrier_head(root, mark_start, split, &head_len);
      body = build_barrier_body(root, root_len, split, refresh,
                                aux, aux_len, &body_len);
      if (!head || !body)
      {
        if (head) free(head);
        if (body) free(body);
        if (owned) free(owned);
        set_error(result, "out of memory building snapshot barrier");
        return -1;
      }
    }

    send(begin_changes, c->engine, c->ctx);

    entry = send(find_file, c->engine, c->ctx, c->doc_name);
    if (!entry)
    {
      send(end_changes, c->engine, c->ctx);
      if (head) free(head);
      if (body) free(body);
      if (owned) free(owned);
      set_error(result, "could not create root document entry");
      return -1;
    }
    changed = update_root_entry(c, entry,
                                use_barrier ? head : root,
                                use_barrier ? head_len : root_len);
    if (changed >= 0)
      send(notify_file_changes, c->engine, c->ctx, entry, changed);

    if (use_barrier)
    {
      char bpath[64];
      fileentry_t *be;
      strcpy(bpath, bname);
      be = send(find_file, c->engine, c->ctx, bpath);
      if (!be)
      {
        send(end_changes, c->engine, c->ctx);
        free(head); free(body);
        if (owned) free(owned);
        set_error(result, "could not create barrier entry");
        return -1;
      }
      changed = update_root_entry(c, be, body, body_len);
      if (changed >= 0)
        send(notify_file_changes, c->engine, c->ctx, be, changed);

      strcat(bpath, ".tex");
      be = send(find_file, c->engine, c->ctx, bpath);
      if (!be)
      {
        send(end_changes, c->engine, c->ctx);
        free(head); free(body);
        if (owned) free(owned);
        set_error(result, "could not create barrier entry");
        return -1;
      }
      changed = update_root_entry(c, be, body, body_len);
      if (changed >= 0)
        send(notify_file_changes, c->engine, c->ctx, be, changed);
    }
    if (head) free(head);
    if (body) free(body);
    restarted = send(end_changes, c->engine, c->ctx);
  }

  if (restarted)
    send(step, c->engine, c->ctx, true);
  if (!c->started)
  {
    send(step, c->engine, c->ctx, true);
    c->started = 1;
  }
  if (owned) { free(owned); owned = NULL; }

  run_until_done(c);

  /* Auxiliary-file convergence: run finishing passes until aux files are
     byte-stable, mirroring the interactive driver's rerun loop. */
  reruns = 0;
  while (send(aux_dirty, c->engine) && !send(is_finishing, c->engine))
  {
    if (reruns >= 5)
      break;
    reruns++;
    send(start_finishing, c->engine);
    run_until_done(c);
    send(finish_convergence, c->engine, c->ctx);
    if (txp_engine_last_converged(c->engine))
    {
      /* Convergence leaves the completed XDV/output in place and keeps the
         live snapshot at the bottom of the stack for future rollbacks. Only
         run again if convergence had to rebuild the process stack from
         scratch (which resets the output to empty). */
      if (!txp_engine_document_data(c->engine) ||
          txp_engine_document_data(c->engine)->len == 0)
        run_until_done(c);
      txp_engine_clear_aux_dirty(c->engine);
      break;
    }
    /* Not converged: finish_convergence respawned a fresh run with the
       stashed aux files.  Run it out so it can produce new aux. */
    run_until_done(c);
  }

  docbuf = txp_engine_document_data(c->engine);
  outbuf = txp_engine_stdout_data(c->engine);
  copy_buffer_out(docbuf, &result->xdv, &result->xdv_len, 0);
  copy_buffer_out(outbuf, (unsigned char **)&result->log, &result->log_len, 1);
  if (want_synctex)
  {
    fz_buffer *synbuf = NULL;
    send(synctex, c->engine, &synbuf);
    copy_buffer_out(synbuf, &result->synctex, &result->synctex_len, 0);
    result->tex_scale = send(scale_factor, c->engine);
  }
  if (!result->log)
  {
    result->log = xstrdup("");
    result->log_len = 0;
  }
  if (used_barrier)
    rewrite_barrier_refs(result, c->doc_name);
  {
    int final_state;
    unsigned long final_hash;
    size_t final_len;
    aqx_aux_signature(c->engine, &final_state, &final_hash, &final_len);
    c->aux_changed = (final_state != c->aux_start_state ||
                      final_hash != c->aux_start_hash ||
                      final_len != c->aux_start_len);
  }

  result->exit_code = (result->xdv && result->xdv_len > 0) ? 0 : 1;
  result->ok = (result->xdv && result->xdv_len > 0) ? 1 : 0;
  return 0;
}

int aqx_compiler_compile(aqx_compiler *c,
                         const unsigned char *override_data,
                         size_t override_len,
                         aqx_compile_result *result)
{
  return compiler_compile_impl(c, override_data, override_len, 1, result);
}

void aqx_compiler_close(aqx_compiler *c)
{
  if (!c) return;
  if (c->engine)
  {
    send(destroy, c->engine, c->ctx);
    c->engine = NULL;
  }
  if (c->ctx)
  {
    fz_drop_context(c->ctx);
    c->ctx = NULL;
  }
  if (c->have_cwd)
    chdir(c->orig_cwd);
  if (c->engine_path) free(c->engine_path);
  if (c->doc_path) free(c->doc_path);
  if (c->doc_dir) free(c->doc_dir);
  if (c->doc_name) free(c->doc_name);
  if (c->override_path) free(c->override_path);
  if (c->texmf_root) free(c->texmf_root);
  free(c);
}

/* ------------------------------- cache ---------------------------------- */

static aqx_compiler *cached_compiler;
static volatile int reload_requested = 0;
static char *cached_engine;
static char *cached_doc;
static char *cached_override;
static char *cached_texmf;

static int same_string(const char *a, const char *b)
{
  if (!a && !b) return 1;
  if (!a || !b) return 0;
  return strcmp(a, b) == 0;
}

void aqx_compile_request_reload(void)
{
  reload_requested = 1;
}

static void cache_close(void)
{
  if (cached_compiler) aqx_compiler_close(cached_compiler);
  cached_compiler = NULL;
  if (cached_engine) free(cached_engine);
  if (cached_doc) free(cached_doc);
  if (cached_override) free(cached_override);
  if (cached_texmf) free(cached_texmf);
  cached_engine = cached_doc = cached_override = cached_texmf = NULL;
}

/* Drop a session whose engine may be dead or wedged without sending another
   destroy message over the broken protocol. */
static void cache_abandon(void)
{
  kill_tracked_engines();
  if (cached_compiler)
  {
    cached_compiler->engine = NULL;
    aqx_compiler_close(cached_compiler);
  }
  cached_compiler = NULL;
  if (cached_engine) free(cached_engine);
  if (cached_doc) free(cached_doc);
  if (cached_override) free(cached_override);
  if (cached_texmf) free(cached_texmf);
  cached_engine = cached_doc = cached_override = cached_texmf = NULL;
}

static int compile_protected(aqx_compiler *c,
                             const unsigned char *override_data,
                             size_t override_len,
                             int want_synctex,
                             aqx_compile_result *result)
{
  int rc;
  if (setjmp(aqx_compile_trap) != 0)
  {
    aqx_compile_trap_active = 0;
    return -2;
  }
  aqx_compile_trap_active = 1;
  rc = compiler_compile_impl(c, override_data, override_len,
                             want_synctex, result);
  aqx_compile_trap_active = 0;
  return rc;
}

static int cache_matches(const char *engine, const char *doc,
                         const char *override_path, const char *texmf)
{
  return cached_compiler &&
         same_string(cached_engine, engine) &&
         same_string(cached_doc, doc) &&
         same_string(cached_override, override_path) &&
         same_string(cached_texmf, texmf);
}

static void cache_store(aqx_compiler *c, const char *engine, const char *doc,
                        const char *override_path, const char *texmf)
{
  cache_close();
  cached_compiler = c;
  cached_engine = engine ? xstrdup(engine) : NULL;
  cached_doc = doc ? xstrdup(doc) : NULL;
  cached_override = override_path ? xstrdup(override_path) : NULL;
  cached_texmf = texmf ? xstrdup(texmf) : NULL;
}

static int aqx_compile_common(const char *engine_path, const char *doc_path,
                              const char *override_path,
                              const unsigned char *override_data,
                              size_t override_len,
                              const char *texmf_root, int want_synctex,
                              aqx_compile_result *result)
{
  int attempt;
  int rc;

  if (!result) return -1;
  result_clear(result);
  if (!want_synctex) result->tex_scale = 0.0f;

  /* Rate-limit restarts after repeated engine crashes/failures so a bad
     document or dead engine cannot spawn processes in a tight loop. */
  if (aqx_failure_streak >= 2 &&
      aqx_now_seconds_compile() - aqx_last_failure_time <
          AQX_ENGINE_COOLDOWN_SECONDS)
  {
    set_error(result, "compile engine failed repeatedly; waiting before restart");
    return -1;
  }
  if (aqx_failure_streak >= 2) aqx_failure_streak = 0;

  for (attempt = 0; attempt < 2; attempt++)
  {
    int fresh = 0;
    if (!cache_matches(engine_path, doc_path, override_path, texmf_root))
    {
      aqx_compiler *c = aqx_compiler_open(engine_path, doc_path,
                                          override_path, texmf_root);
      if (!c)
      {
        set_error(result, aqx_last_open_error[0] ? aqx_last_open_error :
                         "could not start compile session");
        aqx_compile_note_failure();
        return -1;
      }
      cache_store(c, engine_path, doc_path, override_path, texmf_root);
      fresh = 1;
    }

    rc = compile_protected(cached_compiler, override_data, override_len,
                           want_synctex, result);
    if (rc == -2)
    {
      cache_abandon();
      aqx_compile_result_free(result);
      aqx_compile_note_failure();
      if (attempt == 1 || aqx_failure_streak >= 2) break;
      continue;
    }
    if (rc >= 0 && fresh && result->ok && cached_compiler->aux_changed)
    {
      /* The first (cold) pass generated aux files that differ from what the
         barrier embedded.  One hidden warm pass rebuilds the barrier with
         the stable aux and leaves checkpoints aligned with it, so the first
         real edit does not pay a full-body rollback. */
      aqx_compile_result warm;
      int rc2;
      memset(&warm, 0, sizeof(warm));
      rc2 = compile_protected(cached_compiler, override_data, override_len,
                              want_synctex, &warm);
      if (rc2 == -2)
      {
        cache_abandon();
        aqx_compile_note_failure();
        return 0;
      }
      if (rc2 >= 0 && warm.ok)
      {
        aqx_compile_result_free(result);
        *result = warm;
        aqx_compile_note_success();
        return 0;
      }
      aqx_compile_result_free(&warm);
      if (rc2 < 0)
      {
        /* Keep the first result's engine state if the warm pass failed. */
      }
    }
    if (rc >= 0)
    {
      aqx_compile_note_success();
      return rc;
    }

    cache_abandon();
    aqx_compile_result_free(result);
    aqx_compile_note_failure();
    if (attempt == 1 || aqx_failure_streak >= 2) break;
  }
  if (aqx_failure_streak >= 2 &&
      aqx_now_seconds_compile() - aqx_last_failure_time <
          AQX_ENGINE_COOLDOWN_SECONDS)
    set_error(result, "compile engine failed repeatedly; waiting before restart");
  else
    set_error(result, "compile session failed");
  return -1;
}

int aqx_compile(const char *engine_path, const char *doc_path,
                const char *override_path,
                const unsigned char *override_data, size_t override_len,
                const char *texmf_root, aqx_compile_result *result)
{
  return aqx_compile_common(engine_path, doc_path, override_path,
                            override_data, override_len, texmf_root, 1,
                            result);
}

int aqx_compile_preview(const char *engine_path, const char *doc_path,
                        const char *override_path,
                        const unsigned char *override_data,
                        size_t override_len,
                        const char *texmf_root,
                        aqx_compile_result *result)
{
  if (reload_requested)
  {
    reload_requested = 0;
    cache_close();
  }
  return aqx_compile_common(engine_path, doc_path, override_path,
                            override_data, override_len, texmf_root, 0,
                            result);
}

static int fetch_synctex_impl(aqx_compile_result *result)
{
  fz_buffer *synbuf = NULL;
  send(synctex, cached_compiler->engine, &synbuf);
  copy_buffer_out(synbuf, &result->synctex, &result->synctex_len, 0);
  result->tex_scale = send(scale_factor, cached_compiler->engine);
  /* Forward search matches source filenames, so apply the same barrier
     input-name rewrite that a compile-time SyncTeX fetch performs. */
  if (result->synctex && cached_compiler->doc_name)
    rewrite_barrier_refs(result, cached_compiler->doc_name);
  result->ok = result->synctex ? 1 : 0;
  return 0;
}

int aqx_compile_fetch_synctex(const char *engine_path, const char *doc_path,
                              const char *override_path,
                              const char *texmf_root,
                              aqx_compile_result *result)
{
  int rc;
  if (!result) return -1;
  if (reload_requested)
  {
    reload_requested = 0;
    cache_close();
  }
  result_clear(result);
  if (!cached_compiler ||
      !cache_matches(engine_path, doc_path, override_path, texmf_root) ||
      !cached_compiler->engine)
  {
    set_error(result, "no compiled session for synctex");
    return -1;
  }
  if (setjmp(aqx_compile_trap) != 0)
  {
    aqx_compile_trap_active = 0;
    cache_abandon();
    aqx_compile_note_failure();
    result_clear(result);
    set_error(result, "compile engine crashed while fetching SyncTeX");
    return -1;
  }
  aqx_compile_trap_active = 1;
  rc = fetch_synctex_impl(result);
  aqx_compile_trap_active = 0;
  return rc;
}

void aqx_compile_abort_engines(void)
{
  kill_tracked_engines();
}

void aqx_compile_shutdown(void)
{
  cache_close();
  kill_tracked_engines();
}
