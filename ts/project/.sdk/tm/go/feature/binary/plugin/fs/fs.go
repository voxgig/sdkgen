// Package fs is the binary feature's fs plugin: path sources, and the files
// a download is saved into. It is the only code in the SDK that opens a
// file, and imports nothing of the SDK but the calls it writes through, since
// the generated config imports it.
package fs

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"hash"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"unicode/utf8"

	"GOMODULE/internal/feature/binary/filecall"
)

// A refusal with the SDK error code the feature raises it under. A file
// system failure keeps its platform error as the cause, which the SDK names
// by its errno alone: its text holds the path.
type Refusal struct {
	Code  string
	Msg   string
	Cause error
}

func (r *Refusal) Error() string      { return r.Msg }
func (r *Refusal) BinaryCode() string { return r.Code }
func (r *Refusal) BinaryCause() error { return r.Cause }

func failed(code string, what string, err error) error {
	return &Refusal{Code: code, Msg: what, Cause: err}
}

type plugin struct{}

// Plugin is the definition the generated config lists for the binary feature.
var Plugin = plugin{}

func (plugin) PluginName() string {
	return "fs"
}

// A local file the caller named in their own code. The only reader of a
// path in the SDK: a string anywhere else is content.
type Source struct {
	path  string
	size  int64
	name  string
	mtype string
	id    os.FileInfo
}

func (plugin) Source(value any, opts map[string]any) (any, error) {
	path, ok := value.(string)
	if !ok || "" == path {
		return nil, &Refusal{Code: "binary_source_refused", Msg: "Binary.Path() takes the path of a file."}
	}
	stat, err := os.Stat(path)
	if nil != err {
		return nil, &Refusal{Code: "binary_source_refused", Msg: "The file given to Binary.Path() cannot be read."}
	}
	if !stat.Mode().IsRegular() {
		return nil, &Refusal{Code: "binary_source_refused", Msg: "The path given to Binary.Path() is not a file."}
	}
	// Windows reads a file's identity by its name when it is first compared:
	// compared here, it is the file named now.
	os.SameFile(stat, stat)
	src := &Source{path: path, size: stat.Size(), name: filepath.Base(path), id: stat}
	if name, ok := opts["name"].(string); ok {
		src.name = name
	}
	src.mtype, _ = opts["type"].(string)
	return src, nil
}

func (s *Source) SourceKind() string        { return "path" }
func (s *Source) SourceName() string        { return s.name }
func (s *Source) SourceType() string        { return s.mtype }
func (s *Source) SourceSize() (int64, bool) { return s.size, true }
func (s *Source) Replayable() bool          { return true }
func (s *Source) Spent() bool               { return false }

// Neither the path nor the name: a size and a type alone.
func (s *Source) MarshalJSON() ([]byte, error) {
	desc := map[string]any{"binary$": "path", "size": s.size}
	if "" != s.mtype {
		desc["type"] = s.mtype
	}
	return json.Marshal(desc)
}

func changed() error {
	return &Refusal{Code: "binary_source_refused", Msg: "The file given to Binary.Path() changed size since it was named."}
}

// Exactly the file and the size taken at construction, or a refusal. The
// open never blocks, so a FIFO put in its place is refused rather than
// waited on, and what is checked is the file opened. Where the platform has
// no such flag (Windows) it is ignored, and the size still binds the source.
func (s *Source) Open() (io.ReadCloser, error) {
	return s.OpenAt(0)
}

