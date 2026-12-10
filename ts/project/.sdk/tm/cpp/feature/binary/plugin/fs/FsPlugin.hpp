// The binary feature's fs plugin (mirrors FsPlugin.ts): the only code in
// this SDK that opens a file. A path source named in code, the checks on a
// destination, and the atomic sink: a part file created exclusively with
// mode 0600, hard-linked into place, never written through a link.
//
// POSIX calls only: on Windows every entry refuses, and the SDK still builds.

#ifndef SDK_FEATURE_BINARY_FS_PLUGIN_HPP
#define SDK_FEATURE_BINARY_FS_PLUGIN_HPP

#include <cstdio>
#include <memory>
#include <optional>
#include <random>
#include <string>

#include "../../BinaryFeature.hpp"
#include "../../../../utility/sha2.hpp"

#if !defined(_WIN32)
#include <cerrno>
#include <climits>
#include <cstdlib>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#if defined(__linux__)
#include <sys/random.h>
#endif
#ifndef O_NOFOLLOW
#define O_NOFOLLOW 0
#endif
#ifndef O_NONBLOCK
#define O_NONBLOCK 0
#endif
#endif

namespace sdk {

#if !defined(_WIN32)

namespace binaryfs {

constexpr std::size_t CHUNK = 65536;

// An errno by its name: a platform message would carry the path.
inline const char* errnoName(int e) {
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
inline SdkErrorPtr failed(const CtxPtr& ctx, const std::string& code, const std::string& what, int e) {
  return ctx->makeError(code, what + " (" + errnoName(e) + ").");
}

inline SdkErrorPtr changed(const CtxPtr& ctx) {
  return ctx->makeError("binary_source_refused", "The file given to binary.path() changed size "
    "since it was named.");
}

inline SdkErrorPtr notNamed(const CtxPtr& ctx) {
  return ctx->makeError("binary_source_refused", "The path given to binary.path() is no longer "
    "the file it named.");
}

class PathReader : public BinaryReader {
public:
  std::string path;
  int fd = -1;
  int64_t left = 0;
  dev_t dev = 0;
  ino_t ino = 0;

  ~PathReader() override { close(); }

  // Opened without blocking, and the open file is what is checked: a regular
  // file, the one the source named, of the size it had.
  void start(const CtxPtr& ctx) override {
    close();
    struct stat st;
    if (0 == stat(path.c_str(), &st) && !S_ISREG(st.st_mode)) throw notNamed(ctx);
    fd = ::open(path.c_str(), O_RDONLY | O_NONBLOCK);
    if (fd < 0) throw failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be opened", errno);
    if (0 != fstat(fd, &st)) {
      int e = errno;
      close();
      throw failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be read", e);
    }
    if (!S_ISREG(st.st_mode) || st.st_dev != dev || st.st_ino != ino) {
      close();
      throw notNamed(ctx);
    }
    if (static_cast<int64_t>(st.st_size) != size) {
      close();
      throw changed(ctx);
    }
    int flags = fcntl(fd, F_GETFL);
    if (0 <= flags) fcntl(fd, F_SETFL, flags & ~O_NONBLOCK);
    left = size;
  }

  void startAt(const CtxPtr& ctx, int64_t offset) override {
    start(ctx);
    if (0 == offset) return;
    if (offset < 0 || size < offset || static_cast<off_t>(offset) != lseek(fd, static_cast<off_t>(offset), SEEK_SET)) {
      int e = errno;
      close();
      throw failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be read", e);
    }
    left = size - offset;
  }

  std::string read(const CtxPtr& ctx) override {
    if (0 == left) return std::string();
    std::string buf(static_cast<std::size_t>(std::min<int64_t>(left, CHUNK)), '\0');
    ssize_t got;
    do {
      got = ::read(fd, &buf[0], buf.size());
    } while (got < 0 && EINTR == errno);
    if (got < 0) throw failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be read", errno);
    if (0 == got) throw changed(ctx);
    left -= got;
    buf.resize(static_cast<std::size_t>(got));
    return buf;
  }

  void close() override {
    if (0 <= fd) ::close(fd);
    fd = -1;
  }
};

inline std::string baseOf(const std::string& path) {
  std::size_t at = path.find_last_of('/');
  return std::string::npos == at ? path : path.substr(at + 1);
}

inline SdkErrorPtr exists(const CtxPtr& ctx) {
  return ctx->makeError("binary_exists", "The destination exists; pass overwrite: true to replace it.");
}

inline std::string absolute(const std::string& path) {
  if (!path.empty() && '/' == path[0]) return path;
  char cwd[PATH_MAX];
  if (nullptr == getcwd(cwd, sizeof(cwd))) return path;
  return std::string(cwd) + "/" + path;
}

// The base name as it sits inside a partial's name: at most 232 bytes, cut
// at a character boundary, so the partial's name fits where the
// destination's does.
inline std::string partBase(const std::string& base) {
  return util::cutUtf8(base, 232);
}

// The start of every partial's name of a destination.
inline std::string partPrefix(const std::string& file) {
  return "." + partBase(baseOf(file)) + ".";
}

inline std::string dirOf(const std::string& file) {
  std::size_t at = file.find_last_of('/');
  return std::string::npos == at ? std::string() : file.substr(0, at + 1);
}

inline std::string partName(const std::string& file) {
  unsigned char bytes[8];
#if defined(__linux__)
  if (static_cast<ssize_t>(sizeof(bytes)) != getrandom(bytes, sizeof(bytes), 0)) {
    std::random_device rd;
    for (auto& b : bytes) b = static_cast<unsigned char>(rd());
  }
#else
  arc4random_buf(bytes, sizeof(bytes));
#endif
  char hex[17];
  for (std::size_t i = 0; i < sizeof(bytes); i++) std::snprintf(hex + 2 * i, 3, "%02x", bytes[i]);
  return dirOf(file) + partPrefix(file) + hex + ".part";
}

// The random hex a partial name ends in, and `.part`, after the prefix.
inline bool partTail(const std::string& tail) {
  if (21 != tail.size() || 0 != tail.compare(16, 5, ".part")) return false;
  for (std::size_t i = 0; i < 16; i++) {
    char c = tail[i];
    if (!(('0' <= c && c <= '9') || ('a' <= c && c <= 'f'))) return false;
  }
  return true;
}

// A platform with no inode answers 0, which counts as the same file.
inline bool sameFile(const struct stat& a, dev_t dev, ino_t ino) {
  return 0 == a.st_ino || 0 == ino || (a.st_dev == dev && a.st_ino == ino);
}

inline BinarySource pathSource(const CtxPtr& ctx, const std::string& path,
                               std::optional<std::string> name, std::optional<std::string> type) {
  if (path.empty()) throw ctx->makeError("binary_source_refused", "binary.path() takes the path of a file.");
  struct stat st;
  if (0 != stat(path.c_str(), &st)) {
    throw failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be opened", errno);
  }
  if (!S_ISREG(st.st_mode)) {
    throw ctx->makeError("binary_source_refused", "The path given to binary.path() is not a file.");
  }
  auto r = std::make_shared<PathReader>();
  r->kind = "path";
  r->size = static_cast<int64_t>(st.st_size);
  r->replayable = true;
  r->path = path;
  r->dev = st.st_dev;
  r->ino = st.st_ino;
  BinarySource src = binary::bytes(std::string(), name ? name : std::optional<std::string>(baseOf(path)),
                                   std::move(type));
  src.reader = r;
  return src;
}

// The caller's destination, checked before any request: a link or a
// directory there is refused, and an existing file is kept unless overwrite.
inline std::string target(const CtxPtr& ctx, const std::string& path, bool overwrite) {
  if (path.empty()) throw ctx->makeError("binary_path_refused", "save() takes the path of the file to write.");
  std::string file = absolute(path);
  struct stat st;
  std::size_t slash = file.find_last_of('/');
  std::string parent = 0 == slash ? std::string("/") : file.substr(0, slash);
  if (0 != stat(parent.c_str(), &st)) {
    throw failed(ctx, "binary_path_refused", "The destination's directory cannot be used", errno);
  }
  if (!S_ISDIR(st.st_mode)) {
    throw ctx->makeError("binary_path_refused", "The destination's directory is not a directory.");
  }
  if (0 != lstat(file.c_str(), &st)) {
    if (ENOENT == errno) return file;
    throw failed(ctx, "binary_path_refused", "The destination cannot be inspected", errno);
  }
  if (S_ISLNK(st.st_mode) || !S_ISREG(st.st_mode)) {
    throw ctx->makeError("binary_path_refused", std::string("The destination is a ") +
      (S_ISLNK(st.st_mode) ? "link" : S_ISDIR(st.st_mode) ? "directory" : "special file") +
      ", which a download never writes through.");
  }
  if (!overwrite) throw exists(ctx);
  return file;
}

inline std::string directory(const CtxPtr& ctx, const std::string& dir) {
  char real[PATH_MAX];
  struct stat st;
  if (nullptr != realpath(dir.c_str(), real) && 0 == stat(real, &st) && S_ISDIR(st.st_mode)) {
    return real;
  }
  throw ctx->makeError("binary_path_refused", "saveInto() takes an existing directory.");
}

// A name joined to the directory, which the result must stay inside.
inline std::string inside(const CtxPtr& ctx, const std::string& dir, const std::string& name) {
  if (name.empty() || "." == name || ".." == name || std::string::npos != name.find('/')) {
    throw ctx->makeError("binary_path_refused", "The file name does not stay inside the directory.");
  }
  return dir + "/" + name;
}

// Where a hard link cannot be made, check and rename: the gap between the
// two is the fallback's, as the ts plugin's.
inline void move(const CtxPtr& ctx, const std::string& part, const std::string& file, bool overwrite) {
  struct stat st;
  if (overwrite) {
    if (0 == lstat(file.c_str(), &st) && (S_ISLNK(st.st_mode) || !S_ISREG(st.st_mode))) {
      throw ctx->makeError("binary_path_refused", "The destination became a link or a directory.");
    }
    if (0 != rename(part.c_str(), file.c_str())) {
      throw failed(ctx, "binary_path_refused", "The download cannot be moved into place", errno);
    }
    return;
  }
  if (0 == link(part.c_str(), file.c_str())) {
    unlink(part.c_str());
    return;
  }
  if (EEXIST == errno) throw exists(ctx);
  if (EPERM != errno && ENOTSUP != errno && EXDEV != errno && ENOSYS != errno && EACCES != errno) {
    throw failed(ctx, "binary_path_refused", "The download cannot be moved into place", errno);
  }
  if (0 == lstat(file.c_str(), &st)) throw exists(ctx);
  if (0 != rename(part.c_str(), file.c_str())) {
    throw failed(ctx, "binary_path_refused", "The download cannot be moved into place", errno);
  }
}

inline int syncFd(int fd) {
  if (binaryFileSync) return binaryFileSync(fd);
  return fsync(fd);
}

inline int closeFd(int fd) {
  if (binaryFileClose) return binaryFileClose(fd);
  return ::close(fd);
}

// An open partial: its descriptor (-1 once closed), its identity, and a
// running SHA-256 of what it holds.
struct Partial {
  int fd = -1;
  std::string part;
  dev_t dev = 0;
  ino_t ino = 0;
  int64_t position = 0;
  sha2::Sha hash;

  ~Partial() { close(); }

  // The errno of a close that failed, else 0: the descriptor is gone either
  // way.
  int close() {
    int e = 0 <= fd && 0 != closeFd(fd) ? errno : 0;
    fd = -1;
    return e;
  }
};

inline ssize_t writeAt(int fd, const char* buf, std::size_t len, int64_t at) {
  if (binaryFileWrite) return static_cast<ssize_t>(binaryFileWrite(fd, buf, len, at));
  return pwrite(fd, buf, len, static_cast<off_t>(at));
}

inline int truncateTo(int fd, int64_t len) {
  if (binaryFileTruncate) return binaryFileTruncate(fd, len);
  return ftruncate(fd, static_cast<off_t>(len));
}

inline sha2::Sha freshHash() { return *sha2::sha_new("sha-256"); }

inline std::string digestOf(const sha2::Sha& hash) {
  sha2::Sha copy = hash;
  return sha2::sha_finish(&copy);
}

inline SdkErrorPtr refusedToken(const CtxPtr& ctx, const std::string& why) {
  return ctx->makeError("binary_resume_invalid", "The resume token does not fit this download: " +
    why + ".");
}

// The partial a resume token names, opened before any request and checked
// on the open descriptor: this destination's own, never through a link, a
// regular file with one name, of the process's user, holding exactly the
// bytes the token binds. Everything after uses the descriptor.
inline BinaryKeptPtr resumePart(const CtxPtr& ctx, const std::string& file, const BinaryResumeToken& token) {
  const std::string& name = token.part;
  std::string prefix = partPrefix(file);
  if (0 != name.compare(0, prefix.size(), prefix) || name.size() < prefix.size() ||
      !partTail(name.substr(prefix.size()))) {
    throw refusedToken(ctx, "it names no partial file of this destination");
  }
  auto p = std::make_shared<Partial>();
  p->part = dirOf(file) + name;
  p->fd = ::open(p->part.c_str(), O_RDWR | O_NOFOLLOW);
  if (p->fd < 0) {
    throw refusedToken(ctx, std::string("its partial file cannot be opened (") + errnoName(errno) + ")");
  }
  struct stat st;
  if (0 != fstat(p->fd, &st) || !S_ISREG(st.st_mode) || 1 != st.st_nlink || getuid() != st.st_uid) {
    throw refusedToken(ctx, "its partial file is not a file of this download alone");
  }
  // Where the open cannot refuse a link, the name is held to the file
  // that was opened.
  struct stat named;
  if (0 != lstat(p->part.c_str(), &named) || S_ISLNK(named.st_mode) || !sameFile(named, st.st_dev, st.st_ino)) {
    throw refusedToken(ctx, "its partial file is not a file of this download alone");
  }
  if (static_cast<int64_t>(st.st_size) != token.offset) {
    throw refusedToken(ctx, "its partial file holds " + std::to_string(static_cast<int64_t>(st.st_size)) +
      " bytes, not " + std::to_string(token.offset));
  }
  p->dev = st.st_dev;
  p->ino = st.st_ino;
  p->hash = freshHash();
  std::string buf(CHUNK, '\0');
  for (int64_t at = 0; at < token.offset;) {
    ssize_t got = pread(p->fd, &buf[0], static_cast<std::size_t>(std::min<int64_t>(CHUNK, token.offset - at)),
                        static_cast<off_t>(at));
    if (got < 0 && EINTR == errno) continue;
    if (got <= 0) throw refusedToken(ctx, "its partial file does not hold the bytes it was kept with");
    sha2::sha_update(&p->hash, reinterpret_cast<const uint8_t*>(buf.data()), static_cast<std::size_t>(got));
    at += got;
  }
  if (digestOf(p->hash) != token.sha256) {
    throw refusedToken(ctx, "its partial file does not hold the bytes it was kept with");
  }
  p->position = token.offset;
  auto kept = std::make_shared<BinaryKept>();
  kept->part = name;
  kept->state = p;
  kept->close = [p]() { p->close(); };
  return kept;
}

// A part file beside the destination, owner-only and created afresh, or a
// kept partial already opened; moved into place whole, removed, or kept for
// a later resume. Writes are positioned, so the offset is the sink's own.
inline BinarySink sink(const CtxPtr& ctx, const std::string& file, bool overwrite,
                       const BinaryKeptPtr& kept) {
  std::shared_ptr<Partial> p;
  if (kept) {
    p = std::static_pointer_cast<Partial>(kept->state);
  } else {
    p = std::make_shared<Partial>();
    p->part = partName(file);
    p->fd = ::open(p->part.c_str(), O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (p->fd < 0) throw failed(ctx, "binary_path_refused", "The partial file cannot be created", errno);
    struct stat st;
    if (0 != fstat(p->fd, &st)) {
      int e = errno;
      p->close();
      unlink(p->part.c_str());
      throw failed(ctx, "binary_path_refused", "The partial file cannot be created", e);
    }
    p->dev = st.st_dev;
    p->ino = st.st_ino;
    p->hash = freshHash();
  }
  bool resumed = static_cast<bool>(kept);
  std::string part = p->part;

  // Only the file this sink wrote is ever moved into place or removed.
  auto ours = [p](const std::string& path) {
    struct stat now;
    return 0 == lstat(path.c_str(), &now) && S_ISREG(now.st_mode) && sameFile(now, p->dev, p->ino);
  };
  auto replaced = [ctx, resumed]() {
    return ctx->makeError(resumed ? "binary_resume_invalid" : "binary_path_refused",
      "The partial file was replaced while it was written.");
  };
  auto writing = [ctx](int e) {
    return failed(ctx, "binary_path_refused", "The download cannot be written", e);
  };

  BinarySink s;
  s.part = [part]() { return baseOf(part); };
  s.size = [p]() { return p->position; };
  s.write = [p, writing](const std::string& chunk) {
    const char* at = chunk.data();
    std::size_t n = chunk.size();
    int64_t start = p->position;
    while (0 < n) {
      ssize_t w = writeAt(p->fd, at, n, p->position);
      if (w < 0 && EINTR == errno) continue;
      if (w <= 0) {
        int e = w < 0 ? errno : EIO;
        // A chunk is kept whole or not at all; a partial that cannot be cut
        // back keeps the position of what it holds.
        if (start < p->position && 0 == truncateTo(p->fd, start)) p->position = start;
        throw writing(e);
      }
      at += w;
      n -= static_cast<std::size_t>(w);
      p->position += w;
    }
    sha2::sha_update(&p->hash, reinterpret_cast<const uint8_t*>(chunk.data()), chunk.size());
  };
  s.truncate = [p, writing]() {
    if (0 != truncateTo(p->fd, 0)) throw writing(errno);
    p->position = 0;
    p->hash = freshHash();
  };
  s.sha256 = [p]() { return digestOf(p->hash); };
  s.read = [p, writing](const std::function<void(const std::string&)>& fn) {
    std::string buf(CHUNK, '\0');
    for (int64_t at = 0; at < p->position;) {
      ssize_t got = pread(p->fd, &buf[0], static_cast<std::size_t>(std::min<int64_t>(CHUNK, p->position - at)),
                          static_cast<off_t>(at));
      if (got < 0 && EINTR == errno) continue;
      if (got <= 0) throw writing(got < 0 ? errno : EIO);
      fn(buf.substr(0, static_cast<std::size_t>(got)));
      at += got;
    }
  };
  s.keep = [p]() {
    if (0 <= p->fd) fsync(p->fd);
    p->close();
  };
  s.commit = [ctx, p, part, file, overwrite, ours, replaced, writing]() {
    int synced = 0 == syncFd(p->fd) ? 0 : errno;
    int closed = p->close();
    try {
      if (0 != synced) throw writing(synced);
      if (0 != closed) throw writing(closed);
      if (!ours(part)) throw replaced();
      move(ctx, part, file, overwrite);
      if (!ours(file)) {
        unlink(file.c_str());
        throw replaced();
      }
    } catch (...) {
      if (ours(part)) unlink(part.c_str());
      throw;
    }
  };
  s.abort = [p, part, ours]() {
    p->close();
    if (ours(part)) unlink(part.c_str());
  };
  return s;
}

} // namespace binaryfs

inline std::shared_ptr<BinaryPlugin> binaryFsPlugin() {
  auto p = std::make_shared<BinaryPlugin>();
  p->name = "fs";
  p->pathSource = binaryfs::pathSource;
  p->target = binaryfs::target;
  p->directory = binaryfs::directory;
  p->inside = binaryfs::inside;
  p->sink = binaryfs::sink;
  p->resumePart = binaryfs::resumePart;
  return p;
}

#else

inline std::shared_ptr<BinaryPlugin> binaryFsPlugin() {
  auto p = std::make_shared<BinaryPlugin>();
  p->name = "fs";
  auto refuse = [](const CtxPtr& ctx, const char* code) {
    return ctx->makeError(code, "The fs plugin needs POSIX files, which this platform does not have.");
  };
  p->pathSource = [refuse](const CtxPtr& ctx, const std::string&, std::optional<std::string>,
                           std::optional<std::string>) -> BinarySource {
    throw refuse(ctx, "binary_source_refused");
  };
  p->target = [refuse](const CtxPtr& ctx, const std::string&, bool) -> std::string {
    throw refuse(ctx, "binary_path_refused");
  };
  p->directory = [refuse](const CtxPtr& ctx, const std::string&) -> std::string {
    throw refuse(ctx, "binary_path_refused");
  };
  p->inside = [refuse](const CtxPtr& ctx, const std::string&, const std::string&) -> std::string {
    throw refuse(ctx, "binary_path_refused");
  };
  p->sink = [refuse](const CtxPtr& ctx, const std::string&, bool, const BinaryKeptPtr&) -> BinarySink {
    throw refuse(ctx, "binary_path_refused");
  };
  p->resumePart = [refuse](const CtxPtr& ctx, const std::string&, const BinaryResumeToken&) -> BinaryKeptPtr {
    throw refuse(ctx, "binary_resume_invalid");
  };
  return p;
}

#endif

} // namespace sdk

#endif // SDK_FEATURE_BINARY_FS_PLUGIN_HPP
