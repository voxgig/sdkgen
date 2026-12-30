// The binary feature's fs plugin (mirrors FsPlugin.ts): the only code in
// this SDK that opens a file. A path source named in code, the checks on a
// destination, and the atomic sink: a part file created exclusively with
// mode 0600, hard-linked into place, never written through a link.
//
// POSIX calls only: on Windows every entry refuses, and the SDK still builds.

#include "scope.h"
#include "../../BinaryFeature.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if !defined(_WIN32)

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#if defined(__linux__)
#include <sys/random.h>
#endif

#ifndef O_NOFOLLOW
#define O_NOFOLLOW 0
#endif

#define CHUNK 65536

#ifndef O_NONBLOCK
#define O_NONBLOCK 0
#endif

#ifndef O_CLOEXEC
#define O_CLOEXEC 0
#endif

typedef struct {
  BinaryReader base;
  char* path;
  int fd;
  int64_t left;
  dev_t dev;
  ino_t ino;
} PathReader;

// An errno by its name: a platform message would carry the path.
static const char* errno_name(int e) {
  switch (e) {
    case ENOENT: return "ENOENT";
    case ENOTDIR: return "ENOTDIR";
    case ENAMETOOLONG: return "ENAMETOOLONG";
    case EACCES: return "EACCES";
    case EPERM: return "EPERM";
    case EEXIST: return "EEXIST";
    case EISDIR: return "EISDIR";
    case ELOOP: return "ELOOP";
    case ENOSPC: return "ENOSPC";
    case EROFS: return "EROFS";
    case EIO: return "EIO";
    case EINVAL: return "EINVAL";
    case EBUSY: return "EBUSY";
    case EMFILE: return "EMFILE";
    case ENFILE: return "ENFILE";
    case EXDEV: return "EXDEV";
    case EAGAIN: return "EAGAIN";
    default: return "Error";
  }
}

// A file system failure as the SDK's error, named by its errno alone.
static PNError* failed(Context* ctx, const char* code, const char* what, int e) {
  char msg[192];
  snprintf(msg, sizeof(msg), "%s (%s).", what, errno_name(e));
  return context_make_error(ctx, code, msg);
}

static PNError* changed(Context* ctx) {
  return context_make_error(ctx, "binary_source_refused", "The file given to binary.path() "
    "changed size since it was named.");
}

// Opened without blocking, and the open file is what is checked: a regular
// file, the one the source named, of the size it had.
static PNError* path_open(BinaryReader* r, Context* ctx) {
  PathReader* p = (PathReader*)r;
  if (0 <= p->fd) close(p->fd);
  p->fd = -1;
  PNError* gone = NULL;
  struct stat st;
  if (0 == stat(p->path, &st) && !S_ISREG(st.st_mode)) {
    gone = context_make_error(ctx, "binary_source_refused", "The path given to binary.path() is "
      "no longer the file it named.");
    return gone;
  }
  p->fd = open(p->path, O_RDONLY | O_NONBLOCK);
  if (p->fd < 0) {
    return failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be "
      "opened", errno);
  }
  if (0 != fstat(p->fd, &st)) {
    return failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be "
      "read", errno);
  }
  if (!S_ISREG(st.st_mode) || st.st_dev != p->dev || st.st_ino != p->ino) {
    return context_make_error(ctx, "binary_source_refused", "The path given to binary.path() is "
      "no longer the file it named.");
  }
  if ((int64_t)st.st_size != r->size) return changed(ctx);
  int flags = fcntl(p->fd, F_GETFL);
  if (0 <= flags) fcntl(p->fd, F_SETFL, flags & ~O_NONBLOCK);
  p->left = r->size;
  return NULL;
}

// From an offset: the file opened and checked as from its start, then
// read at the offset.
static PNError* path_open_at(BinaryReader* r, Context* ctx, int64_t offset) {
  PathReader* p = (PathReader*)r;
  PNError* err = path_open(r, ctx);
  if (NULL != err) return err;
  if (offset < 0 || r->size < offset) return changed(ctx);
  if (0 < offset && (off_t)offset != lseek(p->fd, (off_t)offset, SEEK_SET)) {
    return failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be read",
      errno);
  }
  p->left = r->size - offset;
  return NULL;
}

