#include "texpresso_protocol.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <sys/time.h>

static double aqx_pdbg_now(void)
{
  struct timeval tv;
  gettimeofday(&tv, NULL);
  return (double)tv.tv_sec + (double)tv.tv_usec / 1000000.0;
}
static int aqx_pdbg_on(void)
{
  static int v = -1;
  if (v < 0) v = getenv("AQX_PROTO_PROFILE") != NULL;
  return v;
}
static void aqx_pdbg(const char *what)
{
  if (aqx_pdbg_on())
    fprintf(stderr, "AQXPR %.6f pid=%d %s\n",
            aqx_pdbg_now(), (int)getpid(), what);
}

#define BUF_SIZE 4096
#define PENDING_SLOTS 16

typedef struct txp_pending
{
  int active;
  txp_file_id file;
  int len;
  char buf[BUF_SIZE];
} txp_pending;

struct txp_client
{
  FILE *file;
  uint32_t generation;
  uint32_t seen_pos;
  txp_file_id seen_file;
  txp_pending pending[PENDING_SLOTS];
};

/* QUERIES */

enum tag
{
  T_CLOS = FOURCC('C', 'L', 'O', 'S'),
  T_DONE = FOURCC('D', 'O', 'N', 'E'),
  T_FLSH = FOURCC('F', 'L', 'S', 'H'),
  T_FORK = FOURCC('F', 'O', 'R', 'K'),
  T_GPIC = FOURCC('G', 'P', 'I', 'C'),
  T_OPRD = FOURCC('O', 'P', 'R', 'D'),
  T_OPWR = FOURCC('O', 'P', 'W', 'R'),
  T_OPEN = FOURCC('O', 'P', 'E', 'N'),
  T_PASS = FOURCC('P', 'A', 'S', 'S'),
  T_READ = FOURCC('R', 'E', 'A', 'D'),
  T_SEEN = FOURCC('S', 'E', 'E', 'N'),
  T_SIZE = FOURCC('S', 'I', 'Z', 'E'),
  T_SPIC = FOURCC('S', 'P', 'I', 'C'),
  T_APND = FOURCC('A', 'P', 'N', 'D'),
  T_MTIM = FOURCC('M', 'T', 'I', 'M'),
};

static void ppanic(const char *txt)
{
    perror(txt);
    exit(1);
}

static void write_or_panic(FILE *file, const void *data, int len)
{
  int fd = fileno(file);
  const char *p = (const char *)data;
  while (len > 0)
  {
    ssize_t n = write(fd, p, len);
    if (n < 0) { if (errno == EINTR) continue; ppanic("Cannot write to server"); }
    if (n == 0) ppanic("Cannot write to server");
    p += n;
    len -= n;
  }
}

static void read_exact(FILE *file, void *data, int len)
{
  int fd = fileno(file);
  char *p = (char *)data;
  while (len > 0)
  {
    ssize_t n = read(fd, p, len);
    if (n < 0) { if (errno == EINTR) continue; ppanic("Cannot read from server"); }
    if (n == 0) ppanic("Cannot read from server");
    p += n;
    len -= n;
  }
}

txp_client *txp_connect(FILE *file)
{
  txp_client *client = calloc(sizeof(txp_client), 1);
  char buf[12];
  write_or_panic(file, "TEXPRESSOC01", 12);
  if (fflush(file) != 0)
    ppanic("Cannot flush");


  read_exact(file, buf, 12);
  if (memcmp (buf, "TEXPRESSOS01", 12) != 0)
    ppanic("Invalid handshake");
  fprintf(stderr, "texpresso: handshake success\n");


  if (client == NULL)
    ppanic("Cannot allocate client");

  client->file = file;
  /* Avoid stdio buffering issues on bidirectional r+ socket (Tiger/PPC). */
  setvbuf(client->file, NULL, _IONBF, 0);
  client->generation = 0;
  client->seen_pos = 0;

  return client;
}

