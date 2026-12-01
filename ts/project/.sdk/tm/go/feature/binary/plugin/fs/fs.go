// Package fs is the binary feature's fs plugin: path sources, and the files
// a download is saved into. It is the only code in the SDK that opens a
// file, and imports nothing of the SDK, since the generated config imports it.
package fs

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf8"
)

// A refusal with the SDK error code the feature raises it under.
type Refusal struct {
	Code string
	Msg  string
}

func (r *Refusal) Error() string      { return r.Msg }
func (r *Refusal) BinaryCode() string { return r.Code }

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
}

func (plugin) Source(value any, opts map[string]any) (any, error) {
	path, ok := value.(string)
	if !ok || "" == path {
		return nil, &Refusal{"binary_source_refused", "Binary.Path() takes the path of a file."}
	}
	stat, err := os.Stat(path)
	if nil != err {
		return nil, &Refusal{"binary_source_refused", "The file given to Binary.Path() cannot be read."}
	}
	if !stat.Mode().IsRegular() {
		return nil, &Refusal{"binary_source_refused", "The path given to Binary.Path() is not a file."}
	}
	src := &Source{path: path, size: stat.Size(), name: filepath.Base(path)}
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
	return &Refusal{"binary_source_refused", "The file given to Binary.Path() changed size since it was named."}
}

// Exactly the size taken at construction, or a refusal.
func (s *Source) Open() (io.ReadCloser, error) {
	file, err := os.Open(s.path)
	if nil != err {
		return nil, &Refusal{"binary_source_refused", "The file given to Binary.Path() cannot be read."}
	}
	stat, err := file.Stat()
	if nil != err || stat.Size() != s.size {
		file.Close()
		return nil, changed()
	}
	return &exactReader{file: file, left: s.size}, nil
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
	return n, err
}

func (r *exactReader) Close() error {
	return r.file.Close()
}

// The caller's destination, checked before any request: a link, a directory
// or a special file there is refused, and an existing file is kept unless
// overwrite.
func (plugin) Target(path string, overwrite bool) (string, error) {
	if "" == path {
		return "", &Refusal{"binary_path_refused", "Save() takes the path of the file to write."}
	}
	file, err := filepath.Abs(path)
	if nil != err {
		return "", &Refusal{"binary_path_refused", "The destination cannot be resolved."}
	}
	stat, err := os.Lstat(file)
	if errors.Is(err, os.ErrNotExist) {
		return file, nil
	}
	if nil != err {
		return "", &Refusal{"binary_path_refused", "The destination cannot be inspected."}
	}
	if !stat.Mode().IsRegular() {
		what := "special file"
		if 0 != stat.Mode()&os.ModeSymlink {
			what = "link"
		} else if stat.IsDir() {
			what = "directory"
		}
		return "", &Refusal{"binary_path_refused", "The destination is a " + what +
			", which a download never writes through."}
	}
	if !overwrite {
		return "", exists()
	}
	return file, nil
}

func exists() error {
	return &Refusal{"binary_exists", "The destination exists; pass overwrite: true to replace it."}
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
	return "", &Refusal{"binary_path_refused", "SaveInto() takes an existing directory."}
}

// A name joined to the directory, which the result must stay inside.
func (plugin) Inside(dir string, name string) (string, error) {
	file := filepath.Join(dir, name)
	rel, err := filepath.Rel(dir, file)
	if nil != err || "." == rel || strings.HasPrefix(rel, "..") || filepath.IsAbs(rel) ||
		strings.ContainsRune(rel, filepath.Separator) {
		return "", &Refusal{"binary_path_refused", "The file name does not stay inside the directory."}
	}
	return file, nil
}

// A temporary file beside the destination, owner-only and created afresh,
// moved into place whole or removed. Where the platform has no file mode
// (Windows) the mode is ignored and the exclusive creation still holds.
type fileSink struct {
	file      string
	part      string
	handle    *os.File
	overwrite bool
}

// The longest prefix of text within max bytes, never inside a character.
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

func (plugin) Sink(file string, overwrite bool) (any, error) {
	buf := make([]byte, 8)
	if _, err := rand.Read(buf); nil != err {
		return nil, err
	}
	part := filepath.Join(filepath.Dir(file), "."+cutUTF8(filepath.Base(file), 232)+"."+hex.EncodeToString(buf)+".part")
	handle, err := os.OpenFile(part, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if nil != err {
		return nil, &Refusal{"binary_path_refused", "The destination's directory cannot be written."}
	}
	return &fileSink{file: file, part: part, handle: handle, overwrite: overwrite}, nil
}

func (s *fileSink) Write(chunk []byte) error {
	_, err := s.handle.Write(chunk)
	return err
}

func (s *fileSink) Commit() error {
	if err := s.handle.Sync(); nil != err {
		s.Abort()
		return err
	}
	if err := s.handle.Close(); nil != err {
		s.Abort()
		return err
	}
	if err := s.place(); nil != err {
		os.Remove(s.part)
		return err
	}
	return nil
}

// No clobber by default: a hard link fails where the destination exists.
// Where links are not supported, the check and the rename stand in.
func (s *fileSink) place() error {
	if s.overwrite {
		if stat, err := os.Lstat(s.file); nil == err && !stat.Mode().IsRegular() {
			return &Refusal{"binary_path_refused", "The destination became a link or a directory."}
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
	s.handle.Close()
	os.Remove(s.part)
}
