/*
 * aqx_compile.c -- persistent compile client for the TeXpresso engine.
 *
 * The engine is started once.  Its first request to read the root document is
 * turned into a fork: the original process stays paused at that read and the
 * child runs the document.  Every later compile forks another child from the
 * same warm snapshot, so the 22 MB XeTeX format is never reloaded.
 *
 * The client speaks the `-texpresso` file protocol directly.  Unsaved editor
 * contents are served in place of the root file, and generated XDV/log bytes
 * are collected in memory.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <errno.h>
#include <signal.h>
#include <limits.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <sys/resource.h>
#include <sys/select.h>
#include <sys/time.h>

#include "aqx_compile.h"

#define XFOURCC(a,b,c,d) \
  (((uint32_t)(d) << 24) | ((uint32_t)(c) << 16) | \
   ((uint32_t)(b) << 8) | (uint32_t)(a))

#define XT_CLOS XFOURCC('C','L','O','S')
#define XT_DONE XFOURCC('D','O','N','E')
#define XT_FORK XFOURCC('F','O','R','K')
#define XT_GPIC XFOURCC('G','P','I','C')
#define XT_OPRD XFOURCC('O','P','R','D')
#define XT_OPWR XFOURCC('O','P','W','R')
#define XT_OPEN XFOURCC('O','P','E','N')
#define XT_PASS XFOURCC('P','A','S','S')
#define XT_READ XFOURCC('R','E','A','D')
#define XT_SEEN XFOURCC('S','E','E','N')
#define XT_SIZE XFOURCC('S','I','Z','E')
#define XT_SPIC XFOURCC('S','P','I','C')
#define XT_APND XFOURCC('A','P','N','D')
#define XT_MTIM XFOURCC('M','T','I','M')
#define XT_CHLD XFOURCC('C','H','L','D')

#define XMAX_FILES 256
#define XPATHBUF 4096

typedef struct
{
  int used;
  int is_write;
  uint32_t id;
  char *path;
  unsigned char *data;
  size_t len;
  size_t cap;
  uint32_t mtime;
} xfile;

typedef struct
{
  char *path;
  unsigned char *data;
  size_t len;
} xwritten;

typedef struct
{
  xfile files[XMAX_FILES];
  xwritten written[XMAX_FILES];
  int nwritten;
  unsigned char *stdout_data;
  size_t stdout_len;
  size_t stdout_cap;
  xfile *last_opened;
  /* Synthetic document body served as an \input file after the snapshot. */
  uint32_t barrier_fid;
  int barrier_active;
  const unsigned char *barrier_data;
  size_t barrier_len;
  const char *base_dir;
} xsession;

typedef struct
{
  int fd;
  int passed_fd;
} xchannel;

struct aqx_compiler
{
  int parent_fd;
  pid_t parent_pid;
  char *engine_path;
  char *doc_path;
  char *doc_dir;
  char *override_path;
  char *texmf_root;
  xsession base;
  uint32_t root_fid;
  uint32_t barrier_fid;
  int barrier_mode;
  int have_parent_read;
  int broken;
  int warmed;
  unsigned char *snap_prefix;
  size_t snap_prefix_len;
};

static char aqx_last_open_error[512];
/* Engine PIDs that may not yet be owned by the cached compiler/session.
   aqx_compile_shutdown() kills these too, so quitting during startup or
   format generation cannot leave an orphaned texpresso-xetex process. */
static volatile pid_t aqx_starting_pid;
static volatile pid_t aqx_active_child_pid;

/* Optional AQX_PROFILE=1 instrumentation (stderr only). */
static int aqx_prof_on;
static int aqx_prof_timeline;
static double aqx_prof_serve_t0;
static double aqx_prof_now(void)
{
  struct timeval tv;
  gettimeofday(&tv, NULL);
  return (double)tv.tv_sec + (double)tv.tv_usec / 1000000.0;
}
static double aqx_prof_wait, aqx_prof_handle, aqx_prof_fork, aqx_prof_clone;
static double aqx_prof_serve;
static long aqx_prof_queries, aqx_prof_reads, aqx_prof_apnds;
static unsigned long long aqx_prof_read_bytes, aqx_prof_apnd_bytes;
static long aqx_prof_tags[16];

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

static int has_suffix(const char *s, const char *suffix)
{
  size_t ls = strlen(s), lf = strlen(suffix);
  return ls >= lf && strcmp(s + ls - lf, suffix) == 0;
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
  if (r->error) free(r->error);
  memset(r, 0, sizeof(*r));
}

static int reserve(unsigned char **buf, size_t *cap, size_t need)
{
  size_t ncap;
  unsigned char *nbuf;
  if (need <= *cap) return 0;
  ncap = *cap ? *cap : 1024;
  while (ncap < need) ncap *= 2;
  nbuf = (unsigned char *)realloc(*buf, ncap);
  if (!nbuf) return -1;
  *buf = nbuf;
  *cap = ncap;
  return 0;
}

/* ------------------------------ path helpers ---------------------------- */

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

static void set_nosigpipe(int fd)
{
#ifdef SO_NOSIGPIPE
  int one = 1;
  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#else
  (void)fd;
#endif
}

/* ------------------------------- I/O ------------------------------------ */

static int read_full(xchannel *c, void *buf, size_t len)
{
  size_t got = 0;
  char *p = (char *)buf;
  while (got < len)
  {
    ssize_t n;
    struct msghdr msg;
    struct iovec iov;
    char control[256];

    memset(&msg, 0, sizeof(msg));
    memset(control, 0, sizeof(control));
    iov.iov_base = p + got;
    iov.iov_len = len - got;
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = control;
    msg.msg_controllen = sizeof(control);

    do
    {
      n = recvmsg(c->fd, &msg, 0);
    } while (n < 0 && errno == EINTR);

    if (n < 0) return -1;
    if (n == 0) return got == 0 ? 0 : -1;
    got += (size_t)n;

    if (msg.msg_controllen >= sizeof(struct cmsghdr))
    {
      struct cmsghdr *cm = CMSG_FIRSTHDR(&msg);
      if (cm && cm->cmsg_level == SOL_SOCKET &&
          cm->cmsg_type == SCM_RIGHTS)
      {
        int *fds = (int *)CMSG_DATA(cm);
        int nfds = (int)((cm->cmsg_len - CMSG_LEN(0)) / sizeof(int));
        int i;
        for (i = 0; i < nfds; i++)
        {
          if (c->passed_fd == -1)
            c->passed_fd = fds[i];
          else
            close(fds[i]);
        }
      }
    }
  }
  return 1;
}

static int write_full(int fd, const void *buf, size_t len)
{
  const char *p = (const char *)buf;
  while (len > 0)
  {
    ssize_t n = write(fd, p, len);
    if (n < 0)
    {
      if (errno == EINTR) continue;
      return -1;
    }
    if (n == 0) return -1;
    p += n;
    len -= (size_t)n;
  }
  return 0;
}