static void txp_io_send_str(txp_client *io, const char *str)
{
  write_or_panic(io->file, str, strlen(str) + 1);
}

static void txp_io_send4(txp_client *io, const uint8_t data[4])
{
  write_or_panic(io->file, data, 4);
}

#define DECOMPOSE4(i) \
  (i) & 0xFF, ((i) >> 8) & 0xFF, ((i) >> 16) & 0xFF, ((i) >> 24) & 0xFF

static void txp_io_send_u32(txp_client *io, uint32_t i)
{
  uint8_t buf[4] = {DECOMPOSE4(i)};
  write_or_panic(io->file, buf, 4);
}

static uint32_t txp_io_recv_u32(txp_client *io)
{
  uint8_t buf[4];
  read_exact(io->file, buf, 4);
  return (buf[0] | (buf[1] << 8) | (buf[2] << 16) | (buf[3] << 24));
}

static void txp_io_send_f32(txp_client *io, float f)
{
  union {
    float f;
    uint32_t u;
  } x;
  x.f = f;
  txp_io_send_u32(io, x.u);
}

static float txp_io_recv_f32(txp_client *io)
{
  union {
    float f;
    uint32_t u;
  } x;
  x.u = txp_io_recv_u32(io);
  return x.f;
}

// FIXME
extern int xetex_tokens;

static void txp_io_send_tag_raw(txp_client *io, enum tag t)
{
  uint32_t time = xetex_tokens;
  txp_io_send_u32(io, t);

  txp_io_send_u32(io, time);
}

static void txp_io_flush(txp_client *io)
{
  if (fflush(io->file) != 0)
    ppanic("Cannot flush");
}

static enum tag txp_io_recv_tag(txp_client *io)
{
  /* r+ streams require fflush before switching write->read (POSIX). */
  txp_io_flush(io);
  while (1)
  {
    enum tag t = txp_io_recv_u32(io);
    if (t != T_FLSH)
    {
      if (aqx_pdbg_on())
        fprintf(stderr, "AQXPR %.6f pid=%d tag %c%c%c%c\n",
                aqx_pdbg_now(), (int)getpid(),
                DECOMPOSE4(t));
      return t;
    }
    io->generation += 1;
  }
}

static void panic_tag(enum tag t)
{
  fprintf(stderr, "TeXpresso: unexpected tag %c%c%c%c", DECOMPOSE4(t));
  exit(1);
}

static void txp_io_check_done(txp_client *io) {
  enum tag t = txp_io_recv_tag(io);
  if (t != T_DONE)
    panic_tag(t);
}

static void txp_io_seen(txp_client *io, txp_file_id file, uint32_t pos)
{
  txp_io_send_tag_raw(io, T_SEEN);
  txp_io_send_u32(io, file);
  txp_io_send_u32(io, pos);
}

static txp_pending *txp_pending_find(txp_client *io, txp_file_id file)
{
  int i;
  for (i = 0; i < PENDING_SLOTS; i++)
    if (io->pending[i].active && io->pending[i].file == file)
      return &io->pending[i];
  return NULL;
}

static void txp_send_apnd(txp_client *io, txp_file_id file,
                          const void *buf, int len)
{
  if (len <= 0) return;
  txp_io_send_tag_raw(io, T_APND);
  txp_io_send_u32(io, (uint32_t)file);
  txp_io_send_u32(io, (uint32_t)len);
  write_or_panic(io->file, buf, len);
  txp_io_check_done(io);
}

static void txp_flush_file(txp_client *io, txp_file_id file)
{
  txp_pending *p = txp_pending_find(io, file);
  if (!p) return;
  if (p->len > 0)
    txp_send_apnd(io, p->file, p->buf, p->len);
  p->len = 0;
  p->active = 0;
}

