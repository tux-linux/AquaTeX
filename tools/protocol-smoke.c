/*
 * Headless test client for the TeXpresso engine protocol (-texpresso).
 *
 * Spawns `texpresso-xetex -texlive -texpresso <file>` on a socketpair and
 * acts as a minimal server:
 *   - answers OPRD (read opens) with PASS so the engine resolves files itself
 *     through its local filesystem / TeX Live provider;
 *   - accepts OPWR (write opens), collects APND chunks in memory, and writes
 *     files into the output directory on CLOS;
 *   - captures stdout (fid -1) into protocol-stdout.txt;
 *   - answers GPIC with PASS, SPIC/SIZE/MTIM with empty/zero results.
 *
 * This exercises the same protocol code as the real frontend while needing
 * neither MuPDF nor SDL2. Build with Puma's GCC 3.3.6 (C89) or any C compiler.
 *
 * Usage: protocol-smoke <engine-binary> <tex-file> [output-dir]
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <errno.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <sys/stat.h>

#define FOURCC(a,b,c,d) \
  (((uint32_t)(d) << 24) | ((uint32_t)(c) << 16) | \
   ((uint32_t)(b) << 8) | (uint32_t)(a))

#define T_CLOS FOURCC('C','L','O','S')
#define T_DONE FOURCC('D','O','N','E')
#define T_FLSH FOURCC('F','L','S','H')
#define T_FORK FOURCC('F','O','R','K')
#define T_GPIC FOURCC('G','P','I','C')
#define T_OPRD FOURCC('O','P','R','D')
#define T_OPWR FOURCC('O','P','W','R')
#define T_OPEN FOURCC('O','P','E','N')
#define T_PASS FOURCC('P','A','S','S')
#define T_READ FOURCC('R','E','A','D')
#define T_SEEN FOURCC('S','E','E','N')
#define T_SIZE FOURCC('S','I','Z','E')
#define T_SPIC FOURCC('S','P','I','C')
#define T_APND FOURCC('A','P','N','D')
#define T_MTIM FOURCC('M','T','I','M')
#define T_CHLD FOURCC('C','H','L','D')

#define MAX_OUT 64
#define PATHBUF 4096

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
} outfile_t;

static outfile_t outs[MAX_OUT];
static unsigned char *stdout_data = NULL;
static size_t stdout_len = 0, stdout_cap = 0;
static const char *outdir = ".";

static void fail(const char *msg)
{
  fprintf(stderr, "protocol-smoke: %s\n", msg);
  exit(1);
}

/* Returns 1 on success, 0 on clean EOF before any byte, -1 on error. */
static int read_full(int fd, void *buf, size_t len)
{
  size_t got = 0;
  char *p = (char *)buf;
  while (got < len)
  {
    ssize_t n = read(fd, p + got, len - got);
    if (n < 0)
    {
      if (errno == EINTR)
        continue;
      return -1;
    }
    if (n == 0)
      return got == 0 ? 0 : -1;
    got += (size_t)n;
  }
  return 1;
}

static void write_full(int fd, const void *buf, size_t len)
{
  const char *p = (const char *)buf;
  while (len > 0)
  {
    ssize_t n = write(fd, p, len);
    if (n < 0)
    {
      if (errno == EINTR)
        continue;
      fail("write to engine failed");
    }
    if (n == 0)
      fail("short write to engine");
    p += n;
    len -= (size_t)n;
  }
}

static int read_u32(int fd, uint32_t *v)
{
  unsigned char b[4];
  int rc = read_full(fd, b, 4);
  if (rc != 1)
    return rc;
  *v = (uint32_t)b[0] | ((uint32_t)b[1] << 8) |
       ((uint32_t)b[2] << 16) | ((uint32_t)b[3] << 24);
  return 1;
}

static void write_u32(int fd, uint32_t v)
{
  unsigned char b[4];
  b[0] = (unsigned char)(v & 0xFF);
  b[1] = (unsigned char)((v >> 8) & 0xFF);
  b[2] = (unsigned char)((v >> 16) & 0xFF);
  b[3] = (unsigned char)((v >> 24) & 0xFF);
  write_full(fd, b, 4);
}