static size_t path_read(BinaryReader* r, Context* ctx, uint8_t* buf, size_t n, PNError** err) {
  PathReader* p = (PathReader*)r;
  *err = NULL;
  if (0 == n || 0 == p->left) return 0;
  size_t want = (int64_t)n < p->left ? n : (size_t)p->left;
  if (CHUNK < want) want = CHUNK;
  ssize_t got;
  do {
    got = read(p->fd, buf, want);
  } while (got < 0 && EINTR == errno);
  if (got < 0) {
    *err = failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be read",
      errno);
    return 0;
  }
  if (0 == got) {
    *err = changed(ctx);
    return 0;
  }
  p->left -= got;
  return (size_t)got;
}

static void path_close(BinaryReader* r) {
  PathReader* p = (PathReader*)r;
  if (0 <= p->fd) close(p->fd);
  p->fd = -1;
}

static void path_destroy(BinaryReader* r) {
  PathReader* p = (PathReader*)r;
  path_close(r);
  free(p->path);
  free(p);
}

static const char* base_of(const char* path) {
  const char* base = path;
  for (const char* c = path; *c; c++) {
    if ('/' == *c) base = c + 1;
  }
  return base;
}

// The name defaults to the path's base name; neither leaves in a description.
static BinarySource path_source(Context* ctx, const char* path, const char* name,
                                const char* type, PNError** err) {
  *err = NULL;
  BinarySource src = binary_bytes(NULL, 0, NULL, type);
  if (NULL == path || '\0' == path[0]) {
    *err = context_make_error(ctx, "binary_source_refused", "binary.path() takes the path of a "
      "file.");
    return src;
  }
  struct stat st;
  if (0 != stat(path, &st)) {
    *err = context_make_error(ctx, "binary_source_refused", "The file given to binary.path() "
      "cannot be read.");
    return src;
  }
  if (!S_ISREG(st.st_mode)) {
    *err = context_make_error(ctx, "binary_source_refused", "The path given to binary.path() is "
      "not a file.");
    return src;
  }
  PathReader* p = (PathReader*)calloc(1, sizeof(PathReader));
  p->base.kind = "path";
  p->base.size = (int64_t)st.st_size;
  p->base.replayable = true;
  p->base.start = path_open;
  p->base.start_at = path_open_at;
  p->base.read = path_read;
  p->base.close = path_close;
  p->base.destroy = path_destroy;
  p->path = strdup(path);
  p->fd = -1;
  p->dev = st.st_dev;
  p->ino = st.st_ino;
  src.name = NULL != name ? name : base_of(p->path);
  src.reader = &p->base;
  return src;
}

// The path made absolute against the working directory, malloc'd.
static char* absolute(const char* path) {
  if ('/' == path[0]) return strdup(path);
  char cwd[PATH_MAX];
  if (NULL == getcwd(cwd, sizeof(cwd))) return strdup(path);
  size_t n = strlen(cwd) + strlen(path) + 2;
  char* out = (char*)malloc(n);
  snprintf(out, n, "%s/%s", cwd, path);
  return out;
}

static char* copy_upto(const char* s, size_t n) {
  char* out = (char*)malloc(n + 1);
  memcpy(out, s, n);
  out[n] = '\0';
  return out;
}

static PNError* exists(Context* ctx) {
  return context_make_error(ctx, "binary_exists", "The destination exists; pass overwrite: true "
    "to replace it.");
}

// The caller's destination, checked before any request: a link or a
// directory there is refused, and an existing file is kept unless overwrite.
static char* target(Context* ctx, const char* path, bool overwrite, PNError** err) {
  *err = NULL;
  if (NULL == path || '\0' == path[0]) {
    *err = context_make_error(ctx, "binary_path_refused", "save() takes the path of the file to "
      "write.");
    return NULL;
  }
  char* file = absolute(path);
  struct stat st;
  char* slash = strrchr(file, '/');
  char* parent = slash == file ? strdup("/") : copy_upto(file, (size_t)(slash - file));
  int pe = 0 == stat(parent, &st) ? 0 : errno;
  free(parent);
  if (0 != pe) {
    free(file);
    *err = failed(ctx, "binary_path_refused", "The destination's directory cannot be used", pe);
    return NULL;
  }
  if (!S_ISDIR(st.st_mode)) {
    free(file);
    *err = context_make_error(ctx, "binary_path_refused", "The destination's directory is not a "
      "directory.");
    return NULL;
  }
  if (0 != lstat(file, &st)) {
    if (ENOENT == errno) return file;
    int e = errno;
    free(file);
    *err = failed(ctx, "binary_path_refused", "The destination cannot be inspected", e);
    return NULL;
  }
  if (S_ISLNK(st.st_mode) || !S_ISREG(st.st_mode)) {
    char msg[160];
    snprintf(msg, sizeof(msg), "The destination is a %s, which a download never writes through.",
      S_ISLNK(st.st_mode) ? "link" : S_ISDIR(st.st_mode) ? "directory" : "special file");
    free(file);
    *err = context_make_error(ctx, "binary_path_refused", msg);
    return NULL;
  }
  if (!overwrite) {
    free(file);
    *err = exists(ctx);
    return NULL;
  }
  return file;
}

