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
  std::size_t at = file.find_last_of('/');
  std::string dir = std::string::npos == at ? std::string() : file.substr(0, at + 1);
  return dir + "." + partBase(baseOf(file)) + "." + hex + ".part";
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
inline void place(const CtxPtr& ctx, const std::string& part, const std::string& file, bool overwrite) {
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

// A part file beside the destination, owner-only and created afresh.
inline BinarySink sink(const CtxPtr& ctx, const std::string& file, bool overwrite) {
  std::string part = partName(file);
  int fd = ::open(part.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
  if (fd < 0) throw failed(ctx, "binary_path_refused", "The partial file cannot be created", errno);
  auto handle = std::make_shared<int>(fd);
  BinarySink s;
  s.write = [ctx, handle](const std::string& chunk) {
    const char* p = chunk.data();
    std::size_t n = chunk.size();
    while (0 < n) {
      ssize_t w = ::write(*handle, p, n);
      if (w < 0 && EINTR == errno) continue;
      if (w <= 0) {
        throw failed(ctx, "binary_path_refused", "The download cannot be written", w < 0 ? errno : EIO);
      }
      p += w;
      n -= static_cast<std::size_t>(w);
    }
  };
  s.commit = [ctx, handle, part, file, overwrite]() {
    int synced = 0 == fsync(*handle) ? 0 : errno;
    ::close(*handle);
    *handle = -1;
    try {
      if (0 != synced) throw failed(ctx, "binary_path_refused", "The download cannot be written", synced);
      place(ctx, part, file, overwrite);
    } catch (...) {
      unlink(part.c_str());
      throw;
    }
  };
  s.abort = [handle, part]() {
    if (0 <= *handle) ::close(*handle);
    *handle = -1;
    unlink(part.c_str());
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
  p->sink = [refuse](const CtxPtr& ctx, const std::string&, bool) -> BinarySink {
    throw refuse(ctx, "binary_path_refused");
  };
  return p;
}

#endif

} // namespace sdk

#endif // SDK_FEATURE_BINARY_FS_PLUGIN_HPP
