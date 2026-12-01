// The binary feature's fs plugin (mirrors FsPlugin.ts): the only code in
// this SDK that opens a file. A path source named in code, the checks on a
// destination, and the atomic sink: a part file created exclusively with
// mode 0600, hard-linked into place, never written through a link.
//
// POSIX calls only: on Windows every entry refuses, and the SDK still builds.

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

static size_t path_read(BinaryReader* r, Context* ctx, uint8_t* buf, size_t n, PNError** err) {
  PathReader* p = (PathReader*)r;
  *err = NULL;
  if (0 == p->left) return 0;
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

typedef struct {
  Context* ctx;
  char* file;
  char* part;
  int fd;
  bool overwrite;
} FileSink;

static void sink_free(FileSink* s) {
  free(s->file);
  free(s->part);
  free(s);
}

static PNError* sink_write(void* state, const uint8_t* chunk, size_t len) {
  FileSink* s = (FileSink*)state;
  while (0 < len) {
    ssize_t n = write(s->fd, chunk, len);
    if (n < 0 && EINTR == errno) continue;
    if (n <= 0) {
      return failed(s->ctx, "binary_path_refused", "The download cannot be written",
        n < 0 ? errno : EIO);
    }
    chunk += n;
    len -= (size_t)n;
  }
  return NULL;
}

// Where a hard link cannot be made, check and rename: the gap between the
// two is the fallback's, as the ts plugin's.
static PNError* place(FileSink* s) {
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

static PNError* sink_commit(void* state) {
  FileSink* s = (FileSink*)state;
  PNError* err = 0 == fsync(s->fd) ? NULL
    : failed(s->ctx, "binary_path_refused", "The download cannot be written", errno);
  close(s->fd);
  s->fd = -1;
  if (NULL == err) err = place(s);
  if (NULL != err) unlink(s->part);
  sink_free(s);
  return err;
}

static void sink_abort(void* state) {
  FileSink* s = (FileSink*)state;
  if (0 <= s->fd) close(s->fd);
  unlink(s->part);
  sink_free(s);
}

// The base name as it sits inside a partial's name: at most PART_BASE bytes,
// cut at a character boundary, so the partial's name fits where the
// destination's does.
#define PART_BASE 232

// A part file beside the destination, owner-only and created afresh.
static PNError* sink(Context* ctx, const char* file, bool overwrite, BinarySink* out) {
  FileSink* s = (FileSink*)calloc(1, sizeof(FileSink));
  s->ctx = ctx;
  s->file = strdup(file);
  s->overwrite = overwrite;
  char hex[17];
  random_hex(hex);
  const char* base = base_of(file);
  size_t dirlen = (size_t)(base - file);
  size_t n = strlen(file) + 32;
  s->part = (char*)malloc(n);
  int kept = (int)transfer_cut_utf8(base, PART_BASE);
  snprintf(s->part, n, "%.*s.%.*s.%s.part", (int)dirlen, file, kept, base, hex);
  s->fd = open(s->part, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
  if (s->fd < 0) {
    int e = errno;
    sink_free(s);
    return failed(ctx, "binary_path_refused", "The partial file cannot be created", e);
  }
  out->state = s;
  out->write = sink_write;
  out->commit = sink_commit;
  out->abort = sink_abort;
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

static PNError* sink(Context* ctx, const char* file, bool overwrite, BinarySink* out) {
  (void)file; (void)overwrite; (void)out;
  return unsupported(ctx, "binary_path_refused");
}

#endif

static const BinaryPlugin FS_PLUGIN = {
  "fs", NULL, path_source, target, directory, inside, sink, NULL,
};

void* binary_fs_plugin(void) {
  return (void*)&FS_PLUGIN;
}