static int read_u32(xchannel *c, uint32_t *v)
{
  unsigned char b[4];
  int rc = read_full(c, b, 4);
  if (rc != 1) return rc;
  *v = (uint32_t)b[0] | ((uint32_t)b[1] << 8) |
       ((uint32_t)b[2] << 16) | ((uint32_t)b[3] << 24);
  return 1;
}

static int write_u32(int fd, uint32_t v)
{
  unsigned char b[4];
  b[0] = (unsigned char)(v & 0xFF);
  b[1] = (unsigned char)((v >> 8) & 0xFF);
  b[2] = (unsigned char)((v >> 16) & 0xFF);
  b[3] = (unsigned char)((v >> 24) & 0xFF);
  return write_full(fd, b, 4);
}

static int read_zstr(xchannel *c, char *buf, size_t max)
{
  size_t n = 0;
  for (;;)
  {
    char ch;
    if (read_full(c, &ch, 1) != 1) return -1;
    if (ch == '\0') break;
    if (n + 1 >= max) return -1;
    buf[n++] = ch;
  }
  buf[n] = '\0';
  return 0;
}

/* ----------------------------- file sessions ---------------------------- */

static xfile *find_file(xsession *s, uint32_t id)
{
  int i;
  for (i = 0; i < XMAX_FILES; i++)
    if (s->files[i].used && s->files[i].id == id)
      return &s->files[i];
  return NULL;
}

static void free_file(xfile *f)
{
  if (f->path) free(f->path);
  if (f->data) free(f->data);
  memset(f, 0, sizeof(*f));
}

static xfile *alloc_file(xsession *s, uint32_t id, const char *path,
                         int is_write)
{
  xfile *f = find_file(s, id);
  int i;
  if (f)
  {
    free_file(f);
  }
  else
  {
    for (i = 0; i < XMAX_FILES; i++)
      if (!s->files[i].used) break;
    if (i >= XMAX_FILES) return NULL;
    f = &s->files[i];
    memset(f, 0, sizeof(*f));
  }
  f->used = 1;
  f->is_write = is_write;
  f->id = id;
  f->path = xstrdup(path);
  if (!f->path) { memset(f, 0, sizeof(*f)); return NULL; }
  return f;
}

static xwritten *find_written(xsession *s, const char *path)
{
  int i;
  for (i = 0; i < s->nwritten; i++)
    if (strcmp(s->written[i].path, path) == 0)
      return &s->written[i];
  return NULL;
}

static void remember_written(xsession *s, xfile *f)
{
  xwritten *w = find_written(s, f->path);
  unsigned char *copy = NULL;
  if (f->len > 0)
  {
    copy = (unsigned char *)malloc(f->len);
    if (!copy) return;
    memcpy(copy, f->data, f->len);
  }
  if (w)
  {
    if (w->data) free(w->data);
    w->data = copy;
    w->len = f->len;
    return;
  }
  if (s->nwritten >= XMAX_FILES)
  {
    if (copy) free(copy);
    return;
  }
  w = &s->written[s->nwritten];
  w->path = xstrdup(f->path);
  if (!w->path)
  {
    if (copy) free(copy);
    return;
  }
  w->data = copy;
  w->len = f->len;
  s->nwritten++;
}

static void free_written(xsession *s)
{
  int i;
  for (i = 0; i < s->nwritten; i++)
  {
    if (s->written[i].path) free(s->written[i].path);
    if (s->written[i].data) free(s->written[i].data);
  }
  s->nwritten = 0;
}

static void session_init(xsession *s)
{
  memset(s, 0, sizeof(*s));
}

static void session_free(xsession *s)
{
  int i;
  for (i = 0; i < XMAX_FILES; i++) free_file(&s->files[i]);
  free_written(s);
  if (s->stdout_data) free(s->stdout_data);
  memset(s, 0, sizeof(*s));
}

static int clone_file(xfile *dst, const xfile *src)
{
  memset(dst, 0, sizeof(*dst));
  if (!src->used) return 0;
  dst->used = src->used;
  dst->is_write = src->is_write;
  dst->id = src->id;
  dst->len = src->len;
  dst->cap = src->len;
  dst->mtime = src->mtime;
  if (src->path)
  {
    dst->path = xstrdup(src->path);
    if (!dst->path) return -1;
  }
  if (src->len > 0)
  {
    dst->data = (unsigned char *)malloc(src->len);
    if (!dst->data) return -1;
    memcpy(dst->data, src->data, src->len);
  }
  return 0;
}

static int session_clone(xsession *dst, const xsession *src)
{
  int i;
  session_init(dst);
  dst->base_dir = src->base_dir;
  for (i = 0; i < XMAX_FILES; i++)
  {
    if (clone_file(&dst->files[i], &src->files[i]) != 0)
    {
      session_free(dst);
      return -1;
    }
  }
  for (i = 0; i < src->nwritten; i++)
  {
    xwritten *w = &dst->written[i];
    w->len = src->written[i].len;
    if (src->written[i].path)
    {
      w->path = xstrdup(src->written[i].path);
      if (!w->path) { session_free(dst); return -1; }
    }
    if (w->len > 0)
    {
      w->data = (unsigned char *)malloc(w->len);
      if (!w->data) { session_free(dst); return -1; }
      memcpy(w->data, src->written[i].data, w->len);
    }
    dst->nwritten++;
  }
  if (src->stdout_len > 0)
  {
    dst->stdout_data = (unsigned char *)malloc(src->stdout_len + 1);
    if (!dst->stdout_data) { session_free(dst); return -1; }
    memcpy(dst->stdout_data, src->stdout_data, src->stdout_len);
    dst->stdout_len = src->stdout_len;
    dst->stdout_cap = src->stdout_len;
  }
  return 0;
}

/* Open a document input relative to the document directory before falling
   back to the process working directory.  This makes \input{_preamble.tex}
   and \includegraphics{figure} work no matter where the app was launched. */
static FILE *open_input_file(xsession *s, const char *path, char *used, size_t used_sz)
{
  FILE *fp;
  if (used && used_sz) used[0] = '\0';
  if (s && s->base_dir && s->base_dir[0] && path[0] != '/')
  {
    size_t dl = strlen(s->base_dir), pl = strlen(path);
    if (dl + 1 + pl + 1 <= XPATHBUF && used_sz >= XPATHBUF)
    {
      char full[XPATHBUF];
      memcpy(full, s->base_dir, dl);
      full[dl] = '/';
      memcpy(full + dl + 1, path, pl + 1);
      fp = fopen(full, "rb");
      if (fp)
      {
        strcpy(used, full);
        return fp;
      }
    }
  }
  fp = fopen(path, "rb");
  if (fp && used && used_sz)
  {
    size_t pl = strlen(path);
    if (pl + 1 <= used_sz) strcpy(used, path);
  }
  return fp;
}