static void read_zstr(int fd, char *buf, size_t max)
{
  size_t n = 0;
  for (;;)
  {
    char c;
    if (read_full(fd, &c, 1) != 1)
      fail("unexpected EOF in string");
    if (c == '\0')
      break;
    if (n + 1 >= max)
      fail("string too long");
    buf[n++] = c;
  }
  buf[n] = '\0';
}

static void append_bytes(unsigned char **buf, size_t *len, size_t *cap,
                         const void *data, size_t n)
{
  if (*len + n > *cap)
  {
    size_t ncap = *cap ? *cap * 2 : 1024;
    unsigned char *nbuf;
    while (ncap < *len + n)
      ncap *= 2;
    nbuf = (unsigned char *)realloc(*buf, ncap);
    if (!nbuf)
      fail("out of memory");
    *buf = nbuf;
    *cap = ncap;
  }
  if (n > 0)
    memcpy(*buf + *len, data, n);
  *len += n;
}

static outfile_t *find_out(uint32_t id)
{
  int i;
  for (i = 0; i < MAX_OUT; i++)
    if (outs[i].used && outs[i].id == id)
      return &outs[i];
  return NULL;
}

static outfile_t *add_file(uint32_t id, const char *path, int is_write)
{
  int i;
  outfile_t *o = find_out(id);
  if (o)
    return o;
  for (i = 0; i < MAX_OUT; i++)
  {
    if (!outs[i].used)
    {
      outs[i].used = 1;
      outs[i].is_write = is_write;
      outs[i].id = id;
      outs[i].path = strdup(path);
      if (!outs[i].path)
        fail("out of memory");
      outs[i].data = NULL;
      outs[i].len = 0;
      outs[i].cap = 0;
      outs[i].mtime = 0;
      return &outs[i];
    }
  }
  fail("too many files");
  return NULL;
}

/* Load a local regular file so OPRD can be answered with OPEN. Returns NULL
   when the file is not accessible locally (engine then gets PASS). */
static outfile_t *load_read_file(uint32_t id, const char *path)
{
  FILE *f = fopen(path, "rb");
  outfile_t *o;
  long sz;
  struct stat st;
  if (!f)
    return NULL;
  if (fseek(f, 0, SEEK_END) != 0)
  {
    fclose(f);
    return NULL;
  }
  sz = ftell(f);
  if (sz < 0)
  {
    fclose(f);
    return NULL;
  }
  rewind(f);
  o = add_file(id, path, 0);
  if (sz > 0)
  {
    o->data = (unsigned char *)malloc((size_t)sz);
    if (!o->data)
      fail("out of memory reading file");
    if (fread(o->data, 1, (size_t)sz, f) != (size_t)sz)
    {
      free(o->data);
      o->data = NULL;
      o->used = 0;
      fclose(f);
      return NULL;
    }
    o->len = (size_t)sz;
    o->cap = (size_t)sz;
  }
  if (stat(path, &st) == 0)
    o->mtime = (uint32_t)st.st_mtime;
  fclose(f);
  return o;
}

static const char *base_name(const char *path)
{
  const char *p = strrchr(path, '/');
  return p ? p + 1 : path;
}

static void write_output_file(const char *path, const unsigned char *data,
                              size_t len)
{
  char full[PATHBUF];
  FILE *f;
  if (strlen(outdir) + 1 + strlen(base_name(path)) >= sizeof(full))
    fail("output path too long");
  sprintf(full, "%s/%s", outdir, base_name(path));
  f = fopen(full, "wb");
  if (!f)
  {
    fprintf(stderr, "protocol-smoke: cannot write %s: %s\n", full,
            strerror(errno));
    return;
  }
  if (len > 0 && fwrite(data, 1, len, f) != len)
    fprintf(stderr, "protocol-smoke: short write to %s\n", full);
  fclose(f);
  fprintf(stderr, "[client] wrote %s (%lu bytes)\n", full,
          (unsigned long)len);
}

