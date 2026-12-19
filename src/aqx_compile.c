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

#define XMAX_FILES 64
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
  char *override_path;
  char *texmf_root;
  xsession base;
  uint32_t root_fid;
  int have_parent_read;
  int broken;
};

static char aqx_last_open_error[512];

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
  return 0;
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

  fp = fopen(path, "rb");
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
  if (stat(path, &st) == 0) f->mtime = (uint32_t)st.st_mtime;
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
  if (write_u32(c->fd, XT_READ) != 0 ||
      write_u32(c->fd, (uint32_t)avail) != 0 ||
      (avail > 0 && write_full(c->fd, data + pos, avail) != 0))
  {
    return -1;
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
      xfile *f;
      if (read_u32(c, &fid) != 1 ||
          read_zstr(c, path, sizeof(path)) != 0 ||
          read_u32(c, &kind) != 1)
      {
        set_error(r, "malformed OPRD");
        return -1;
      }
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
      if (serve_read(c, s, fid, pos, len, override_path, override_data,
                     override_len) != 0)
      {
        set_error(r, "write READ answer failed");
        return -1;
      }
      return 0;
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

/* Serve a child engine until it closes its channel. */
static int serve_child(xchannel *c, xsession *s, aqx_compile_result *r,
                       const char *override_path,
                       const unsigned char *override_data,
                       size_t override_len)
{
  for (;;)
  {
    uint32_t tag, time;
    int rc = read_u32(c, &tag);
    if (rc == 0) return 1;
    if (rc < 0) { set_error(r, "read engine tag failed"); return 0; }
    if (read_u32(c, &time) != 1)
    {
      set_error(r, "read engine time failed");
      return 0;
    }
    (void)time;
    if (handle_query(c, s, r, tag, override_path, override_data,
                     override_len) != 0)
      return 0;
  }
}

/* Wait for the parent to reach the first read of the root document.
   Earlier requests are served normally.  The root read is left pending. */
static int parent_wait_root(aqx_compiler *c, aqx_compile_result *r)
{
  xchannel pc;
  pc.fd = c->parent_fd;
  pc.passed_fd = -1;

  for (;;)
  {
    uint32_t tag, time;
    int rc = read_u32(&pc, &tag);
    if (rc == 0) { set_error(r, "engine closed before root document"); return -1; }
    if (rc < 0) { set_error(r, "read engine tag failed"); return -1; }
    if (read_u32(&pc, &time) != 1)
    {
      set_error(r, "read engine time failed");
      return -1;
    }
    (void)time;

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
      f = find_file(&c->base, fid);
      if (f && f->path && pos == 0 && c->doc_path &&
          strcmp(f->path, c->doc_path) == 0)
      {
        c->root_fid = fid;
        c->have_parent_read = 1;
        return 0;
      }
      if (serve_read(&pc, &c->base, fid, pos, len, c->override_path,
                     NULL, 0) != 0)
      {
        set_error(r, "write READ answer failed");
        return -1;
      }
      continue;
    }

    if (handle_query(&pc, &c->base, r, tag, c->override_path, NULL, 0) != 0)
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
    if (parent_wait_root(c, r) != 0) return -1;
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
  aqx_compile_result r;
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
  c->override_path = override_path ? absolute_path(override_path) : NULL;
  c->texmf_root = texmf_root ? xstrdup(texmf_root) : NULL;
  session_init(&c->base);
  if (!c->engine_path || !c->doc_path || (override_path && !c->override_path) ||
      (texmf_root && !c->texmf_root))
  {
    strcpy(aqx_last_open_error, "out of memory resolving paths");
    aqx_compiler_close(c);
    return NULL;
  }

  c->parent_pid = spawn_engine(c->engine_path, c->doc_path,
                               c->texmf_root, &c->parent_fd);
  if (c->parent_pid < 0 || c->parent_fd < 0)
  {
    strcpy(aqx_last_open_error, "could not start engine");
    aqx_compiler_close(c);
    return NULL;
  }

  handshake.fd = c->parent_fd;
  handshake.passed_fd = -1;
  if (write_full(c->parent_fd, "TEXPRESSOS01", 12) != 0 ||
      read_full(&handshake, banner, 12) != 1 ||
      memcmp(banner, "TEXPRESSOC01", 12) != 0)
  {
    strcpy(aqx_last_open_error, "engine protocol handshake failed");
    aqx_compiler_close(c);
    return NULL;
  }

  result_clear(&r);
  if (parent_wait_root(c, &r) != 0)
  {
    if (r.error)
    {
      strncpy(aqx_last_open_error, r.error, sizeof(aqx_last_open_error) - 1);
      aqx_last_open_error[sizeof(aqx_last_open_error) - 1] = 0;
    }
    else
    {
      strcpy(aqx_last_open_error, "could not reach root document read");
    }
    aqx_compile_result_free(&r);
    aqx_compiler_close(c);
    return NULL;
  }
  aqx_compile_result_free(&r);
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

  if (!c || !result) return -1;
  result_clear(result);
  if (c->broken)
  {
    set_error(result, "compile session is broken");
    return -1;
  }

  if (parent_fork_child(c, &child_fd, &child_pid, result) != 0)
  {
    c->broken = 1;
    return -1;
  }

  if (session_clone(&child, &c->base) != 0)
  {
    set_error(result, "out of memory cloning engine state");
    close(child_fd);
    kill_and_reap(child_pid);
    c->broken = 1;
    return -1;
  }

  cc.fd = child_fd;
  cc.passed_fd = -1;
  rc = serve_child(&cc, &child, result, c->override_path,
                   override_data, override_len);
  close(child_fd);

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
  if (c->engine_path) free(c->engine_path);
  if (c->doc_path) free(c->doc_path);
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
  cache_close();
}