static xfile *load_read_file(xsession *s, uint32_t id, const char *path,
                             const char *override_path,
                             const unsigned char *override_data,
                             size_t override_len)
{
  xfile *f;
  FILE *fp;
  long sz;
  struct stat st;
  char used_path[XPATHBUF];

  if (override_path && override_data &&
      strcmp(path, override_path) == 0)
  {
    f = alloc_file(s, id, path, 0);
    if (!f) return NULL;
    if (override_len > 0)
    {
      f->data = (unsigned char *)malloc(override_len);
      if (!f->data) { free_file(f); return NULL; }
      memcpy(f->data, override_data, override_len);
    }
    f->len = override_len;
    f->cap = override_len;
    f->mtime = 0;
    return f;
  }

  {
    xwritten *w = find_written(s, path);
    if (w)
    {
      f = alloc_file(s, id, path, 0);
      if (!f) return NULL;
      if (w->len > 0)
      {
        f->data = (unsigned char *)malloc(w->len);
        if (!f->data) { free_file(f); return NULL; }
        memcpy(f->data, w->data, w->len);
      }
      f->len = w->len;
      f->cap = w->len;
      f->mtime = 0;
      return f;
    }
  }

  fp = open_input_file(s, path, used_path, sizeof(used_path));
  if (!fp) return NULL;
  if (fseek(fp, 0, SEEK_END) != 0) { fclose(fp); return NULL; }
  sz = ftell(fp);
  if (sz < 0) { fclose(fp); return NULL; }
  rewind(fp);
  f = alloc_file(s, id, path, 0);
  if (!f) { fclose(fp); return NULL; }
  if (sz > 0)
  {
    f->data = (unsigned char *)malloc((size_t)sz);
    if (!f->data) { free_file(f); fclose(fp); return NULL; }
    if (fread(f->data, 1, (size_t)sz, fp) != (size_t)sz)
    {
      free_file(f);
      fclose(fp);
      return NULL;
    }
    f->len = (size_t)sz;
    f->cap = (size_t)sz;
  }
  if (used_path[0])
  {
    if (stat(used_path, &st) == 0) f->mtime = (uint32_t)st.st_mtime;
  }
  else if (stat(path, &st) == 0) f->mtime = (uint32_t)st.st_mtime;
  fclose(fp);
  return f;
}

/* --------------------------- protocol answers --------------------------- */

static int serve_read(xchannel *c, xsession *s, uint32_t fid, uint32_t pos,
                      uint32_t len, const char *override_path,
                      const unsigned char *override_data, size_t override_len)
{
  xfile *f = find_file(s, fid);
  const unsigned char *data = NULL;
  size_t total = 0, avail = 0;

  if (f)
  {
    if (override_path && override_data && f->path &&
        strcmp(f->path, override_path) == 0)
    {
      data = override_data;
      total = override_len;
    }
    else
    {
      data = f->data;
      total = f->len;
    }
  }
  if (f && pos <= total)
  {
    avail = total - pos;
    if (avail > len) avail = len;
  }
  if (aqx_prof_on) aqx_prof_read_bytes += avail;
  if (write_u32(c->fd, XT_READ) != 0 ||
      write_u32(c->fd, (uint32_t)avail) != 0 ||
      (avail > 0 && write_full(c->fd, data + pos, avail) != 0))
  {
    return -1;
  }
  return 0;
}

static int answer_read(xchannel *c, xsession *s, aqx_compile_result *r,
                       uint32_t fid, uint32_t pos, uint32_t len,
                       const char *override_path,
                       const unsigned char *override_data, size_t override_len)
{
  if (serve_read(c, s, fid, pos, len, override_path, override_data,
                 override_len) != 0)
  {
    set_error(r, "write READ answer failed");
    return -1;
  }
  return 0;
}

/* Answer a root-document read from bytes already loaded by the caller,
   stopping at the snapshot offset. */
static int serve_prefix_read(xchannel *c, const unsigned char *data,
                             size_t total, size_t limit, uint32_t pos,
                             uint32_t len)
{
  size_t avail = 0;
  if (pos <= limit && pos <= total)
  {
    avail = limit - pos;
    if (avail > len) avail = len;
    if (avail > total - pos) avail = total - pos;
  }
  if (aqx_prof_on) aqx_prof_read_bytes += avail;
  if (write_u32(c->fd, XT_READ) != 0 ||
      write_u32(c->fd, (uint32_t)avail) != 0 ||
      (avail > 0 && write_full(c->fd, data + pos, avail) != 0))
    return -1;
  return 0;
}

static int handle_oprd_fields(xchannel *c, xsession *s,
                              aqx_compile_result *r,
                              uint32_t fid, const char *path, uint32_t kind,
                              const char *override_path,
                              const unsigned char *override_data,
                              size_t override_len)
{
  xfile *f;
  (void)kind;
  f = load_read_file(s, fid, path, override_path, override_data,
                     override_len);
  if (f)
  {
    size_t plen = strlen(path);
    if (write_u32(c->fd, XT_OPEN) != 0 ||
        write_u32(c->fd, (uint32_t)plen) != 0 ||
        write_full(c->fd, path, plen) != 0)
    {
      set_error(r, "write OPEN failed");
      return -1;
    }
    s->last_opened = f;
  }
  else
  {
    if (write_u32(c->fd, XT_PASS) != 0)
    {
      set_error(r, "write PASS failed");
      return -1;
    }
  }
  return 0;
}