int main(int argc, char **argv)
{
  int sv[2];
  pid_t child;
  int fd;
  uint32_t tag, time;
  int rc;
  long n_oprd = 0, n_opwr = 0, n_apnd = 0, n_close = 0, n_gpic = 0;
  int exit_status = 0;
  char banner[12];

  (void)time;

  if (argc < 3)
  {
    fprintf(stderr, "usage: %s <engine-binary> <tex-file> [output-dir]\n",
            argv[0]);
    return 2;
  }
  if (argc >= 4)
    outdir = argv[3];

  mkdir(outdir, 0755);
  signal(SIGPIPE, SIG_IGN);

  if (socketpair(PF_UNIX, SOCK_STREAM, 0, sv) != 0)
  {
    perror("socketpair");
    return 1;
  }

  child = fork();
  if (child < 0)
  {
    perror("fork");
    return 1;
  }

  if (child == 0)
  {
    char fdstr[32];
    char *args[6];
    close(sv[0]);
    sprintf(fdstr, "%d", sv[1]);
    setenv("TEXPRESSO_FD", fdstr, 1);
    args[0] = argv[1];
    args[1] = "-texlive";
    args[2] = "-texpresso";
    args[3] = argv[2];
    args[4] = NULL;
    execvp(args[0], args);
    perror("execvp engine");
    _exit(127);
  }

  close(sv[1]);
  fd = sv[0];

  /* Server handshake: server writes TEXPRESSOS01, client writes TEXPRESSOC01. */
  write_full(fd, "TEXPRESSOS01", 12);
  rc = read_full(fd, banner, 12);
  if (rc != 1 || memcmp(banner, "TEXPRESSOC01", 12) != 0)
    fail("handshake failed");
  fprintf(stderr, "[client] handshake ok\n");

  for (;;)
  {
    rc = read_u32(fd, &tag);
    if (rc == 0)
      break;
    if (rc < 0)
      fail("read tag failed");
    if (read_u32(fd, &time) != 1)
      fail("read time failed");

    switch (tag)
    {
      case T_OPRD:
      {
        uint32_t fid, kind;
        char path[PATHBUF];
        if (read_u32(fd, &fid) != 1)
          fail("OPRD fid");
        read_zstr(fd, path, sizeof(path));
        if (read_u32(fd, &kind) != 1)
          fail("OPRD kind");
        n_oprd++;
        {
          outfile_t *o = load_read_file(fid, path);
          if (o)
          {
            size_t plen = strlen(path);
            if (n_oprd <= 5)
              fprintf(stderr, "[client] OPRD fid=%u path=%s kind=%u -> OPEN\n",
                      (unsigned)fid, path, (unsigned)kind);
            write_u32(fd, T_OPEN);
            write_u32(fd, (uint32_t)plen);
            write_full(fd, path, plen);
          }
          else
          {
            /* PASS: engine falls back to local filesystem / TeX provider. */
            if (n_oprd <= 5)
              fprintf(stderr, "[client] OPRD fid=%u path=%s kind=%u -> PASS\n",
                      (unsigned)fid, path, (unsigned)kind);
            write_u32(fd, T_PASS);
          }
        }
        break;
      }

      case T_OPWR:
      {
        uint32_t fid, kind;
        size_t plen;
        char path[PATHBUF];
        if (read_u32(fd, &fid) != 1)
          fail("OPWR fid");
        read_zstr(fd, path, sizeof(path));
        if (read_u32(fd, &kind) != 1)
          fail("OPWR kind");
        n_opwr++;
        add_file(fid, path, 1);
        fprintf(stderr, "[client] OPWR fid=%u path=%s\n",
                (unsigned)fid, path);
        write_u32(fd, T_OPEN);
        plen = strlen(path);
        write_u32(fd, (uint32_t)plen);
        write_full(fd, path, plen);
        break;
      }

      case T_READ:
      {
        uint32_t fid, pos, len;
        outfile_t *o;
        size_t avail;
        if (read_u32(fd, &fid) != 1 || read_u32(fd, &pos) != 1 ||
            read_u32(fd, &len) != 1)
          fail("READ fields");
        o = find_out(fid);
        if (!o || pos > o->len)
          avail = 0;
        else
        {
          avail = o->len - pos;
          if (avail > len)
            avail = len;
        }
        write_u32(fd, T_READ);
        write_u32(fd, (uint32_t)avail);
        if (avail > 0)
          write_full(fd, o->data + pos, avail);
        break;
      }

      case T_APND:
      {
        uint32_t fid, len;
        unsigned char *tmp = NULL;
        if (read_u32(fd, &fid) != 1)
          fail("APND fid");
        if (read_u32(fd, &len) != 1)
          fail("APND len");
        if (len > 0)
        {
          tmp = (unsigned char *)malloc(len);
          if (!tmp)
            fail("out of memory reading APND");
          if (read_full(fd, tmp, len) != 1)
            fail("APND data");
        }
        n_apnd++;
        if (fid == (uint32_t)-1)
          append_bytes(&stdout_data, &stdout_len, &stdout_cap, tmp, len);
        else
        {
          outfile_t *o = find_out(fid);
          if (!o)
            fail("APND for unknown fid");
          append_bytes(&o->data, &o->len, &o->cap, tmp, len);
        }
        free(tmp);
        write_u32(fd, T_DONE);
        break;
      }

      case T_CLOS:
      {
        uint32_t fid;
        outfile_t *o;
        if (read_u32(fd, &fid) != 1)
          fail("CLOS fid");
        n_close++;
        o = find_out(fid);
        if (o)
        {
          if (o->is_write)
            write_output_file(o->path, o->data, o->len);
          o->used = 0;
          free(o->path);
          free(o->data);
        }
        write_u32(fd, T_DONE);
        break;
      }

      case T_SIZE:
      {
        uint32_t fid;
        outfile_t *o;
        if (read_u32(fd, &fid) != 1)
          fail("SIZE fid");
        o = find_out(fid);
        write_u32(fd, T_SIZE);
        write_u32(fd, (uint32_t)(o ? o->len : 0));
        break;
      }

      case T_MTIM:
      {
        uint32_t fid;
        if (read_u32(fd, &fid) != 1)
          fail("MTIM fid");
        (void)fid;
        write_u32(fd, T_MTIM);
        write_u32(fd, 0);
        break;
      }

      case T_SEEN:
      {
        uint32_t fid, pos;
        if (read_u32(fd, &fid) != 1 || read_u32(fd, &pos) != 1)
          fail("SEEN fields");
        break;
      }

      case T_GPIC:
      {
        char path[PATHBUF];
        uint32_t typ, page;
        read_zstr(fd, path, sizeof(path));
        if (read_u32(fd, &typ) != 1 || read_u32(fd, &page) != 1)
          fail("GPIC fields");
        n_gpic++;
        write_u32(fd, T_PASS);
        break;
      }

      case T_SPIC:
      {
        char path[PATHBUF];
        uint32_t typ, page, f;
        int i;
        read_zstr(fd, path, sizeof(path));
        if (read_u32(fd, &typ) != 1 || read_u32(fd, &page) != 1)
          fail("SPIC fields");
        for (i = 0; i < 4; i++)
          if (read_u32(fd, &f) != 1)
            fail("SPIC bounds");
        write_u32(fd, T_DONE);
        break;
      }

      case T_CHLD:
        fail("unexpected CHLD from engine");
        break;

      default:
        fprintf(stderr, "protocol-smoke: unexpected tag 0x%08lx\n",
                (unsigned long)tag);
        fail("unknown engine query");
        break;
    }
  }

  if (stdout_len > 0)
  {
    char full[PATHBUF];
    FILE *f;
    if (strlen(outdir) + 32 >= sizeof(full))
      fail("output path too long");
    sprintf(full, "%s/protocol-stdout.txt", outdir);
    f = fopen(full, "wb");
    if (f)
    {
      fwrite(stdout_data, 1, stdout_len, f);
      fclose(f);
      fprintf(stderr, "[client] captured stdout to %s (%lu bytes)\n", full,
              (unsigned long)stdout_len);
    }
  }

  {
    int status;
    pid_t w;
    do
    {
      w = waitpid(child, &status, 0);
    } while (w < 0 && errno == EINTR);
    if (w < 0)
    {
      perror("waitpid");
      return 1;
    }
    if (WIFEXITED(status))
    {
      exit_status = WEXITSTATUS(status);
      fprintf(stderr, "[client] engine exited with status %d\n", exit_status);
    }
    else if (WIFSIGNALED(status))
    {
      fprintf(stderr, "[client] engine killed by signal %d\n",
              WTERMSIG(status));
      exit_status = 1;
    }
    else
    {
      fprintf(stderr, "[client] engine terminated abnormally (status=%d)\n",
              status);
      exit_status = 1;
    }
  }

  fprintf(stderr,
          "[client] summary: OPRD(pass)=%ld OPWR=%ld APND=%ld CLOS=%ld "
          "GPIC=%ld\n",
          n_oprd, n_opwr, n_apnd, n_close, n_gpic);

  return exit_status == 0 ? 0 : 1;
}