static void txp_flush_pending(txp_client *io)
{
  int i;
  if (io->seen_pos != 0)
  {
    txp_io_seen(io, io->seen_file, io->seen_pos);
    io->seen_pos = 0;
  }
  for (i = 0; i < PENDING_SLOTS; i++)
  {
    if (io->pending[i].active)
    {
      if (io->pending[i].len > 0)
        txp_send_apnd(io, io->pending[i].file,
                      io->pending[i].buf, io->pending[i].len);
      io->pending[i].len = 0;
      io->pending[i].active = 0;
    }
  }
}

static txp_pending *txp_pending_alloc(txp_client *io, txp_file_id file)
{
  txp_pending *p = txp_pending_find(io, file);
  int i;
  if (p) return p;
  for (i = 0; i < PENDING_SLOTS; i++)
    if (!io->pending[i].active)
    {
      io->pending[i].active = 1;
      io->pending[i].file = file;
      io->pending[i].len = 0;
      return &io->pending[i];
    }
  /* All slots in use: flush the first one and reuse it. */
  txp_flush_file(io, io->pending[0].file);
  io->pending[0].active = 1;
  io->pending[0].file = file;
  io->pending[0].len = 0;
  return &io->pending[0];
}

void txp_seen(txp_client *io, txp_file_id file, uint32_t pos)
{
  if (io->seen_file != file)
  {
    if (io->seen_pos != 0)
      txp_flush_pending(io);
    io->seen_file = file;
  }
  if (io->seen_pos < pos)
    io->seen_pos = pos;
}

static void txp_io_send_tag(txp_client *io, enum tag t)
{
  txp_io_send_tag_raw(io, t);
}

char *txp_open(txp_client *io,
               txp_file_id file,
               const char *path,
               enum txp_file_kind kind,
               enum txp_open_mode mode)
{
  enum tag t;
  if (aqx_pdbg_on())
    fprintf(stderr, "AQXPR %.6f pid=%d open %s mode=%d kind=%d\n",
            aqx_pdbg_now(), (int)getpid(), path,
            (int)mode, (int)kind);
  txp_io_send_tag(io, (mode == TXP_READ) ? T_OPRD : T_OPWR);
  txp_io_send_u32(io, file);
  txp_io_send_str(io, path);
  txp_io_send_u32(io, kind);
  t = txp_io_recv_tag(io);

  // fprintf(stderr, "txp_open(\"%s\", %s) = ", path, mode == TXP_READ ? "READ" : "WRITE");
  switch (t)
  {
    case T_PASS:
      // fprintf(stderr, "PASS\n");
      return NULL;
    case T_OPEN:
    {
      // fprintf(stderr, "OPEN\n");
      uint32_t size = txp_io_recv_u32(io);
      char *buf = calloc(1, size + 1);
      if (buf == NULL)
      {
        fprintf(stderr, "Cannot allocate filename (length: %d)\n", size);
        exit(1);
      }
      read_exact(io->file, buf, size);
      buf[size] = 0;
      return buf;
    }
    default:
      panic_tag(t);
  }
}

size_t txp_read(txp_client *io,
                txp_file_id file,
                uint32_t pos,
                void *buf,
                size_t len)
{
  while (1)
  {
    enum tag t;
    txp_io_send_tag(io, T_READ);
    txp_io_send_u32(io, file);
    txp_io_send_u32(io, pos);
    txp_io_send_u32(io, len);
    t = txp_io_recv_tag(io);

    switch (t)
    {
      case T_FORK:
        txp_fork(io);
        continue;
      case T_READ:
      {
        uint32_t size = txp_io_recv_u32(io);
        if (size > len)
          exit(1);
        read_exact(io->file, buf, size);
        return size;
      }
      default:
        panic_tag(t);
    }
  }
}

void txp_append(txp_client *io, txp_file_id file, const void *buf, size_t len)
{
  txp_pending *p;
  if (len == 0)
    return;

  if (len <= BUF_SIZE)
  {
    p = txp_pending_alloc(io, file);
    if ((size_t)p->len + len <= BUF_SIZE)
    {
      memcpy(p->buf + p->len, buf, len);
      p->len += (int)len;
      return;
    }
    txp_flush_file(io, file);
    p = txp_pending_alloc(io, file);
    memcpy(p->buf, buf, len);
    p->len = (int)len;
    return;
  }

  txp_flush_file(io, file);
  txp_send_apnd(io, file, buf, (int)len);
}