static int handle_query(xchannel *c, xsession *s, aqx_compile_result *r,
                        uint32_t tag, const char *override_path,
                        const unsigned char *override_data, size_t override_len)
{
  switch (tag)
  {
    case XT_OPRD:
    {
      uint32_t fid, kind;
      char path[XPATHBUF];
      if (read_u32(c, &fid) != 1 ||
          read_zstr(c, path, sizeof(path)) != 0 ||
          read_u32(c, &kind) != 1)
      {
        set_error(r, "malformed OPRD");
        return -1;
      }
      return handle_oprd_fields(c, s, r, fid, path, kind,
                                override_path, override_data, override_len);
    }

    case XT_OPWR:
    {
      uint32_t fid, kind;
      char path[XPATHBUF];
      xfile *f;
      size_t plen;
      if (read_u32(c, &fid) != 1 ||
          read_zstr(c, path, sizeof(path)) != 0 ||
          read_u32(c, &kind) != 1)
      {
        set_error(r, "malformed OPWR");
        return -1;
      }
      (void)kind;
      f = alloc_file(s, fid, path, 1);
      if (!f)
      {
        set_error(r, "too many open engine files");
        return -1;
      }
      plen = strlen(path);
      if (write_u32(c->fd, XT_OPEN) != 0 ||
          write_u32(c->fd, (uint32_t)plen) != 0 ||
          write_full(c->fd, path, plen) != 0)
      {
        set_error(r, "write OPWR OPEN failed");
        return -1;
      }
      return 0;
    }

    case XT_READ:
    {
      uint32_t fid, pos, len;
      if (read_u32(c, &fid) != 1 || read_u32(c, &pos) != 1 ||
          read_u32(c, &len) != 1)
      {
        set_error(r, "malformed READ");
        return -1;
      }
      if (s->barrier_active && fid == s->barrier_fid)
      {
        size_t avail = 0;
        if (pos <= s->barrier_len)
        {
          avail = s->barrier_len - pos;
          if (avail > len) avail = len;
        }
        if (aqx_prof_on) aqx_prof_read_bytes += avail;
        if (write_u32(c->fd, XT_READ) != 0 ||
            write_u32(c->fd, (uint32_t)avail) != 0 ||
            (avail > 0 &&
             write_full(c->fd, s->barrier_data + pos, avail) != 0))
        {
          set_error(r, "write barrier READ answer failed");
          return -1;
        }
        return 0;
      }
      return answer_read(c, s, r, fid, pos, len, override_path,
                         override_data, override_len);
    }

    case XT_APND:
    {
      uint32_t fid, len;
      xfile *f = NULL;
      unsigned char *dst;
      size_t *dlen, *dcap;
      if (read_u32(c, &fid) != 1 || read_u32(c, &len) != 1)
      {
        set_error(r, "malformed APND");
        return -1;
      }
      if (fid == (uint32_t)-1)
      {
        dst = s->stdout_data;
        dlen = &s->stdout_len;
        dcap = &s->stdout_cap;
      }
      else
      {
        f = find_file(s, fid);
        if (!f)
        {
          set_error(r, "APND to unknown fid");
          return -1;
        }
        dst = f->data;
        dlen = &f->len;
        dcap = &f->cap;
      }
      if (reserve(&dst, dcap, *dlen + len + 1) != 0)
      {
        set_error(r, "out of memory in APND");
        return -1;
      }
      if (fid == (uint32_t)-1) s->stdout_data = dst;
      else f->data = dst;
      if (len > 0 && read_full(c, dst + *dlen, len) != 1)
      {
        set_error(r, "read APND data failed");
        return -1;
      }
      *dlen += len;
      if (aqx_prof_on) aqx_prof_apnd_bytes += len;
      if (write_u32(c->fd, XT_DONE) != 0)
      {
        set_error(r, "write APND DONE failed");
        return -1;
      }
      return 0;
    }

    case XT_CLOS:
    {
      uint32_t fid;
      xfile *f;
      if (read_u32(c, &fid) != 1)
      {
        set_error(r, "malformed CLOS");
        return -1;
      }
      f = find_file(s, fid);
      if (f)
      {
        if (f->is_write)
          remember_written(s, f);
        if (f->is_write && has_suffix(f->path, ".xdv") && f->len > 0)
        {
          unsigned char *copy = (unsigned char *)malloc(f->len);
          if (!copy)
          {
            set_error(r, "out of memory copying XDV");
            return -1;
          }
          memcpy(copy, f->data, f->len);
          if (r->xdv) free(r->xdv);
          r->xdv = copy;
          r->xdv_len = f->len;
        }
        free_file(f);
      }
      if (write_u32(c->fd, XT_DONE) != 0)
      {
        set_error(r, "write CLOS DONE failed");
        return -1;
      }
      return 0;
    }

    case XT_SIZE:
    {
      uint32_t fid;
      xfile *f;
      uint32_t size = 0;
      if (read_u32(c, &fid) != 1)
      {
        set_error(r, "malformed SIZE");
        return -1;
      }
      f = find_file(s, fid);
      if (f)
      {
        if (override_path && override_data && f->path &&
            strcmp(f->path, override_path) == 0)
          size = (uint32_t)override_len;
        else
          size = (uint32_t)f->len;
      }
      if (write_u32(c->fd, XT_SIZE) != 0 || write_u32(c->fd, size) != 0)
      {
        set_error(r, "write SIZE failed");
        return -1;
      }
      return 0;
    }

    case XT_MTIM:
    {
      uint32_t fid;
      xfile *f;
      uint32_t mtime = 0;
      if (read_u32(c, &fid) != 1)
      {
        set_error(r, "malformed MTIM");
        return -1;
      }
      f = find_file(s, fid);
      if (f && !(override_path && override_data && f->path &&
                 strcmp(f->path, override_path) == 0))
        mtime = f->mtime;
      if (write_u32(c->fd, XT_MTIM) != 0 || write_u32(c->fd, mtime) != 0)
      {
        set_error(r, "write MTIM failed");
        return -1;
      }
      return 0;
    }

    case XT_SEEN:
    {
      uint32_t fid, pos;
      if (read_u32(c, &fid) != 1 || read_u32(c, &pos) != 1)
      {
        set_error(r, "malformed SEEN");
        return -1;
      }
      (void)fid;
      (void)pos;
      return 0;
    }

    case XT_GPIC:
    {
      char path[XPATHBUF];
      uint32_t typ, page;
      if (read_zstr(c, path, sizeof(path)) != 0 ||
          read_u32(c, &typ) != 1 || read_u32(c, &page) != 1)
      {
        set_error(r, "malformed GPIC");
        return -1;
      }
      (void)typ;
      (void)page;
      if (write_u32(c->fd, XT_PASS) != 0)
      {
        set_error(r, "write GPIC PASS failed");
        return -1;
      }
      return 0;
    }

    case XT_SPIC:
    {
      char path[XPATHBUF];
      uint32_t typ, page, v;
      int i;
      if (read_zstr(c, path, sizeof(path)) != 0 ||
          read_u32(c, &typ) != 1 || read_u32(c, &page) != 1)
      {
        set_error(r, "malformed SPIC");
        return -1;
      }
      (void)typ;
      (void)page;
      for (i = 0; i < 4; i++)
        if (read_u32(c, &v) != 1)
        {
          set_error(r, "malformed SPIC bounds");
          return -1;
        }
      if (write_u32(c->fd, XT_DONE) != 0)
      {
        set_error(r, "write SPIC DONE failed");
        return -1;
      }
      return 0;
    }

    case XT_CHLD:
      set_error(r, "unexpected CHLD from engine");
      return -1;

    default:
      set_error(r, "unknown engine query tag");
      return -1;
  }
}

/* Wait for readability on the child channel, or on both channels.
   Returns 1 when the child channel is readable, 2 when only the parent
   channel is readable, 0 on timeout and -1 on error. */
static int select_child_parent(int child_fd, int parent_fd, long timeout_us)
{
  fd_set rfds;
  struct timeval tv, *tvp = NULL;
  int maxfd, r;

  FD_ZERO(&rfds);
  FD_SET(child_fd, &rfds);
  maxfd = child_fd;
  if (parent_fd >= 0)
  {
    FD_SET(parent_fd, &rfds);
    if (parent_fd > maxfd) maxfd = parent_fd;
  }
  if (timeout_us >= 0)
  {
    tv.tv_sec = timeout_us / 1000000L;
    tv.tv_usec = (int)(timeout_us % 1000000L);
    tvp = &tv;
  }
  r = select(maxfd + 1, &rfds, NULL, NULL, tvp);
  if (r < 0 && errno == EINTR && timeout_us < 0)
    r = select(maxfd + 1, &rfds, NULL, NULL, tvp);
  if (r < 0) return -1;
  if (r == 0) return 0;
  if (FD_ISSET(child_fd, &rfds)) return 1;
  if (parent_fd >= 0 && FD_ISSET(parent_fd, &rfds)) return 2;
  return 0;
}

