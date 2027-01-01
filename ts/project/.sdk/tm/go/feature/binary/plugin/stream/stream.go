// Package stream is the binary feature's stream plugin: stream sources, a
// download read as it arrives, and writer or callback sinks. It imports
// nothing of the SDK, since the generated config imports it.
package stream

import (
	"encoding/json"
	"io"
	"strconv"
)

// A refusal with the SDK error code the feature raises it under. A caller's
// stream that fails keeps its error as the cause, unseen: its text is the
// caller's, and may name anything.
type Refusal struct {
	Code  string
	Msg   string
	Cause error
}

func (r *Refusal) Error() string      { return r.Msg }
func (r *Refusal) BinaryCode() string { return r.Code }
func (r *Refusal) BinaryCause() error { return r.Cause }

type plugin struct{}

// Plugin is the definition the generated config lists for the binary feature.
var Plugin = plugin{}

func (plugin) PluginName() string {
	return "stream"
}

// Content read as it is sent, once, from an io.Reader. It is never buffered
// to be sent again.
type Source struct {
	reader io.Reader
	size   int64
	sized  bool
	name   string
	mtype  string
	spent  bool
}

func (plugin) Source(value any, opts map[string]any) (any, error) {
	reader, ok := value.(io.Reader)
	if !ok {
		return nil, &Refusal{Code: "binary_source_refused", Msg: "Binary.Stream() takes an io.Reader."}
	}
	src := &Source{reader: reader}
	if size, given := opts["size"]; given && nil != size {
		n, whole := wholeNumber(size)
		if !whole {
			return nil, &Refusal{Code: "binary_source_refused", Msg: "The size given to Binary.Stream() is not a whole number of bytes."}
		}
		src.size, src.sized = n, true
	}
	src.name, _ = opts["name"].(string)
	src.mtype, _ = opts["type"].(string)
	return src, nil
}

func wholeNumber(value any) (int64, bool) {
	switch n := value.(type) {
	case int:
		return int64(n), 0 <= n
	case int64:
		return n, 0 <= n
	case float64:
		return int64(n), 0 <= n && n == float64(int64(n))
	}
	return 0, false
}

func (s *Source) SourceKind() string        { return "stream" }
func (s *Source) SourceName() string        { return s.name }
func (s *Source) SourceType() string        { return s.mtype }
func (s *Source) SourceSize() (int64, bool) { return s.size, s.sized }
func (s *Source) Replayable() bool          { return false }
func (s *Source) Spent() bool               { return s.spent }

func (s *Source) MarshalJSON() ([]byte, error) {
	desc := map[string]any{"binary$": "stream"}
	if s.sized {
		desc["size"] = s.size
	}
	if "" != s.mtype {
		desc["type"] = s.mtype
	}
	return json.Marshal(desc)
}

func (s *Source) Open() (io.ReadCloser, error) {
	return s.OpenAt(0)
}

// From an offset, the bytes before it are read and dropped: a stream cannot
// seek, and is read once either way.
func (s *Source) OpenAt(offset int64) (io.ReadCloser, error) {
	if s.spent {
		return nil, &Refusal{Code: "binary_source_spent", Msg: "A stream source is read once, and this one has been: build a new one to send it again."}
	}
	s.spent = true
	return &sizedReader{src: s, skip: offset}, nil
}

// A request that never read this source still lets the caller's stream go.
func (s *Source) Release() {
	if s.spent {
		return
	}
	s.spent = true
	if closer, ok := s.reader.(io.Closer); ok {
		closer.Close()
	}
}

// Holds a stream to the size it declared, in both directions.
type sizedReader struct {
	src   *Source
	count int64
	skip  int64
}

func (r *sizedReader) Read(buf []byte) (int, error) {
	for r.count < r.skip {
		drop := buf
		if int64(len(drop)) > r.skip-r.count {
			drop = drop[:r.skip-r.count]
		}
		n, err := r.read(drop)
		if nil != err {
			return 0, err
		}
		if 0 == n {
			return 0, nil
		}
	}
	return r.read(buf)
}

func (r *sizedReader) read(buf []byte) (int, error) {
	n, err := r.src.reader.Read(buf)
	r.count += int64(n)
	// A request is whole with the bytes declared, so the last go once the source ends there.
	if nil == err && r.src.sized && r.count == r.src.size {
		var more int
		more, err = io.ReadFull(r.src.reader, make([]byte, 1))
		r.count += int64(more)
	}
	size := strconv.FormatInt(r.src.size, 10)
	if r.src.sized && r.src.size < r.count {
		return 0, &Refusal{Code: "binary_source_refused",
			Msg: "A stream source gave more than the " + size + " bytes it declared."}
	}
	if io.EOF == err && r.src.sized && r.count != r.src.size {
		return 0, &Refusal{Code: "binary_source_refused", Msg: "A stream source gave " +
			strconv.FormatInt(r.count, 10) + " of the " + size + " bytes it declared."}
	}
	if nil != err && io.EOF != err {
		return 0, &Refusal{Code: "binary_source_refused", Msg: "The stream source failed while it was sent",
			Cause: err}
	}
	return n, err
}

func (r *sizedReader) Close() error {
	if closer, ok := r.src.reader.(io.Closer); ok {
		return closer.Close()
	}
	return nil
}

// A download as it arrives, one chunk in memory. Its last read verifies the
// length and the digest; it does not resume.
type ReadStream struct {
	next    func() ([]byte, error)
	cancel  func()
	info    func() map[string]any
	final   func()
	pending []byte
	done    bool
	err     error
}

func (plugin) Reader(next func() ([]byte, error), cancel func(), info func() map[string]any,
	final func()) any {
	return &ReadStream{next: next, cancel: cancel, info: info, final: final}
}

func (r *ReadStream) Read(buf []byte) (int, error) {
	for 0 == len(r.pending) {
		if r.done {
			return 0, r.err
		}
		chunk, err := r.next()
		if nil != err {
			r.done = true
			r.err = err
			if io.EOF == err {
				r.final()
			}
			continue
		}
		r.pending = chunk
	}
	n := copy(buf, r.pending)
	r.pending = r.pending[n:]
	return n, nil
}

func (r *ReadStream) Close() error {
	if !r.done {
		r.done = true
		r.err = io.ErrClosedPipe
		r.cancel()
	}
	return nil
}

func (r *ReadStream) Info() map[string]any {
	return r.info()
}

// Where Pipe() writes: an io.Writer, or a func([]byte) error per chunk. The
// caller's writer is theirs to close.
type sink struct {
	write func([]byte) error
}

func (s *sink) Write(chunk []byte) error { return s.write(chunk) }
func (s *sink) Commit() error            { return nil }
func (s *sink) Abort()                   {}

func (plugin) Sink(target any) (any, error) {
	switch t := target.(type) {
	case func([]byte) error:
		return &sink{write: t}, nil
	case io.Writer:
		return &sink{write: func(chunk []byte) error {
			_, err := t.Write(chunk)
			return err
		}}, nil
	}
	return nil, &Refusal{Code: "binary_sink_required", Msg: "Pipe() takes an io.Writer or a func([]byte) error."}
}