static char* directory(Context* ctx, const char* dir, PNError** err) {
  *err = NULL;
  char real[PATH_MAX];
  struct stat st;
  if (NULL != dir && NULL != realpath(dir, real) && 0 == stat(real, &st) && S_ISDIR(st.st_mode)) {
    return strdup(real);
  }
  *err = context_make_error(ctx, "binary_path_refused", "saveInto() takes an existing directory.");
  return NULL;
}

// A name joined to the directory, which the result must stay inside.
static char* inside(Context* ctx, const char* dir, const char* name, PNError** err) {
  *err = NULL;
  if (NULL == name || '\0' == name[0] || 0 == strcmp(name, ".") || 0 == strcmp(name, "..") ||
      NULL != strchr(name, '/')) {
    *err = context_make_error(ctx, "binary_path_refused", "The file name does not stay inside the "
      "directory.");
    return NULL;
  }
  size_t n = strlen(dir) + strlen(name) + 2;
  char* out = (char*)malloc(n);
  snprintf(out, n, "%s/%s", dir, name);
  return out;
}

static void random_hex(char* out) {
  unsigned char bytes[8];
#if defined(__linux__)
  if (sizeof(bytes) != (size_t)getrandom(bytes, sizeof(bytes), 0)) {
    for (size_t i = 0; i < sizeof(bytes); i++) bytes[i] = (unsigned char)rand_int(256);
  }
#else
  arc4random_buf(bytes, sizeof(bytes));
#endif
  for (size_t i = 0; i < sizeof(bytes); i++) snprintf(out + 2 * i, 3, "%02x", bytes[i]);
}

// The base name as it sits inside a partial's name: at most PART_BASE bytes,
// cut at a character boundary, so the partial's name fits where the
// destination's does.
#define PART_BASE 232

// The start of every partial of a destination, malloc'd: a token's partial
// belongs to one destination by its whole name.
static char* part_prefix(const char* file) {
  const char* base = base_of(file);
  int kept = (int)transfer_cut_utf8(base, PART_BASE);
  size_t n = (size_t)kept + 3;
  char* out = (char*)malloc(n);
  snprintf(out, n, ".%.*s.", kept, base);
  return out;
}

// What follows a destination's prefix in its partial's name.
static bool part_tail(const char* tail) {
  for (int i = 0; i < 16; i++) {
    char c = tail[i];
    if (!(('0' <= c && c <= '9') || ('a' <= c && c <= 'f'))) return false;
  }
  return 0 == strcmp(tail + 16, ".part");
}

static char* digest_of(Sha2* hash) {
  uint8_t out[64];
  size_t n = sha2_finish(sha2_copy(hash), out);
  return base64_encode(out, n);
}

struct BinaryKept {
  char* part;
  int fd;
  dev_t dev;
  ino_t ino;
  int64_t size;
  Sha2* hash;
};

static void release(BinaryKept* k) {
  if (NULL == k) return;
  if (0 <= k->fd) close(k->fd);
  if (NULL != k->hash) {
    uint8_t out[64];
    sha2_finish(k->hash, out);
  }
  free(k->part);
  free(k);
}

static PNError* refused(Context* ctx, const char* why) {
  char msg[256];
  snprintf(msg, sizeof(msg), "The resume token does not fit this download: %s.", why);
  return context_make_error(ctx, "binary_resume_invalid", msg);
}

// A platform with no inode numbers reports 0: the name is then held to the
// file by the other checks alone.
static bool same_file(dev_t adev, ino_t aino, dev_t bdev, ino_t bino) {
  return 0 == aino || 0 == bino || (adev == bdev && aino == bino);
}