/* Once the child exits, the parent resumes its own paused root read and
   replays that query on the parent channel.  Consuming it here gives
   immediate completion notification for the next warm compile. */
static int consume_parent_resume(aqx_compiler *comp, aqx_compile_result *r)
{
  xchannel pc;
  uint32_t tag, time, fid, pos, len;

  pc.fd = comp->parent_fd;
  pc.passed_fd = -1;
  if (read_u32(&pc, &tag) != 1 || read_u32(&pc, &time) != 1)
  {
    set_error(r, "parent did not resume after child exit");
    return -1;
  }
  (void)time;
  if (tag != XT_READ || read_u32(&pc, &fid) != 1 ||
      read_u32(&pc, &pos) != 1 || read_u32(&pc, &len) != 1)
  {
    set_error(r, "unexpected parent query after child exit");
    return -1;
  }
  (void)len;
  if (comp->barrier_mode)
  {
    if (fid != comp->barrier_fid || pos != 0)
    {
      set_error(r, "unexpected parent barrier query");
      return -1;
    }
  }
  else if (fid != comp->root_fid || pos != (uint32_t)comp->snap_prefix_len)
  {
    set_error(r, "unexpected parent snapshot query");
    return -1;
  }
  comp->have_parent_read = 1;
  return 0;
}

/* Serve a child engine until it closes its channel or the parent resumes. */
static int serve_child(xchannel *c, xsession *s, aqx_compile_result *r,
                       aqx_compiler *comp,
                       const char *override_path,
                       const unsigned char *override_data,
                       size_t override_len)
{
  int parent_resume = 0;
  for (;;)
  {
    uint32_t tag, time;
    int rc;
    double tw, th;

    if (comp)
    {
      int w;
      if (parent_resume)
      {
        w = select_child_parent(c->fd, -1, 0);
        if (w < 0) { set_error(r, "select child channel failed"); return 0; }
        if (w != 1) return 1;
      }
      else
      {
        w = select_child_parent(c->fd, comp->parent_fd, -1);
        if (w < 0) { set_error(r, "select engine channels failed"); return 0; }
        if (w == 2)
        {
          if (consume_parent_resume(comp, r) != 0) return 0;
          parent_resume = 1;
          w = select_child_parent(c->fd, -1, 0);
          if (w < 0) { set_error(r, "select child channel failed"); return 0; }
          if (w != 1) return 1;
        }
      }
    }

    tw = aqx_prof_now();
    rc = read_u32(c, &tag);
    if (rc == 0) return 1;
    if (rc < 0) { set_error(r, "read engine tag failed"); return 0; }
    if (read_u32(c, &time) != 1)
    {
      set_error(r, "read engine time failed");
      return 0;
    }
    (void)time;
    aqx_prof_wait += aqx_prof_now() - tw;
    if (aqx_prof_on)
    {
      if (aqx_prof_timeline)
        fprintf(stderr, "QX %.3f %c%c%c%c\n", aqx_prof_now() - aqx_prof_serve_t0,
                (int)(tag & 255), (int)((tag >> 8) & 255),
                (int)((tag >> 16) & 255), (int)((tag >> 24) & 255));
      aqx_prof_queries++;
      if (tag == XT_READ) { aqx_prof_reads++; aqx_prof_tags[0]++; }
      else if (tag == XT_OPRD) aqx_prof_tags[1]++;
      else if (tag == XT_OPWR) aqx_prof_tags[2]++;
      else if (tag == XT_APND) { aqx_prof_apnds++; aqx_prof_tags[3]++; }
      else if (tag == XT_CLOS) aqx_prof_tags[4]++;
      else if (tag == XT_SIZE) aqx_prof_tags[5]++;
      else if (tag == XT_MTIM) aqx_prof_tags[6]++;
      else if (tag == XT_SEEN) aqx_prof_tags[7]++;
      else if (tag == XT_GPIC) aqx_prof_tags[8]++;
      else if (tag == XT_SPIC) aqx_prof_tags[9]++;
      else aqx_prof_tags[10]++;
    }
    th = aqx_prof_now();
    if (handle_query(c, s, r, tag, override_path, override_data,
                     override_len) != 0)
      return 0;
    aqx_prof_handle += aqx_prof_now() - th;
  }
}

static unsigned char *read_disk_bytes(const char *path, size_t *out_len)
{
  FILE *fp = fopen(path, "rb");
  long sz;
  unsigned char *buf;

  *out_len = 0;
  if (!fp) return NULL;
  if (fseek(fp, 0, SEEK_END) != 0) { fclose(fp); return NULL; }
  sz = ftell(fp);
  if (sz < 0) { fclose(fp); return NULL; }
  rewind(fp);
  buf = (unsigned char *)malloc((size_t)sz + 1);
  if (!buf) { fclose(fp); return NULL; }
  if (sz > 0 && fread(buf, 1, (size_t)sz, fp) != (size_t)sz)
  {
    free(buf);
    fclose(fp);
    return NULL;
  }
  fclose(fp);
  *out_len = (size_t)sz;
  return buf;
}

static void merge_written_file(xsession *dst, const xwritten *src)
{
  xwritten *w = find_written(dst, src->path);
  unsigned char *copy = NULL;

  if (src->len > 0)
  {
    copy = (unsigned char *)malloc(src->len);
    if (!copy) return;
    memcpy(copy, src->data, src->len);
  }
  if (w)
  {
    if (w->data) free(w->data);
    w->data = copy;
    w->len = src->len;
    return;
  }
  if (dst->nwritten >= XMAX_FILES)
  {
    if (copy) free(copy);
    return;
  }
  w = &dst->written[dst->nwritten];
  w->path = xstrdup(src->path);
  if (!w->path)
  {
    if (copy) free(copy);
    return;
  }
  w->data = copy;
  w->len = src->len;
  dst->nwritten++;
}

/* Keep auxiliary files written by a child (aux/toc/bbl/...) in the base
   session so the next refresh can read them.  The XDV is captured in the
   result directly and is not a persistent input. */
static void merge_written(xsession *dst, xsession *src)
{
  int i;
  for (i = 0; i < src->nwritten; i++)
  {
    if (has_suffix(src->written[i].path, ".xdv")) continue;
    merge_written_file(dst, &src->written[i]);
  }
}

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

/* Count source line terminators before split so error line numbers inside
   the synthetic barrier file still match the editor document. */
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

/* Root stream seen while building the snapshot: the real preamble, a small
   prelude, \begin{document}, then a synthetic input that makes TeX finish all
   backend/font setup and request the document body.  The prelude arranges for
   the parent to skip the aux read (label values must be fresh per compile)
   and leaves a refresh command for each child to run before the body. */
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
  unsigned char *head = (unsigned char *)malloc(total);
  size_t p = 0;
  if (!head) return NULL;
  if (mark_start > 0)
  {
    memcpy(head, root, mark_start);
    p = mark_start;
  }
  memcpy(head + p, barrier_prelude, plen);
  p += plen;
  if (mark_end > mark_start)
  {
    memcpy(head + p, root + mark_start, mark_end - mark_start);
    p += mark_end - mark_start;
  }
  memcpy(head + p, cmd, clen);
  *out_len = total;
  return head;
}

