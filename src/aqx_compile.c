/*
 * aqx_compile.c -- headless compile through the TeXpresso engine protocol.
 *
 * This is a compact server for the `-texpresso` engine mode (the same
 * protocol the TeXpresso frontend drives).  Instead of the full TeXpresso
 * VFS, it serves local files on demand, accepts the in-memory source
 * override, and collects output files in memory.  The resulting XDV bytes
 * are handed to the native CoreGraphics renderer (src/aqx_xdv.c).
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

static char *xstrdup(const char *s)
{
  size_t n = strlen(s) + 1;
  char *p = (char *)malloc(n);
  if (p) memcpy(p, s, n);
  return p;
}

static void set_error(aqx_compile_result *r, const char *msg)
{
  if (!r->error)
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

/* Returns 1 on full read, 0 on clean EOF before any byte, -1 on error. */
static int read_full(int fd, void *buf, size_t len)
{
  size_t got = 0;
  char *p = (char *)buf;
  while (got < len)
  {
    ssize_t n = read(fd, p + got, len - got);
    if (n < 0)
    {
      if (errno == EINTR) continue;
      return -1;
    }
    if (n == 0) return got == 0 ? 0 : -1;
    got += (size_t)n;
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

static int read_u32(int fd, uint32_t *v)
{
  unsigned char b[4];
  int rc = read_full(fd, b, 4);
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

static int read_zstr(int fd, char *buf, size_t max)
{
  size_t n = 0;
  for (;;)
  {
    char c;
    if (read_full(fd, &c, 1) != 1) return -1;
    if (c == '\0') break;
    if (n + 1 >= max) return -1;
    buf[n++] = c;
  }
  buf[n] = '\0';
  return 0;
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

static int setup_child_env(const char *texmf_root)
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
  return 0;
}

/* The main protocol pump.  Returns 1 on clean EOF or protocol success. */
static int run_protocol(int fd, xsession *s, aqx_compile_result *r,
                        const char *override_path,
                        const unsigned char *override_data,
                        size_t override_len)
{
  uint32_t tag, time;

  for (;;)
  {
    int rc = read_u32(fd, &tag);
    if (rc == 0) return 1;
    if (rc < 0) { set_error(r, "read engine tag failed"); return 0; }
    if (read_u32(fd, &time) != 1)
    {
      set_error(r, "read engine time failed");
      return 0;
    }
    (void)time;

    switch (tag)
    {
      case XT_OPRD:
      {
        uint32_t fid, kind;
        char path[XPATHBUF];
        xfile *f;
        if (read_u32(fd, &fid) != 1 ||
            read_zstr(fd, path, sizeof(path)) != 0 ||
            read_u32(fd, &kind) != 1)
        {
          set_error(r, "malformed OPRD");
          return 0;
        }
        (void)kind;
        f = load_read_file(s, fid, path, override_path, override_data,
                           override_len);
        if (f)
        {
          size_t plen = strlen(path);
          if (write_u32(fd, XT_OPEN) != 0 ||
              write_u32(fd, (uint32_t)plen) != 0 ||
              write_full(fd, path, plen) != 0)
          {
            set_error(r, "write OPEN failed");
            return 0;
          }
          s->last_opened = f;
        }
        else
        {
          if (write_u32(fd, XT_PASS) != 0)
          {
            set_error(r, "write PASS failed");
            return 0;
          }
        }
        break;
      }

      case XT_OPWR:
      {
        uint32_t fid, kind;
        char path[XPATHBUF];
        xfile *f;
        size_t plen;
        if (read_u32(fd, &fid) != 1 ||
            read_zstr(fd, path, sizeof(path)) != 0 ||
            read_u32(fd, &kind) != 1)
        {
          set_error(r, "malformed OPWR");
          return 0;
        }
        (void)kind;
        f = alloc_file(s, fid, path, 1);
        if (!f)
        {
          set_error(r, "too many open engine files");
          return 0;
        }
        plen = strlen(path);
        if (write_u32(fd, XT_OPEN) != 0 ||
            write_u32(fd, (uint32_t)plen) != 0 ||
            write_full(fd, path, plen) != 0)
        {
          set_error(r, "write OPWR OPEN failed");
          return 0;
        }
        break;
      }

      case XT_READ:
      {
        uint32_t fid, pos, len;
        xfile *f;
        size_t avail = 0;
        if (read_u32(fd, &fid) != 1 || read_u32(fd, &pos) != 1 ||
            read_u32(fd, &len) != 1)
        {
          set_error(r, "malformed READ");
          return 0;
        }
        f = find_file(s, fid);
        if (f && pos <= f->len)
        {
          avail = f->len - pos;
          if (avail > len) avail = len;
        }
        if (write_u32(fd, XT_READ) != 0 ||
            write_u32(fd, (uint32_t)avail) != 0 ||
            (avail > 0 && write_full(fd, f->data + pos, avail) != 0))
        {
          set_error(r, "write READ answer failed");
          return 0;
        }
        break;
      }

      case XT_APND:
      {
        uint32_t fid, len;
        xfile *f;
        unsigned char *dst;
        size_t *dlen, *dcap;
        if (read_u32(fd, &fid) != 1 || read_u32(fd, &len) != 1)
        {
          set_error(r, "malformed APND");
          return 0;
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
            return 0;
          }
          dst = f->data;
          dlen = &f->len;
          dcap = &f->cap;
        }
        if (reserve(&dst, dcap, *dlen + len + 1) != 0)
        {
          set_error(r, "out of memory in APND");
          return 0;
        }
        if (fid == (uint32_t)-1) s->stdout_data = dst;
        else f->data = dst;
        if (len > 0 && read_full(fd, dst + *dlen, len) != 1)
        {
          set_error(r, "read APND data failed");
          return 0;
        }
        *dlen += len;
        if (write_u32(fd, XT_DONE) != 0)
        {
          set_error(r, "write APND DONE failed");
          return 0;
        }
        break;
      }

      case XT_CLOS:
      {
        uint32_t fid;
        xfile *f;
        if (read_u32(fd, &fid) != 1)
        {
          set_error(r, "malformed CLOS");
          return 0;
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
              return 0;
            }
            memcpy(copy, f->data, f->len);
            if (r->xdv) free(r->xdv);
            r->xdv = copy;
            r->xdv_len = f->len;
          }
          free_file(f);
        }
        if (write_u32(fd, XT_DONE) != 0)
        {
          set_error(r, "write CLOS DONE failed");
          return 0;
        }
        break;
      }

      case XT_SIZE:
      {
        uint32_t fid;
        xfile *f;
        if (read_u32(fd, &fid) != 1)
        {
          set_error(r, "malformed SIZE");
          return 0;
        }
        f = find_file(s, fid);
        if (write_u32(fd, XT_SIZE) != 0 ||
            write_u32(fd, (uint32_t)(f ? f->len : 0)) != 0)
        {
          set_error(r, "write SIZE failed");
          return 0;
        }
        break;
      }

      case XT_MTIM:
      {
        uint32_t fid;
        xfile *f;
        if (read_u32(fd, &fid) != 1)
        {
          set_error(r, "malformed MTIM");
          return 0;
        }
        f = find_file(s, fid);
        if (write_u32(fd, XT_MTIM) != 0 ||
            write_u32(fd, f ? f->mtime : 0) != 0)
        {
          set_error(r, "write MTIM failed");
          return 0;
        }
        break;
      }

      case XT_SEEN:
      {
        uint32_t fid, pos;
        if (read_u32(fd, &fid) != 1 || read_u32(fd, &pos) != 1)
        {
          set_error(r, "malformed SEEN");
          return 0;
        }
        break;
      }

      case XT_GPIC:
      {
        char path[XPATHBUF];
        uint32_t typ, page;
        if (read_zstr(fd, path, sizeof(path)) != 0 ||
            read_u32(fd, &typ) != 1 || read_u32(fd, &page) != 1)
        {
          set_error(r, "malformed GPIC");
          return 0;
        }
        if (write_u32(fd, XT_PASS) != 0)
        {
          set_error(r, "write GPIC PASS failed");
          return 0;
        }
        break;
      }

      case XT_SPIC:
      {
        char path[XPATHBUF];
        uint32_t typ, page, f;
        int i;
        if (read_zstr(fd, path, sizeof(path)) != 0 ||
            read_u32(fd, &typ) != 1 || read_u32(fd, &page) != 1)
        {
          set_error(r, "malformed SPIC");
          return 0;
        }
        for (i = 0; i < 4; i++)
          if (read_u32(fd, &f) != 1)
          {
            set_error(r, "malformed SPIC bounds");
            return 0;
          }
        if (write_u32(fd, XT_DONE) != 0)
        {
          set_error(r, "write SPIC DONE failed");
          return 0;
        }
        break;
      }

      case XT_CHLD:
        set_error(r, "unexpected CHLD from engine");
        return 0;

      default:
        set_error(r, "unknown engine query tag");
        return 0;
    }
  }
}