void txp_putc(txp_client *io, txp_file_id file, int c)
{
  txp_pending *p = txp_pending_alloc(io, file);
  if (p->len >= BUF_SIZE)
  {
    txp_flush_file(io, file);
    p = txp_pending_alloc(io, file);
  }
  p->buf[p->len++] = (char)c;
}

void txp_close(txp_client *io, txp_file_id file)
{
  txp_flush_file(io, file);
  txp_io_send_tag(io, T_CLOS);
  txp_io_send_u32(io, file);
  txp_io_check_done(io);
}

pid_t txp_fork(txp_client *io)
{
  pid_t result;
  int fd;
  io->generation += 1;
  txp_flush(io);

  fd = fileno(io->file);
  if (fd == -1)
    ppanic("fork_with_channel: fileno");

  aqx_pdbg("fork_enter");
  result = texpresso_fork_with_channel(fd, xetex_tokens);
  aqx_pdbg(result == 0 ? "fork_child_resume" : "fork_parent_resume");
  return result;
}

bool txp_gpic(txp_client *io,
              const char *path,
              int32_t typ,
              int32_t page,
              float bounds[4])
{
  enum tag t;
  txp_io_send_tag(io, T_GPIC);
  txp_io_send_str(io, path);
  txp_io_send_u32(io, typ);
  txp_io_send_u32(io, page);
  t = txp_io_recv_tag(io);

  switch (t)
  {
    case T_PASS:
      return 0;
    case T_GPIC:
    {
      bounds[0] = txp_io_recv_f32(io);
      bounds[1] = txp_io_recv_f32(io);
      bounds[2] = txp_io_recv_f32(io);
      bounds[3] = txp_io_recv_f32(io);
      return 1;
    }
    default:
      panic_tag(t);
  }
}

void txp_spic(txp_client *io,
              const char *path,
              int32_t typ,
              int32_t page,
              const float bounds[4])
{
  txp_io_send_tag(io, T_SPIC);
  txp_io_send_str(io, path);
  txp_io_send_u32(io, typ);
  txp_io_send_u32(io, page);
  txp_io_send_f32(io, bounds[0]);
  txp_io_send_f32(io, bounds[1]);
  txp_io_send_f32(io, bounds[2]);
  txp_io_send_f32(io, bounds[3]);
  txp_io_check_done(io);
}

// Get the current generation of the client
uint32_t txp_generation(txp_client *client)
{
  return client->generation;
}

// Bump the generation of the client
void txp_bump_generation(txp_client *client)
{
  client->generation += 1;
}

void txp_flush(txp_client *io)
{
  txp_flush_pending(io);
  txp_io_flush(io);
}

void txp_flush_handle(txp_client *io, txp_file_id file)
{
  txp_flush_file(io, file);
  txp_io_flush(io);
}

void txp_disconnect(txp_client *io)
{
  if (!io) return;
  if (io->file)
  {
    fclose(io->file);
    io->file = NULL;
  }
  free(io);
}

// File mtime
uint32_t txp_mtime(txp_client *io, txp_file_id file)
{
  enum tag t;
  txp_io_send_tag(io, T_MTIM);
  txp_io_send_u32(io, file);
  t = txp_io_recv_tag(io);

  if (t != T_MTIM)
    panic_tag(t);
  return txp_io_recv_u32(io);
}

// File size
uint32_t txp_size(txp_client *io, txp_file_id file)
{
  enum tag t;
  txp_io_send_tag(io, T_SIZE);
  txp_io_send_u32(io, file);
  t = txp_io_recv_tag(io);

  if (t != T_SIZE)
    panic_tag(t);
  return txp_io_recv_u32(io);
}