/* Fresh document body served as the barrier input.  The refresh command sits
   on line 1 and the remaining padding newlines keep every original source
   line at its original line number. */
static unsigned char *build_barrier_body(const unsigned char *root,
                                         size_t root_len, size_t split,
                                         int have_aux, size_t *out_len)
{
  static const char refresh[] = "\\aqxRefreshAux{}";
  size_t rlen = have_aux ? sizeof(refresh) - 1 : 0;
  size_t pad = count_source_lines(root, split);
  size_t rest = root_len - split;
  size_t total = rlen + pad + rest;
  unsigned char *body = (unsigned char *)malloc(total ? total : 1);
  size_t p = 0;
  if (!body) return NULL;
  if (have_aux)
  {
    memcpy(body + p, refresh, rlen);
    p += rlen;
  }
  if (pad > 0)
  {
    memset(body + p, '\n', pad);
    p += pad;
  }
  if (rest > 0)
  {
    memcpy(body + p, root + split, rest);
    p += rest;
  }
  *out_len = p;
  return body;
}

static int is_root_aux_path(aqx_compiler *c, const char *path);

/* Whether a previous child already wrote the root .aux into the base
   session.  If so, the child can read it with the primitive input directly,
   skipping the extra existence-probe round-trips of \@input. */
static int written_has_root_aux(aqx_compiler *c)
{
  int i;
  if (!c) return 0;
  for (i = 0; i < c->base.nwritten; i++)
    if (is_root_aux_path(c, c->base.written[i].path)) return 1;
  return 0;
}

/* Basename of the root document's auxiliary file (\jobname.aux). */
static int is_root_aux_path(aqx_compiler *c, const char *path)
{
  const char *base, *dot, *p;
  char aux[512];
  size_t n;
  if (!c || !c->doc_path || !path) return 0;
  base = strrchr(c->doc_path, '/');
  base = base ? base + 1 : c->doc_path;
  dot = strrchr(base, '.');
  n = dot ? (size_t)(dot - base) : strlen(base);
  if (n == 0 || n + 5 > sizeof(aux)) return 0;
  memcpy(aux, base, n);
  memcpy(aux + n, ".aux", 5);
  p = strrchr(path, '/');
  p = p ? p + 1 : path;
  return strcmp(p, aux) == 0;
}

/* Drive the engine through the preamble and stop the parent at the
   synthetic barrier file read.  In barrier mode the root stream ends after
   the injected \input; the body is served fresh as that input file to every
   child.  The barrier read is left pending for the usual FORK exchange. */
static int warm_snapshot(aqx_compiler *c, const unsigned char *root,
                         size_t root_len, size_t split,
                         const unsigned char *head, size_t head_len,
                         int use_barrier,
                         const char *override_path,
                         const unsigned char *override_data,
                         size_t override_len,
                         aqx_compile_result *r)
{
  xchannel pc;
  pc.fd = c->parent_fd;
  pc.passed_fd = -1;

  for (;;)
  {
    uint32_t tag, time;
    int rc = read_u32(&pc, &tag);
    if (rc == 0) { set_error(r, "engine closed before snapshot read"); return -1; }
    if (rc < 0) { set_error(r, "read engine tag failed"); return -1; }
    if (read_u32(&pc, &time) != 1)
    {
      set_error(r, "read engine time failed");
      return -1;
    }
    (void)time;

    if (tag == XT_OPRD)
    {
      uint32_t fid, kind;
      char path[XPATHBUF];
      if (read_u32(&pc, &fid) != 1 ||
          read_zstr(&pc, path, sizeof(path)) != 0 ||
          read_u32(&pc, &kind) != 1)
      {
        set_error(r, "malformed OPRD");
        return -1;
      }
      if (use_barrier && strstr(path, "aqx-snapshot-barrier") != NULL)
      {
        size_t plen = strlen(path);
        if (write_u32(pc.fd, XT_OPEN) != 0 ||
            write_u32(pc.fd, (uint32_t)plen) != 0 ||
            write_full(pc.fd, path, plen) != 0)
        {
          set_error(r, "write barrier OPEN failed");
          return -1;
        }
        c->barrier_fid = fid;
        continue;
      }
      if (use_barrier && is_root_aux_path(c, path))
      {
        /* The parent's document-start aux read must not bake old labels
           into the forked memory image.  Serve an empty file once; each
           child refreshes real labels from the persisted aux. */
        size_t plen = strlen(path);
        if (!alloc_file(&c->base, fid, path, 0))
        {
          set_error(r, "out of memory allocating empty aux");
          return -1;
        }
        if (write_u32(pc.fd, XT_OPEN) != 0 ||
            write_u32(pc.fd, (uint32_t)plen) != 0 ||
            write_full(pc.fd, path, plen) != 0)
        {
          set_error(r, "write empty aux OPEN failed");
          return -1;
        }
        continue;
      }
      if (handle_oprd_fields(&pc, &c->base, r, fid, path, kind,
                             override_path, override_data, override_len) != 0)
        return -1;
      continue;
    }

    if (tag == XT_READ)
    {
      uint32_t fid, pos, len;
      xfile *f;
      if (read_u32(&pc, &fid) != 1 || read_u32(&pc, &pos) != 1 ||
          read_u32(&pc, &len) != 1)
      {
        set_error(r, "malformed READ");
        return -1;
      }
      if (use_barrier)
      {
        if (c->barrier_fid && fid == c->barrier_fid)
        {
          c->have_parent_read = 1;
          c->barrier_mode = 1;
          c->snap_prefix = (unsigned char *)malloc(split ? split : 1);
          if (!c->snap_prefix)
          {
            set_error(r, "out of memory storing snapshot prefix");
            return -1;
          }
          if (split > 0) memcpy(c->snap_prefix, root, split);
          c->snap_prefix_len = split;
          return 0;
        }
        f = find_file(&c->base, fid);
        if (f && f->path && c->doc_path &&
            strcmp(f->path, c->doc_path) == 0)
        {
          if (serve_prefix_read(&pc, head, head_len, head_len,
                                pos, len) != 0)
          {
            set_error(r, "write READ answer failed");
            return -1;
          }
          continue;
        }
        if (answer_read(&pc, &c->base, r, fid, pos, len, override_path,
                        override_data, override_len) != 0)
          return -1;
        continue;
      }
      f = find_file(&c->base, fid);
      if (f && f->path && c->doc_path &&
          strcmp(f->path, c->doc_path) == 0)
      {
        if (pos < split)
        {
          if (serve_prefix_read(&pc, root, root_len, split, pos, len) != 0)
          {
            set_error(r, "write READ answer failed");
            return -1;
          }
          continue;
        }
        if (pos != split)
        {
          set_error(r, "unexpected root read position before snapshot");
          return -1;
        }
        c->root_fid = fid;
        c->have_parent_read = 1;
        c->snap_prefix = (unsigned char *)malloc(split ? split : 1);
        if (!c->snap_prefix)
        {
          set_error(r, "out of memory storing snapshot prefix");
          return -1;
        }
        if (split > 0) memcpy(c->snap_prefix, root, split);
        c->snap_prefix_len = split;
        return 0;
      }
      if (answer_read(&pc, &c->base, r, fid, pos, len, override_path,
                      override_data, override_len) != 0)
        return -1;
      continue;
    }

    if (handle_query(&pc, &c->base, r, tag, override_path, override_data,
                     override_len) != 0)
      return -1;
  }
}