func (s *Source) OpenAt(offset int64) (io.ReadCloser, error) {
	file, err := os.OpenFile(s.path, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if nil != err {
		return nil, failed("binary_source_refused", "The file given to Binary.Path() cannot be opened", err)
	}
	stat, err := file.Stat()
	if nil != err || !stat.Mode().IsRegular() || !os.SameFile(stat, s.id) {
		file.Close()
		return nil, &Refusal{Code: "binary_source_refused",
			Msg: "The path given to Binary.Path() is no longer the file it named."}
	}
	if stat.Size() != s.size {
		file.Close()
		return nil, changed()
	}
	if offset < 0 || s.size < offset {
		offset = s.size
	}
	if _, err := file.Seek(offset, io.SeekStart); nil != err {
		file.Close()
		return nil, failed("binary_source_refused", "The file given to Binary.Path() cannot be read", err)
	}
	return &exactReader{file: file, left: s.size - offset}, nil
}

type exactReader struct {
	file *os.File
	left int64
}

func (r *exactReader) Read(buf []byte) (int, error) {
	if 0 == r.left {
		return 0, io.EOF
	}
	if int64(len(buf)) > r.left {
		buf = buf[:r.left]
	}
	n, err := r.file.Read(buf)
	r.left -= int64(n)
	if io.EOF == err && 0 < r.left {
		return n, changed()
	}
	if io.EOF == err {
		err = nil
	}
	if nil != err {
		return n, failed("binary_source_refused", "The file given to Binary.Path() cannot be read", err)
	}
	return n, nil
}

func (r *exactReader) Close() error {
	return r.file.Close()
}

// The caller's destination, checked before any request: a link, a directory
// or a special file there is refused, and an existing file is kept unless
// overwrite.
func (plugin) Target(path string, overwrite bool) (string, error) {
	if "" == path {
		return "", &Refusal{Code: "binary_path_refused", Msg: "Save() takes the path of the file to write."}
	}
	file, err := filepath.Abs(path)
	if nil != err {
		return "", &Refusal{Code: "binary_path_refused", Msg: "The destination cannot be resolved."}
	}
	parent, err := os.Stat(filepath.Dir(file))
	if nil != err {
		return "", failed("binary_path_refused", "The destination's directory cannot be used", err)
	}
	if !parent.IsDir() {
		return "", &Refusal{Code: "binary_path_refused", Msg: "The destination's directory is not a directory."}
	}
	stat, err := os.Lstat(file)
	if errors.Is(err, os.ErrNotExist) {
		return file, nil
	}
	if nil != err {
		return "", failed("binary_path_refused", "The destination cannot be inspected", err)
	}
	if !stat.Mode().IsRegular() {
		what := "special file"
		if 0 != stat.Mode()&os.ModeSymlink {
			what = "link"
		} else if stat.IsDir() {
			what = "directory"
		}
		return "", &Refusal{Code: "binary_path_refused", Msg: "The destination is a " + what +
			", which a download never writes through."}
	}
	if !overwrite {
		return "", exists()
	}
	return file, nil
}

func exists() error {
	return &Refusal{Code: "binary_exists", Msg: "The destination exists; pass overwrite: true to replace it."}
}

func (plugin) Directory(dir string) (string, error) {
	real, err := filepath.EvalSymlinks(dir)
	if nil == err {
		real, err = filepath.Abs(real)
	}
	if nil == err {
		if stat, serr := os.Stat(real); nil == serr && stat.IsDir() {
			return real, nil
		}
	}
	return "", &Refusal{Code: "binary_path_refused", Msg: "SaveInto() takes an existing directory."}
}

// A name joined to the directory, which the result must stay inside.
func (plugin) Inside(dir string, name string) (string, error) {
	file := filepath.Join(dir, name)
	rel, err := filepath.Rel(dir, file)
	if nil != err || "." == rel || strings.HasPrefix(rel, "..") || filepath.IsAbs(rel) ||
		strings.ContainsRune(rel, filepath.Separator) {
		return "", &Refusal{Code: "binary_path_refused", Msg: "The file name does not stay inside the directory."}
	}
	return file, nil
}

// The longest prefix of text within max bytes, never inside a character.
// core.CutUTF8 is the same cut: this plugin imports nothing of the SDK.
func cutUTF8(text string, max int) string {
	if len(text) <= max {
		return text
	}
	end := max
	for 0 < end && !utf8.RuneStart(text[end]) {
		end--
	}
	return text[:end]
}

const chunkSize = 65536

// The start of every partial file of a destination.
func partPrefix(file string) string {
	return "." + cutUTF8(filepath.Base(file), 232) + "."
}

// What follows a destination's prefix in the name of its partial.
var partTailRe = regexp.MustCompile(`^[0-9a-f]{16}\.part$`)

// An idempotent close, shared by a kept partial and the sink that takes it.
type closer struct {
	handle *os.File
	once   sync.Once
	err    error
}

func (c *closer) Close() error {
	c.once.Do(func() { c.err = c.handle.Close() })
	return c.err
}

// A kept partial, opened and checked: what a sink continues.
type Kept struct {
	part   string
	handle *os.File
	id     os.FileInfo
	size   int64
	hash   hash.Hash
	close  *closer
}

func (k *Kept) Close() error {
	return k.close.Close()
}

// One name, and the process's own user. Where the platform reports no link
// count the content hash alone binds the partial.
func alone(links uint64, owned bool, err error) bool {
	if errors.Is(err, errors.ErrUnsupported) {
		return owned
	}
	return nil == err && 1 == links && owned
}

func invalid(why string) error {
	return &Refusal{Code: "binary_resume_invalid", Msg: "The resume token does not fit this download: " +
		why + "."}
}

// The partial a resume token names, opened before any request and checked
// on the open handle: this destination's own, never through a link, a
// regular file with one name, of the process's user, holding exactly the
// bytes the token binds. Everything after uses the handle.
func (plugin) ResumePart(file string, name string, offset int64, sum string) (any, error) {
	prefix := partPrefix(file)
	if !strings.HasPrefix(name, prefix) || !partTailRe.MatchString(name[len(prefix):]) {
		return nil, invalid("it names no partial file of this destination")
	}
	part := filepath.Join(filepath.Dir(file), name)
	handle, err := os.OpenFile(part, os.O_RDWR|noFollow, 0)
	if nil != err {
		return nil, &Refusal{Code: "binary_resume_invalid", Msg: "The resume token does not fit this " +
			"download: its partial file cannot be opened", Cause: err}
	}
	kept := &Kept{part: part, handle: handle, close: &closer{handle: handle}}
	taken := false
	defer func() {
		if !taken {
			kept.Close()
		}
	}()
	stat, err := handle.Stat()
	if nil != err || !stat.Mode().IsRegular() || !alone(identity(handle, stat)) {
		return nil, invalid("its partial file is not a file of this download alone")
	}
	// Where the open cannot refuse a link, the name is held to the file
	// that was opened.
	named, err := os.Lstat(part)
	if nil != err || 0 != named.Mode()&os.ModeSymlink || !os.SameFile(named, stat) {
		return nil, invalid("its partial file is not a file of this download alone")
	}
	if stat.Size() != offset {
		return nil, invalid("its partial file holds " + strconv.FormatInt(stat.Size(), 10) +
			" bytes, not " + strconv.FormatInt(offset, 10))
	}
	digest := sha256.New()
	buf := make([]byte, chunkSize)
	for at := int64(0); at < stat.Size(); {
		n, rerr := handle.ReadAt(buf, at)
		digest.Write(buf[:n])
		at += int64(n)
		if nil != rerr {
			break
		}
	}
	if base64.StdEncoding.EncodeToString(digest.Sum(nil)) != sum {
		return nil, invalid("its partial file does not hold the bytes it was kept with")
	}
	kept.id, kept.size, kept.hash = stat, stat.Size(), digest
	taken = true
	return kept, nil
}

// A temporary file beside the destination, owner-only and created afresh,
// or a kept partial already opened, moved into place whole or removed, or
// kept for a later resume. A running SHA-256 of what it holds binds a token.
// Where the platform has no file mode (Windows) the mode is ignored and the
// exclusive creation still holds.
type fileSink struct {
	file      string
	part      string
	handle    *os.File
	close     *closer
	id        os.FileInfo
	resumed   bool
	position  int64
	hash      hash.Hash
	overwrite bool
}

func (plugin) Sink(file string, overwrite bool, kept any) (any, error) {
	if from, ok := kept.(*Kept); ok && nil != from {
		return &fileSink{file: file, part: from.part, handle: from.handle, close: from.close, id: from.id,
			resumed: true, position: from.size, hash: from.hash, overwrite: overwrite}, nil
	}
	buf := make([]byte, 8)
	if _, err := rand.Read(buf); nil != err {
		return nil, err
	}
	part := filepath.Join(filepath.Dir(file), partPrefix(file)+hex.EncodeToString(buf)+".part")
	handle, err := os.OpenFile(part, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if nil != err {
		return nil, failed("binary_path_refused", "The partial file cannot be created", err)
	}
	id, err := handle.Stat()
	if nil != err {
		handle.Close()
		os.Remove(part)
		return nil, failed("binary_path_refused", "The partial file cannot be created", err)
	}
	return &fileSink{file: file, part: part, handle: handle, close: &closer{handle: handle}, id: id,
		hash: sha256.New(), overwrite: overwrite}, nil
}

func (s *fileSink) Part() string {
	return filepath.Base(s.part)
}

func (s *fileSink) Size() int64 {
	return s.position
}

func (s *fileSink) Write(chunk []byte) error {
	start := s.position
	if n, err := filecall.WriteAt(s.handle, chunk, start); nil != err {
		// A chunk is kept whole or not at all; a partial that cannot be cut
		// back keeps the position of what it holds.
		if 0 < n && nil != filecall.Truncate(s.handle, start) {
			s.position = start + int64(n)
		}
		return failed("binary_path_refused", "The download cannot be written", err)
	}
	s.position += int64(len(chunk))
	s.hash.Write(chunk)
	return nil
}

func (s *fileSink) Truncate() error {
	if err := filecall.Truncate(s.handle, 0); nil != err {
		return failed("binary_path_refused", "The download cannot be written", err)
	}
	s.position = 0
	s.hash = sha256.New()
	return nil
}

func (s *fileSink) Sha256() string {
	return base64.StdEncoding.EncodeToString(s.hash.Sum(nil))
}

// The partial's bytes so far, for a digest carried over from a token.
func (s *fileSink) Read() func() ([]byte, error) {
	at := int64(0)
	return func() ([]byte, error) {
		if s.position <= at {
			return nil, io.EOF
		}
		buf := make([]byte, chunkSize)
		if left := s.position - at; left < chunkSize {
			buf = buf[:left]
		}
		n, err := s.handle.ReadAt(buf, at)
		at += int64(n)
		if 0 < n {
			return buf[:n], nil
		}
		if nil == err {
			err = io.ErrUnexpectedEOF
		}
		return nil, failed("binary_path_refused", "The download cannot be written", err)
	}
}

func (s *fileSink) Keep() {
	s.handle.Sync()
	s.close.Close()
}

func (s *fileSink) Commit() error {
	if err := s.handle.Sync(); nil != err {
		s.Abort()
		return failed("binary_path_refused", "The download cannot be written", err)
	}
	if err := s.close.Close(); nil != err {
		s.Abort()
		return failed("binary_path_refused", "The download cannot be written", err)
	}
	if err := s.place(); nil != err {
		s.Abort()
		if _, coded := err.(*Refusal); coded {
			return err
		}
		return failed("binary_path_refused", "The download cannot be moved into place", err)
	}
	return nil
}

// Only the file this sink wrote is ever moved into place or removed.
func (s *fileSink) ours(path string) bool {
	now, err := os.Lstat(path)
	return nil == err && now.Mode().IsRegular() && os.SameFile(now, s.id)
}

func (s *fileSink) replaced() error {
	code := "binary_path_refused"
	if s.resumed {
		code = "binary_resume_invalid"
	}
	return &Refusal{Code: code, Msg: "The partial file was replaced while it was written."}
}

func (s *fileSink) place() error {
	if !s.ours(s.part) {
		return s.replaced()
	}
	if err := s.move(); nil != err {
		return err
	}
	if !s.ours(s.file) {
		os.Remove(s.file)
		return s.replaced()
	}
	return nil
}

// No clobber by default: a hard link fails where the destination exists.
// Where links are not supported, the check and the rename stand in.
func (s *fileSink) move() error {
	if s.overwrite {
		if stat, err := os.Lstat(s.file); nil == err && !stat.Mode().IsRegular() {
			return &Refusal{Code: "binary_path_refused", Msg: "The destination became a link or a directory."}
		}
		return os.Rename(s.part, s.file)
	}
	err := os.Link(s.part, s.file)
	if nil == err {
		return os.Remove(s.part)
	}
	if errors.Is(err, os.ErrExist) {
		return exists()
	}
	if _, lerr := os.Lstat(s.file); nil == lerr {
		return exists()
	}
	return os.Rename(s.part, s.file)
}

func (s *fileSink) Abort() {
	s.close.Close()
	if s.ours(s.part) {
		os.Remove(s.part)
	}
}
