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
#include <stdbool.h>
#include <mupdf/fitz.h>

#include "aqx_compile.h"
#include "engine.h"
#include "editor.h"

#define XPATHBUF 4096

/* ------------------------------ PID tracking ---------------------------- */

#define AQX_MAX_TRACKED_PIDS 512
static volatile pid_t aqx_tracked_pids[AQX_MAX_TRACKED_PIDS];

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
    pid_t pid = aqx_tracked_pids[i];
    if (pid > 0)
    {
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
};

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

/* ----------------------------- public API ------------------------------- */

aqx_compiler *aqx_compiler_open(const char *engine_path, const char *doc_path,
                                const char *override_path,
                                const char *texmf_root)
{
  aqx_compiler *c;
  const char *slash;

  aqx_last_open_error[0] = 0;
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

int aqx_compiler_compile(aqx_compiler *c,
                         const unsigned char *override_data,
                         size_t override_len,
                         aqx_compile_result *result)
{
  const unsigned char *root;
  size_t root_len;
  unsigned char *owned = NULL;
  fileentry_t *entry;
  int changed;
  int restarted;
  int reruns;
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

  send(begin_changes, c->engine, c->ctx);

  entry = send(find_file, c->engine, c->ctx, c->doc_name);
  if (!entry)
  {
    send(end_changes, c->engine, c->ctx);
    if (owned) free(owned);
    set_error(result, "could not create root document entry");
    return -1;
  }
  changed = update_root_entry(c, entry, root, root_len);
  if (changed >= 0)
    send(notify_file_changes, c->engine, c->ctx, entry, changed);
  restarted = send(end_changes, c->engine, c->ctx);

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

  result->exit_code = (result->xdv && result->xdv_len > 0) ? 0 : 1;
  result->ok = (result->xdv && result->xdv_len > 0) ? 1 : 0;
  return 0;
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

int aqx_compile(const char *engine_path, const char *doc_path,
                const char *override_path,
                const unsigned char *override_data, size_t override_len,
                const char *texmf_root, aqx_compile_result *result)
{
  int attempt;
  int rc;

  if (!result) return -1;
  result_clear(result);

  for (attempt = 0; attempt < 2; attempt++)
  {
    if (!cache_matches(engine_path, doc_path, override_path, texmf_root))
    {
      aqx_compiler *c = aqx_compiler_open(engine_path, doc_path,
                                          override_path, texmf_root);
      if (!c)
      {
        set_error(result, aqx_last_open_error[0] ? aqx_last_open_error :
                         "could not start compile session");
        return -1;
      }
      cache_store(c, engine_path, doc_path, override_path, texmf_root);
    }

    rc = aqx_compiler_compile(cached_compiler, override_data, override_len,
                              result);
    if (rc >= 0) return rc;

    cache_close();
    aqx_compile_result_free(result);
    if (attempt == 1) break;
  }
  set_error(result, "compile session failed");
  return -1;
}

void aqx_compile_shutdown(void)
{
  cache_close();
  kill_tracked_engines();
}