/* Answer the pending root read with FORK and collect the child's channel. */
static int parent_fork_child(aqx_compiler *c, int *child_fd, pid_t *child_pid,
                             aqx_compile_result *r)
{
  xchannel pc;
  pc.fd = c->parent_fd;
  pc.passed_fd = -1;

  if (!c->have_parent_read)
  {
    /* Previous child ended through EOF before we consumed the parent's
       replayed root-read query; collect it now. */
    if (consume_parent_resume(c, r) != 0) return -1;
  }
  c->have_parent_read = 0;

  if (write_u32(c->parent_fd, XT_FORK) != 0)
  {
    set_error(r, "write FORK failed");
    return -1;
  }

  for (;;)
  {
    uint32_t tag, time;
    int rc = read_u32(&pc, &tag);
    if (rc == 0) { set_error(r, "engine closed while forking"); return -1; }
    if (rc < 0) { set_error(r, "read engine tag failed"); return -1; }
    if (read_u32(&pc, &time) != 1)
    {
      set_error(r, "read engine time failed");
      return -1;
    }
    (void)time;

    if (tag == XT_CHLD)
    {
      uint32_t pid;
      if (read_u32(&pc, &pid) != 1)
      {
        set_error(r, "malformed CHLD");
        return -1;
      }
      if (pc.passed_fd < 0)
      {
        set_error(r, "CHLD did not pass a channel");
        return -1;
      }
      *child_fd = pc.passed_fd;
      *child_pid = (pid_t)pid;
      set_nosigpipe(*child_fd);
      if (write_u32(c->parent_fd, XT_DONE) != 0)
      {
        set_error(r, "write CHLD DONE failed");
        return -1;
      }
      return 0;
    }

    if (handle_query(&pc, &c->base, r, tag, c->override_path, NULL, 0) != 0)
      return -1;
  }
}

/* ---------------------------- engine process ---------------------------- */

static pid_t spawn_engine(const char *engine_path, const char *doc_path,
                          const char *texmf_root, int *fd_out)
{
  int sv[2];
  pid_t child;

  if (socketpair(PF_UNIX, SOCK_STREAM, 0, sv) != 0)
    return -1;
  set_nosigpipe(sv[0]);
  set_nosigpipe(sv[1]);
  setup_child_env(texmf_root);

  child = fork();
  if (child < 0)
  {
    close(sv[0]);
    close(sv[1]);
    return -1;
  }

  if (child == 0)
  {
    char fdstr[32];
    char *args[6];
    close(sv[0]);
    sprintf(fdstr, "%d", sv[1]);
    setenv("TEXPRESSO_FD", fdstr, 1);
    args[0] = (char *)engine_path;
    args[1] = "-texlive";
    args[2] = "-texpresso";
    args[3] = (char *)doc_path;
    args[4] = NULL;
    execvp(engine_path, args);
    _exit(127);
  }

  close(sv[1]);
  /* The engine is CPU-bound; keep the interactive UI responsive on a single
     CPU by running the persistent engine at a lower scheduling priority. */
  setpriority(PRIO_PROCESS, child, 10);
  *fd_out = sv[0];
  return child;
}

static void kill_and_reap(pid_t pid)
{
  int status;
  if (pid <= 0) return;
  kill(pid, SIGTERM);
  while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
}

aqx_compiler *aqx_compiler_open(const char *engine_path, const char *doc_path,
                                const char *override_path,
                                const char *texmf_root)
{
  aqx_compiler *c;
  char banner[12];
  xchannel handshake;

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
  c->parent_fd = -1;
  c->engine_path = xstrdup(engine_path);
  c->doc_path = absolute_path(doc_path);
  c->doc_dir = NULL;
  c->override_path = override_path ? absolute_path(override_path) : NULL;
  c->texmf_root = texmf_root ? xstrdup(texmf_root) : NULL;
  session_init(&c->base);
  if (c->doc_path)
  {
    const char *slash = strrchr(c->doc_path, '/');
    if (slash)
    {
      size_t n = (size_t)(slash - c->doc_path);
      if (n == 0) n = 1;
      c->doc_dir = (char *)malloc(n + 1);
      if (c->doc_dir)
      {
        memcpy(c->doc_dir, c->doc_path, n);
        c->doc_dir[n] = '\0';
      }
    }
    else
    {
      c->doc_dir = xstrdup(".");
    }
  }
  if (!c->engine_path || !c->doc_path || !c->doc_dir ||
      (override_path && !c->override_path) ||
      (texmf_root && !c->texmf_root))
  {
    strcpy(aqx_last_open_error, "out of memory resolving paths");
    aqx_compiler_close(c);
    return NULL;
  }
  c->base.base_dir = c->doc_dir;

  c->parent_pid = spawn_engine(c->engine_path, c->doc_path,
                               c->texmf_root, &c->parent_fd);
  if (c->parent_pid < 0 || c->parent_fd < 0)
  {
    strcpy(aqx_last_open_error, "could not start engine");
    aqx_compiler_close(c);
    return NULL;
  }
  aqx_starting_pid = c->parent_pid;

  handshake.fd = c->parent_fd;
  handshake.passed_fd = -1;
  if (write_full(c->parent_fd, "TEXPRESSOS01", 12) != 0 ||
      read_full(&handshake, banner, 12) != 1 ||
      memcmp(banner, "TEXPRESSOC01", 12) != 0)
  {
    strcpy(aqx_last_open_error, "engine protocol handshake failed");
    aqx_starting_pid = 0;
    aqx_compiler_close(c);
    return NULL;
  }
  aqx_starting_pid = 0;

  return c;
}