int aqx_compile(const char *engine_path, const char *doc_path,
                const char *override_path,
                const unsigned char *override_data, size_t override_len,
                const char *texmf_root, aqx_compile_result *result)
{
  int sv[2];
  pid_t child;
  int fd;
  int status, wait_rc;
  int protocol_ok;
  xsession s;
  char banner[12];
  char *use_override = NULL;
  char *doc_abs = NULL;
  const char *doc_arg = doc_path;
  int i;

  if (!result) return -1;
  result_clear(result);
  if (!engine_path || !*engine_path || !doc_path || !*doc_path)
  {
    set_error(result, "missing engine or document path");
    return -1;
  }

  /* The engine resolves relative names against its cwd; make the primary
     path absolute so the override path comparison is unambiguous. */
  if (doc_path[0] == '/')
  {
    doc_arg = doc_path;
  }
  else
  {
    char cwd[PATH_MAX];
    size_t n;
    if (!getcwd(cwd, sizeof(cwd)))
    {
      set_error(result, "cannot determine working directory");
      return -1;
    }
    n = strlen(cwd) + 1 + strlen(doc_path) + 1;
    doc_abs = (char *)malloc(n);
    if (!doc_abs)
    {
      set_error(result, "out of memory");
      return -1;
    }
    strcpy(doc_abs, cwd);
    strcat(doc_abs, "/");
    strcat(doc_abs, doc_path);
    doc_arg = doc_abs;
  }

  if (override_path && override_data)
  {
    if (override_path[0] == '/')
    {
      use_override = xstrdup(override_path);
    }
    else
    {
      char cwd[PATH_MAX];
      size_t n;
      if (!getcwd(cwd, sizeof(cwd)))
      {
        set_error(result, "cannot determine working directory");
        if (doc_abs) free(doc_abs);
        return -1;
      }
      n = strlen(cwd) + 1 + strlen(override_path) + 1;
      use_override = (char *)malloc(n);
      if (use_override)
      {
        strcpy(use_override, cwd);
        strcat(use_override, "/");
        strcat(use_override, override_path);
      }
    }
    if (!use_override)
    {
      set_error(result, "out of memory");
      if (doc_abs) free(doc_abs);
      return -1;
    }
  }

  memset(&s, 0, sizeof(s));
  setup_child_env(texmf_root);

  if (socketpair(PF_UNIX, SOCK_STREAM, 0, sv) != 0)
  {
    set_error(result, "socketpair failed");
    if (doc_abs) free(doc_abs);
    if (use_override) free(use_override);
    return -1;
  }
#ifdef SO_NOSIGPIPE
  {
    int one = 1;
    setsockopt(sv[0], SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    setsockopt(sv[1], SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
  }
#endif

  child = fork();
  if (child < 0)
  {
    set_error(result, "fork failed");
    close(sv[0]); close(sv[1]);
    if (doc_abs) free(doc_abs);
    if (use_override) free(use_override);
    return -1;
  }

  if (child == 0)
  {
    char fdstr[32];
    char *args[7];
    close(sv[0]);
    sprintf(fdstr, "%d", sv[1]);
    setenv("TEXPRESSO_FD", fdstr, 1);
    args[0] = (char *)engine_path;
    args[1] = "-texlive";
    args[2] = "-texpresso";
    args[3] = (char *)doc_arg;
    args[4] = NULL;
    execvp(engine_path, args);
    _exit(127);
  }

  close(sv[1]);
  fd = sv[0];

  if (write_full(fd, "TEXPRESSOS01", 12) != 0 ||
      read_full(fd, banner, 12) != 1 ||
      memcmp(banner, "TEXPRESSOC01", 12) != 0)
  {
    set_error(result, "engine protocol handshake failed");
    close(fd);
    kill(child, SIGTERM);
    while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
    if (doc_abs) free(doc_abs);
    if (use_override) free(use_override);
    for (i = 0; i < XMAX_FILES; i++) free_file(&s.files[i]);
    free_written(&s);
    if (s.stdout_data) free(s.stdout_data);
    return -1;
  }

  protocol_ok = run_protocol(fd, &s, result, use_override,
                             override_data, override_len);
  close(fd);
  if (!protocol_ok)
  {
    /* Unblock the engine if it is waiting on a reply. */
    kill(child, SIGTERM);
  }

  do
  {
    wait_rc = waitpid(child, &status, 0);
  } while (wait_rc < 0 && errno == EINTR);

  if (wait_rc < 0)
  {
    result->exit_code = -1;
    set_error(result, "waitpid failed");
  }
  else if (WIFEXITED(status))
  {
    result->exit_code = WEXITSTATUS(status);
  }
  else if (WIFSIGNALED(status))
  {
    result->exit_code = -WTERMSIG(status);
  }
  else
  {
    result->exit_code = -1;
  }

  if (protocol_ok && result->exit_code == 0 && result->xdv &&
      result->xdv_len > 0)
    result->ok = 1;

  if (s.stdout_data)
  {
    if (reserve(&s.stdout_data, &s.stdout_cap, s.stdout_len + 1) == 0)
    {
      s.stdout_data[s.stdout_len] = 0;
      result->log = (char *)s.stdout_data;
      result->log_len = s.stdout_len;
    }
    else
    {
      free(s.stdout_data);
    }
  }
  else
  {
    result->log = xstrdup("");
    result->log_len = 0;
  }

  for (i = 0; i < XMAX_FILES; i++) free_file(&s.files[i]);
  free_written(&s);
  if (doc_abs) free(doc_abs);
  if (use_override) free(use_override);
  return protocol_ok ? 0 : -1;
}