// The partial a resume token names, opened before any request and checked
// on the open descriptor: this destination's own, never through a link, a
// regular file with one name, of this process's user, holding exactly the
// bytes the token binds. Everything after uses the descriptor.
static PNError* resume_part(Context* ctx, const char* file, const BinaryResumeToken* token,
                            BinaryKept** out) {
  *out = NULL;
  char* prefix = part_prefix(file);
  const char* name = token->part;
  size_t plen = strlen(prefix);
  bool ours = NULL != name && 0 == strncmp(name, prefix, plen) && part_tail(name + plen);
  free(prefix);
  if (!ours) return refused(ctx, "it names no partial file of this destination");

  const char* base = base_of(file);
  size_t dirlen = (size_t)(base - file);
  size_t n = dirlen + strlen(name) + 1;
  char* part = (char*)malloc(n);
  snprintf(part, n, "%.*s%s", (int)dirlen, file, name);

  int fd = open(part, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
  if (fd < 0) {
    int e = errno;
    free(part);
    char why[96];
    snprintf(why, sizeof(why), "its partial file cannot be opened (%s)", errno_name(e));
    return refused(ctx, why);
  }
  BinaryKept* k = (BinaryKept*)calloc(1, sizeof(BinaryKept));
  k->part = part;
  k->fd = fd;
  PNError* err = NULL;
  struct stat st;
  struct stat named;
  if (0 != fstat(fd, &st) || !S_ISREG(st.st_mode) || 1 != st.st_nlink || geteuid() != st.st_uid) {
    err = refused(ctx, "its partial file is not a file of this download alone");
  } else if (0 != lstat(part, &named) || S_ISLNK(named.st_mode) ||
             !same_file(named.st_dev, named.st_ino, st.st_dev, st.st_ino)) {
    // Where the open cannot refuse a link, the name is held to the file
    // that was opened.
    err = refused(ctx, "its partial file is not a file of this download alone");
  } else if ((int64_t)st.st_size != token->offset) {
    char why[128];
    snprintf(why, sizeof(why), "its partial file holds %lld bytes, not %lld",
      (long long)st.st_size, (long long)token->offset);
    err = refused(ctx, why);
  }
  if (NULL == err) {
    int flags = fcntl(fd, F_GETFL);
    if (0 <= flags) fcntl(fd, F_SETFL, flags & ~O_NONBLOCK);
    k->dev = st.st_dev;
    k->ino = st.st_ino;
    k->size = (int64_t)st.st_size;
    k->hash = sha2_new("sha-256");
    uint8_t* buf = (uint8_t*)malloc(CHUNK);
    for (int64_t at = 0; at < k->size;) {
      size_t want = k->size - at < CHUNK ? (size_t)(k->size - at) : CHUNK;
      ssize_t got = pread(fd, buf, want, (off_t)at);
      if (got < 0 && EINTR == errno) continue;
      if (got <= 0) break;
      sha2_update(k->hash, buf, (size_t)got);
      at += got;
    }
    free(buf);
    char* sum = digest_of(k->hash);
    bool same = NULL != token->sha256 && 0 == strcmp(sum, token->sha256);
    free(sum);
    if (!same) err = refused(ctx, "its partial file does not hold the bytes it was kept with");
  }
  if (NULL != err) {
    release(k);
    return err;
  }
  *out = k;
  return NULL;
}

typedef struct {
  Context* ctx;
  char* file;
  char* part;
  int fd;
  bool overwrite;
  bool resumed;
  dev_t dev;
  ino_t ino;
  int64_t position;
  Sha2* hash;
} FileSink;

static void sink_free(FileSink* s) {
  if (0 <= s->fd) close(s->fd);
  if (NULL != s->hash) {
    uint8_t out[64];
    sha2_finish(s->hash, out);
  }
  free(s->file);
  free(s->part);
  free(s);
}

static ssize_t write_at(int fd, const uint8_t* buf, size_t len, int64_t at) {
  if (NULL != binary_file_write) return (ssize_t)binary_file_write(fd, buf, len, at);
  return pwrite(fd, buf, len, (off_t)at);
}

static int truncate_to(int fd, int64_t len) {
  if (NULL != binary_file_truncate) return binary_file_truncate(fd, len);
  return ftruncate(fd, (off_t)len);
}

static int sync_fd(int fd) {
  if (NULL != binary_file_sync) return binary_file_sync(fd);
  return fsync(fd);
}

static int close_fd(int fd) {
  if (NULL != binary_file_close) return binary_file_close(fd);
  return close(fd);
}

// Positioned writes: the partial is written where the sink says, whatever a
// handle's offset.
static PNError* sink_write(void* state, const uint8_t* chunk, size_t len) {
  FileSink* s = (FileSink*)state;
  const uint8_t* at = chunk;
  size_t left = len;
  int64_t start = s->position;
  while (0 < left) {
    ssize_t n = write_at(s->fd, at, left, s->position);
    if (n < 0 && EINTR == errno) continue;
    if (n <= 0) {
      int e = n < 0 ? errno : EIO;
      // A chunk is kept whole or not at all; a partial that cannot be cut
      // back keeps the position of what it holds.
      if (start < s->position && 0 == truncate_to(s->fd, start)) s->position = start;
      return failed(s->ctx, "binary_path_refused", "The download cannot be written", e);
    }
    at += n;
    left -= (size_t)n;
    s->position += n;
  }
  sha2_update(s->hash, chunk, len);
  return NULL;
}

// Only the file this sink wrote is ever moved into place or removed.
static bool ours(FileSink* s, const char* path) {
  struct stat st;
  return 0 == lstat(path, &st) && S_ISREG(st.st_mode) &&
    same_file(st.st_dev, st.st_ino, s->dev, s->ino);
}

static PNError* replaced(FileSink* s) {
  return context_make_error(s->ctx, s->resumed ? "binary_resume_invalid" : "binary_path_refused",
    "The partial file was replaced while it was written.");
}

// Where a hard link cannot be made, check and rename: the gap between the
// two is the fallback's, as the ts plugin's.
static PNError* move(FileSink* s) {
  struct stat st;
  if (s->overwrite) {
    if (0 == lstat(s->file, &st) && (S_ISLNK(st.st_mode) || !S_ISREG(st.st_mode))) {
      return context_make_error(s->ctx, "binary_path_refused", "The destination became a link "
        "or a directory.");
    }
    return 0 == rename(s->part, s->file) ? NULL
      : failed(s->ctx, "binary_path_refused", "The download cannot be moved into place", errno);
  }
  if (0 == link(s->part, s->file)) {
    unlink(s->part);
    return NULL;
  }
  if (EEXIST == errno) return exists(s->ctx);
  if (EPERM != errno && ENOTSUP != errno && EXDEV != errno && ENOSYS != errno && EACCES != errno) {
    return failed(s->ctx, "binary_path_refused", "The download cannot be moved into place", errno);
  }
  if (0 == lstat(s->file, &st)) return exists(s->ctx);
  return 0 == rename(s->part, s->file) ? NULL
    : failed(s->ctx, "binary_path_refused", "The download cannot be moved into place", errno);
}

static PNError* place(FileSink* s) {
  if (!ours(s, s->part)) return replaced(s);
  PNError* err = move(s);
  if (NULL != err) return err;
  if (!ours(s, s->file)) {
    unlink(s->file);
    return replaced(s);
  }
  return NULL;
}

// A close that fails has still let the descriptor go.
static PNError* sink_commit(void* state) {
  FileSink* s = (FileSink*)state;
  PNError* err = 0 == sync_fd(s->fd) ? NULL
    : failed(s->ctx, "binary_path_refused", "The download cannot be written", errno);
  int closed = close_fd(s->fd);
  int reason = errno;
  s->fd = -1;
  if (NULL == err && 0 != closed) {
    err = failed(s->ctx, "binary_path_refused", "The download cannot be written", reason);
  }
  if (NULL == err) err = place(s);
  if (NULL != err && ours(s, s->part)) unlink(s->part);
  sink_free(s);
  return err;
}

static void sink_abort(void* state) {
  FileSink* s = (FileSink*)state;
  if (0 <= s->fd) close(s->fd);
  s->fd = -1;
  if (ours(s, s->part)) unlink(s->part);
  sink_free(s);
}

static void sink_keep(void* state) {
  FileSink* s = (FileSink*)state;
  fsync(s->fd);
  sink_free(s);
}

static const char* sink_part(void* state) {
  return base_of(((FileSink*)state)->part);
}

static int64_t sink_size(void* state) {
  return ((FileSink*)state)->position;
}

static PNError* sink_truncate(void* state) {
  FileSink* s = (FileSink*)state;
  if (0 != truncate_to(s->fd, 0)) {
    return failed(s->ctx, "binary_path_refused", "The download cannot be written", errno);
  }
  s->position = 0;
  uint8_t out[64];
  sha2_finish(s->hash, out);
  s->hash = sha2_new("sha-256");
  return NULL;
}

// The partial's bytes so far, for a digest carried over from a token.
static PNError* sink_read(void* state, void (*each)(void* user, const uint8_t* chunk, size_t len),
                          void* user) {
  FileSink* s = (FileSink*)state;
  uint8_t* buf = (uint8_t*)malloc(CHUNK);
  PNError* err = NULL;
  for (int64_t at = 0; at < s->position;) {
    size_t want = s->position - at < CHUNK ? (size_t)(s->position - at) : CHUNK;
    ssize_t got = pread(s->fd, buf, want, (off_t)at);
    if (got < 0 && EINTR == errno) continue;
    if (got <= 0) {
      err = failed(s->ctx, "binary_path_refused", "The partial file cannot be read",
        got < 0 ? errno : EIO);
      break;
    }
    each(user, buf, (size_t)got);
    at += got;
  }
  free(buf);
  return err;
}

static char* sink_sha256(void* state) {
  return digest_of(((FileSink*)state)->hash);
}

// A part file beside the destination, owner-only and created afresh, or a
// kept partial already opened, which it takes. A running SHA-256 of what it
// holds binds a token.
static PNError* sink(Context* ctx, const char* file, bool overwrite, BinaryKept* kept,
                     BinarySink* out) {
  FileSink* s = (FileSink*)calloc(1, sizeof(FileSink));
  s->ctx = ctx;
  s->file = strdup(file);
  s->overwrite = overwrite;
  s->fd = -1;
  if (NULL != kept) {
    s->resumed = true;
    s->part = kept->part;
    s->fd = kept->fd;
    s->dev = kept->dev;
    s->ino = kept->ino;
    s->position = kept->size;
    s->hash = kept->hash;
    kept->part = NULL;
    kept->fd = -1;
    kept->hash = NULL;
  } else {
    char hex[17];
    random_hex(hex);
    const char* base = base_of(file);
    size_t dirlen = (size_t)(base - file);
    size_t n = strlen(file) + 32;
    s->part = (char*)malloc(n);
    int cut = (int)transfer_cut_utf8(base, PART_BASE);
    snprintf(s->part, n, "%.*s.%.*s.%s.part", (int)dirlen, file, cut, base, hex);
    s->fd = open(s->part, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    struct stat st;
    if (s->fd < 0 || 0 != fstat(s->fd, &st)) {
      int e = errno;
      if (0 <= s->fd) unlink(s->part);
      sink_free(s);
      return failed(ctx, "binary_path_refused", "The partial file cannot be created", e);
    }
    s->dev = st.st_dev;
    s->ino = st.st_ino;
    s->hash = sha2_new("sha-256");
  }
  out->state = s;
  out->write = sink_write;
  out->commit = sink_commit;
  out->abort = sink_abort;
  out->keep = sink_keep;
  out->part = sink_part;
  out->size = sink_size;
  out->truncate = sink_truncate;
  out->read = sink_read;
  out->sha256 = sink_sha256;
  return NULL;
}

#else

static PNError* unsupported(Context* ctx, const char* code) {
  return context_make_error(ctx, code, "The fs plugin needs POSIX files, which this platform "
    "does not have.");
}

static BinarySource path_source(Context* ctx, const char* path, const char* name,
                                const char* type, PNError** err) {
  (void)path;
  *err = unsupported(ctx, "binary_source_refused");
  return binary_bytes(NULL, 0, name, type);
}

static char* target(Context* ctx, const char* path, bool overwrite, PNError** err) {
  (void)path; (void)overwrite;
  *err = unsupported(ctx, "binary_path_refused");
  return NULL;
}

static char* directory(Context* ctx, const char* dir, PNError** err) {
  (void)dir;
  *err = unsupported(ctx, "binary_path_refused");
  return NULL;
}

static char* inside(Context* ctx, const char* dir, const char* name, PNError** err) {
  (void)dir; (void)name;
  *err = unsupported(ctx, "binary_path_refused");
  return NULL;
}

static PNError* sink(Context* ctx, const char* file, bool overwrite, BinaryKept* kept,
                     BinarySink* out) {
  (void)file; (void)overwrite; (void)kept; (void)out;
  return unsupported(ctx, "binary_path_refused");
}

static PNError* resume_part(Context* ctx, const char* file, const BinaryResumeToken* token,
                            BinaryKept** out) {
  (void)file; (void)token;
  *out = NULL;
  return unsupported(ctx, "binary_resume_invalid");
}

static void release(BinaryKept* kept) {
  (void)kept;
}

#endif

static const BinaryPlugin FS_PLUGIN = {
  .name = "fs",
  .path_source = path_source,
  .target = target,
  .directory = directory,
  .inside = inside,
  .sink = sink,
  .resume_part = resume_part,
  .release = release,
};

void* binary_fs_plugin(void) {
  return (void*)&FS_PLUGIN;
}