int aqx_compiler_compile(aqx_compiler *c,
                         const unsigned char *override_data,
                         size_t override_len,
                         aqx_compile_result *result)
{
  int child_fd = -1;
  pid_t child_pid = 0;
  xsession child;
  xchannel cc;
  int rc;
  unsigned char *owned = NULL;
  const unsigned char *root = NULL;
  size_t root_len = 0;
  size_t split = 0;
  size_t marker_start = 0;
  unsigned char *head = NULL;
  size_t head_len = 0;
  unsigned char *body = NULL;
  size_t body_len = 0;
  int use_barrier = 0;

  if (!c || !result) return -1;
  result_clear(result);
  if (c->broken)
  {
    set_error(result, "compile session is broken");
    return -1;
  }

  {
    double t0 = aqx_prof_now();
    {
      const char *pv = getenv("AQX_PROFILE");
      aqx_prof_on = pv != NULL && *pv != 0;
      aqx_prof_timeline = pv != NULL && strcmp(pv, "2") == 0;
    }
    if (aqx_prof_on)
    {
      aqx_prof_wait = aqx_prof_handle = aqx_prof_fork = aqx_prof_clone = 0;
      aqx_prof_serve = 0;
      aqx_prof_queries = aqx_prof_reads = aqx_prof_apnds = 0;
      aqx_prof_read_bytes = aqx_prof_apnd_bytes = 0;
      memset(aqx_prof_tags, 0, sizeof(aqx_prof_tags));
    }
    {
      int have_override = (override_data &&
                           c->override_path && c->doc_path &&
                           strcmp(c->override_path, c->doc_path) == 0);
      if (have_override)
      {
        root = override_data;
        root_len = override_len;
      }
      else
      {
        owned = read_disk_bytes(c->doc_path, &root_len);
        if (owned) root = owned;
        else { root = (const unsigned char *)""; root_len = 0; }
      }
      split = snapshot_split(root, root_len, &marker_start);
      use_barrier = split > 0;
      if (!c->warmed)
      {
        if (use_barrier)
        {
          head = build_barrier_head(root, marker_start, split, &head_len);
          if (!head)
          {
            set_error(result, "out of memory building snapshot barrier");
            if (owned) free(owned);
            return -1;
          }
        }
        if (warm_snapshot(c, root, root_len, split, head, head_len,
                          use_barrier, c->override_path,
                          override_data, override_len, result) != 0)
        {
          if (head) free(head);
          if (owned) free(owned);
          c->broken = 1;
          return -1;
        }
        if (head) { free(head); head = NULL; }
        c->warmed = 1;
      }
      else if (split != c->snap_prefix_len ||
               (split > 0 &&
                memcmp(root, c->snap_prefix, split) != 0))
      {
        set_error(result, "preamble changed; rebuilding snapshot");
        if (owned) free(owned);
        return -1;
      }
      if (use_barrier)
      {
        body = build_barrier_body(root, root_len, split,
                                  written_has_root_aux(c), &body_len);
        if (!body)
        {
          set_error(result, "out of memory building document body");
          if (owned) free(owned);
          c->broken = 1;
          return -1;
        }
      }
      if (owned) { free(owned); owned = NULL; }
    }
    if (parent_fork_child(c, &child_fd, &child_pid, result) != 0)
    {
      if (body) { free(body); body = NULL; }
      c->broken = 1;
      return -1;
    }
    aqx_active_child_pid = child_pid;
    aqx_prof_fork = aqx_prof_now() - t0;
  }

  {
    double t1 = aqx_prof_now();
    if (session_clone(&child, &c->base) != 0)
    {
      set_error(result, "out of memory cloning engine state");
      if (body) free(body);
      close(child_fd);
      kill_and_reap(child_pid);
      c->broken = 1;
      return -1;
    }
    aqx_prof_clone = aqx_prof_now() - t1;
  }

  if (use_barrier)
  {
    child.barrier_active = 1;
    child.barrier_fid = c->barrier_fid;
    child.barrier_data = body;
    child.barrier_len = body_len;
  }

  cc.fd = child_fd;
  cc.passed_fd = -1;
  {
    double t2 = aqx_prof_now();
    aqx_prof_serve_t0 = t2;
    rc = serve_child(&cc, &child, result, c, c->override_path,
                     override_data, override_len);
    aqx_active_child_pid = 0;
    aqx_prof_serve = aqx_prof_now() - t2;
    if (aqx_prof_timeline)
      fprintf(stderr, "QX %.3f EOF\n", aqx_prof_now() - aqx_prof_serve_t0);
    close(child_fd);
    if (aqx_prof_on)
      fprintf(stderr,
              "AQX_PROFILE fork=%.3f clone=%.3f serve=%.3f "
              "wait=%.3f handle=%.3f\n"
              "  queries=%ld reads=%ld(%lluB) apnds=%ld(%lluB) "
              "tags[r=%ld rd=%ld wr=%ld ap=%ld cl=%ld sz=%ld mt=%ld se=%ld gp=%ld sp=%ld o=%ld]\n",
              aqx_prof_fork, aqx_prof_clone, aqx_prof_serve,
              aqx_prof_wait, aqx_prof_handle,
              aqx_prof_queries, aqx_prof_reads, aqx_prof_read_bytes,
              aqx_prof_apnds, aqx_prof_apnd_bytes,
              aqx_prof_tags[0], aqx_prof_tags[1], aqx_prof_tags[2],
              aqx_prof_tags[3], aqx_prof_tags[4], aqx_prof_tags[5],
              aqx_prof_tags[6], aqx_prof_tags[7], aqx_prof_tags[8],
              aqx_prof_tags[9], aqx_prof_tags[10]);
  }
  if (body) { free(body); body = NULL; }

  if (rc == 1)
    merge_written(&c->base, &child);

  if (child.stdout_data)
  {
    if (reserve(&child.stdout_data, &child.stdout_cap,
                child.stdout_len + 1) == 0)
    {
      child.stdout_data[child.stdout_len] = 0;
      result->log = (char *)child.stdout_data;
      result->log_len = child.stdout_len;
      child.stdout_data = NULL;
      child.stdout_len = child.stdout_cap = 0;
    }
    else
    {
      free(child.stdout_data);
      child.stdout_data = NULL;
    }
  }
  if (!result->log)
  {
    result->log = xstrdup("");
    result->log_len = 0;
  }

  if (rc == 1)
  {
    result->exit_code = (result->xdv && result->xdv_len > 0) ? 0 : 1;
    result->ok = (result->xdv && result->xdv_len > 0) ? 1 : 0;
  }
  else
  {
    result->exit_code = -1;
    c->broken = 1;
  }

  session_free(&child);
  if (rc != 1)
    return -1;
  return 0;
}

void aqx_compiler_close(aqx_compiler *c)
{
  if (!c) return;
  if (c->parent_fd >= 0) close(c->parent_fd);
  c->parent_fd = -1;
  if (c->parent_pid > 0) kill_and_reap(c->parent_pid);
  c->parent_pid = 0;
  session_free(&c->base);
  if (c->snap_prefix) free(c->snap_prefix);
  if (c->engine_path) free(c->engine_path);
  if (c->doc_path) free(c->doc_path);
  if (c->doc_dir) free(c->doc_dir);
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

    /* A broken protocol session is discarded and retried once from scratch. */
    cache_close();
    aqx_compile_result_free(result);
    if (attempt == 1) break;
  }
  set_error(result, "compile session failed");
  return -1;
}

void aqx_compile_shutdown(void)
{
  pid_t pid = aqx_starting_pid;
  if (pid > 0)
  {
    kill(pid, SIGKILL);
    aqx_starting_pid = 0;
  }
  pid = aqx_active_child_pid;
  if (pid > 0)
  {
    kill(pid, SIGKILL);
    aqx_active_child_pid = 0;
  }
  cache_close();
}
