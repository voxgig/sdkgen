package core

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"math"
	"reflect"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"unicode/utf8"
)

// The largest whole number every target holds exactly: no length, offset or
// range past it is taken.
const MaxSafeInteger = 1<<53 - 1

var digitsOnly = regexp.MustCompile(`^\d+$`)

var contentRangeRe = regexp.MustCompile(`^bytes (\d+)-(\d+)/(\d+|\*)$`)

// A whole number within MaxSafeInteger, at least min; anything else, a
// string included, takes the default and never "no limit".
func NumericOption(value any, fallback int64, min int64) int64 {
	var n int64
	switch v := value.(type) {
	case int:
		n = int64(v)
	case int64:
		n = v
	case int32:
		n = int64(v)
	case float64:
		if math.IsNaN(v) || math.IsInf(v, 0) || v != math.Trunc(v) || math.Abs(v) > MaxSafeInteger {
			return fallback
		}
		n = int64(v)
	default:
		return fallback
	}
	if n < min || MaxSafeInteger < n {
		return fallback
	}
	return n
}

// A numeric header: digits only. Declared false where it is absent or not
// all digits; fits false where it is digits past MaxSafeInteger.
func HeaderInteger(headers any, name string) (n int64, declared bool, fits bool) {
	text := strings.TrimSpace(HeaderValue(headers, name))
	if !digitsOnly.MatchString(text) {
		return 0, false, true
	}
	n, err := strconv.ParseInt(text, 10, 64)
	if nil != err || MaxSafeInteger < n {
		return 0, true, false
	}
	return n, true, true
}

// A Content-Range header read whole.
type ContentRangeOf struct {
	First    int64
	Last     int64
	Total    int64
	HasTotal bool
}

// `bytes <first>-<last>/<total or *>`, digits only and within a safe integer,
// first <= last < total; nil for anything else.
func ContentRange(header string) *ContentRangeOf {
	m := contentRangeRe.FindStringSubmatch(strings.TrimSpace(header))
	if nil == m {
		return nil
	}
	safe := func(text string) (int64, bool) {
		n, err := strconv.ParseInt(text, 10, 64)
		return n, nil == err && n <= MaxSafeInteger
	}
	first, okFirst := safe(m[1])
	last, okLast := safe(m[2])
	if !okFirst || !okLast || last < first {
		return nil
	}
	out := &ContentRangeOf{First: first, Last: last}
	if "*" != m[3] {
		total, okTotal := safe(m[3])
		if !okTotal || total <= last {
			return nil
		}
		out.Total, out.HasTotal = total, true
	}
	return out
}

// A 206's range is the one asked for: { start, length } from its start to
// its end, or the file's end; { last } the file's last bytes, all of them.
func RangeAnswered(asked *BinaryRange, answered *ContentRangeOf) bool {
	if nil == asked || nil == answered {
		return false
	}
	if 0 < asked.Last {
		first := answered.Total - asked.Last
		if first < 0 {
			first = 0
		}
		return answered.HasTotal && answered.Last == answered.Total-1 && answered.First == first
	}
	end := asked.Start + asked.Length - 1
	if answered.HasTotal && answered.Total-1 < end {
		end = answered.Total - 1
	}
	return answered.First == asked.Start && answered.Last == end
}

// A failure while a body was read, as the SDK's own: one it already coded
// stands; anything else is a truncated transfer, the cause kept unseen.
func BodyFailure(ctx *Context, err error, count int64, total int64, hasTotal bool) error {
	var coded *ProjectNameError
	if errors.As(err, &coded) && (strings.HasPrefix(coded.Code, "binary_") ||
		"timeout" == coded.Code || "request_aborted" == coded.Code) {
		return coded
	}
	of := ""
	if hasTotal {
		of = " of " + strconv.FormatInt(total, 10)
	}
	failed := ctx.MakeError("binary_truncated", "The transfer stopped after "+
		strconv.FormatInt(count, 10)+of+" bytes.")
	failed.Cause = err
	return failed
}

func Essence(mtype string) string {
	return strings.ToLower(strings.TrimSpace(strings.SplitN(mtype, ";", 2)[0]))
}

// The codings an answer lists, "" where it lists none but identity.
func ContentCoding(headers any) string {
	out := []string{}
	for _, coding := range strings.Split(HeaderValue(headers, "content-encoding"), ",") {
		coding = strings.ToLower(strings.TrimSpace(coding))
		if "" != coding && "identity" != coding {
			out = append(out, coding)
		}
	}
	return strings.Join(out, ", ")
}

// A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
func DeclaredType(point map[string]any, answered string) bool {
	res, _ := point["response"].(map[string]any)
	declared := []string{}
	if media, ok := res["media"].(string); ok {
		declared = append(declared, Essence(media))
	}
	if alts, ok := res["alternatives"].([]any); ok {
		for _, alt := range alts {
			if am, ok := alt.(map[string]any); ok {
				if media, ok := am["media"].(string); ok {
					declared = append(declared, Essence(media))
				}
			}
		}
	}
	for _, media := range declared {
		if "" == media || "" == answered {
			continue
		}
		if media == answered || "*/*" == media ||
			(strings.HasSuffix(media, "/*") && strings.HasPrefix(answered, media[:len(media)-1])) {
			return true
		}
	}
	return false
}

// What a file answer must be before a byte of it is taken: uncoded where
// identity holds, and of a type the operation, or its link, declares. A link
// that takes any type takes a file whose server states none. Its essence.
func AnsweredFile(ctx *Context, headers any, identity bool, linked string) (string, error) {
	if coding := ContentCoding(headers); "" != coding && identity {
		return "", ctx.MakeError("binary_type_unexpected", "The server answered a file compressed ("+
			"content-encoding "+coding+"), which a file transfer never decodes.")
	}
	mtype := Essence(HeaderValue(headers, "content-type"))
	point, who := ctx.Point, "operation"
	if "" != linked {
		point, who = map[string]any{"response": map[string]any{"media": linked}}, "link"
	}
	if "*/*" != linked && !DeclaredType(point, mtype) {
		shown := mtype
		if "" == shown {
			shown = "no media type"
		}
		response, _ := point["response"].(map[string]any)
		declared, _ := response["media"].(string)
		return "", ctx.MakeError("binary_type_unexpected", "The server answered "+shown+
			" where the "+who+" declares "+Essence(declared)+".")
	}
	return mtype, nil
}

// A body's count against its declared length: past it as it arrives, short
// of it at the end.
func LengthFailure(ctx *Context, count int64, length int64, hasLength bool, ended bool) error {
	if !hasLength {
		return nil
	}
	if length < count {
		return ctx.MakeError("binary_truncated", "The server sent more than the "+
			strconv.FormatInt(length, 10)+" bytes it declared.")
	}
	if ended && count != length {
		return ctx.MakeError("binary_truncated", "The server sent "+strconv.FormatInt(count, 10)+
			" of the "+strconv.FormatInt(length, 10)+" bytes it declared.")
	}
	return nil
}

// The longest prefix of text within max bytes, never inside a character.
func CutUTF8(text string, max int) string {
	if len(text) <= max {
		return text
	}
	end := max
	for 0 < end && !utf8.RuneStart(text[end]) {
		end--
	}
	return text[:end]
}

var errnoNames = map[syscall.Errno]string{
	syscall.EACCES: "EACCES", syscall.EAGAIN: "EAGAIN", syscall.EBUSY: "EBUSY",
	syscall.EEXIST: "EEXIST", syscall.EINVAL: "EINVAL", syscall.EIO: "EIO",
	syscall.EISDIR: "EISDIR", syscall.ELOOP: "ELOOP", syscall.EMFILE: "EMFILE",
	syscall.EMLINK: "EMLINK", syscall.ENAMETOOLONG: "ENAMETOOLONG", syscall.ENOENT: "ENOENT",
	syscall.ENOSPC: "ENOSPC", syscall.ENOTDIR: "ENOTDIR", syscall.ENXIO: "ENXIO",
	syscall.EPERM: "EPERM", syscall.EROFS: "EROFS", syscall.EXDEV: "EXDEV",
}

// A platform error named by its errno, else by its kind, else by its type:
// never by its text, which holds the path.
func ErrorName(err error) string {
	var errno syscall.Errno
	if errors.As(err, &errno) {
		if name, ok := errnoNames[errno]; ok {
			return name
		}
	}
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return "ENOENT"
	case errors.Is(err, fs.ErrExist):
		return "EEXIST"
	case errors.Is(err, fs.ErrPermission):
		return "EACCES"
	}
	if nil == err {
		return "Error"
	}
	kind := reflect.TypeOf(err)
	for reflect.Ptr == kind.Kind() {
		kind = kind.Elem()
	}
	if "" == kind.Name() {
		return "Error"
	}
	return kind.Name()
}

// The transfer record a request carries: the fetch definition's mark, else
// the call's own. A call by a link also sends the request that asks for the
// link, which carries none: its record is the leg's, while one is on its way.
func RequestTransfer(ctx *Context, fetchdef map[string]any) *Transfer {
	if transfer, ok := fetchdef["transfer"].(*Transfer); ok && nil != transfer {
		return transfer
	}
	own := CallTransfer(ctx)
	if nil != own && "link" == own.Via && !own.Leg {
		return own.leg.Load()
	}
	return own
}

func CallTransfer(ctx *Context) *Transfer {
	if nil != ctx && nil != ctx.Transfer {
		return ctx.Transfer
	}
	if nil != ctx && nil != ctx.Ctrl {
		return ctx.Ctrl.Transfer
	}
	return nil
}

func answerStatus(res map[string]any) int64 {
	return NumericOption(res["status"], 0, 0)
}

// StandIn is the body that a mock answers beside a record: neither a text nor
// a file.
var StandIn = []byte("not-used")

// Faults inside an answer's body, for a simulated network: the body fails
// after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
// applies to the next `times` answers (default 1) to a file transfer that
// have a 2xx status and a body of bytes or a stream; any other answer passes
// untouched and leaves the count as it was.
func BodyFaults(spec map[string]any, sleep func(ms int) error) func(*Context, any, map[string]any) any {
	kinds := []string{"cut", "stall", "corrupt"}
	left := map[string]int64{}
	for _, kind := range kinds {
		fault, _ := spec[kind].(map[string]any)
		if nil == fault {
			left[kind] = 0
		} else {
			left[kind] = NumericOption(fault["times"], 1, 0)
		}
	}
	return func(ctx *Context, res any, fetchdef map[string]any) any {
		answer, ok := res.(map[string]any)
		if nil == spec || !ok || nil == RequestTransfer(ctx, fetchdef) {
			return res
		}
		raw := answer["stream"]
		if nil == raw {
			raw = answer["body"]
		}
		var source io.Reader
		switch body := raw.(type) {
		case io.Reader:
			source = body
		case []byte:
			if 0 == len(body) || &StandIn[0] != &body[0] {
				source = bytes.NewReader(body)
			}
		}
		status := answerStatus(answer)
		if nil == source || status < 200 || 300 <= status {
			return res
		}
		apply := map[string]map[string]any{}
		for _, kind := range kinds {
			if 0 < left[kind] {
				left[kind]--
				apply[kind], _ = spec[kind].(map[string]any)
			}
		}
		if 0 == len(apply) {
			return res
		}
		faulty := faultyBody(ctx, source, apply, sleep)
		out := make(map[string]any, len(answer))
		for k, v := range answer {
			out[k] = v
		}
		out["body"] = faulty
		if nil != answer["stream"] {
			out["stream"] = faulty
		}
		return out
	}
}

type faultReader struct {
	ctx     *Context
	source  io.Reader
	cut     int64
	stall   int64
	corrupt int64
	ms      int
	sleep   func(ms int) error
	stalled bool
	ended   bool
	at      int64
	pending []byte
}

func faultMark(fault map[string]any, key string) int64 {
	if nil == fault {
		return -1
	}
	return NumericOption(fault[key], 0, 0)
}

func faultyBody(ctx *Context, source io.Reader, apply map[string]map[string]any,
	sleep func(ms int) error) io.ReadCloser {
	return &faultReader{
		ctx:     ctx,
		source:  source,
		cut:     faultMark(apply["cut"], "after"),
		stall:   faultMark(apply["stall"], "after"),
		corrupt: faultMark(apply["corrupt"], "at"),
		ms:      int(faultMark(apply["stall"], "ms")),
		sleep:   sleep,
	}
}

func (r *faultReader) cutError() error {
	return r.ctx.MakeError("netsim_cut", fmt.Sprintf("Simulated connection cut after %d bytes", r.cut))
}

// Each chunk split at the marks, so a cut or a stall falls on its byte.
func (r *faultReader) Read(p []byte) (int, error) {
	for 0 == len(r.pending) {
		if r.ended {
			if 0 <= r.cut && r.cut <= r.at {
				return 0, r.cutError()
			}
			return 0, io.EOF
		}
		buf := make([]byte, 65536)
		n, err := r.source.Read(buf)
		r.pending = buf[:n]
		if io.EOF == err {
			r.ended = true
		} else if nil != err {
			return 0, err
		}
	}
	piece := r.pending
	for _, mark := range []int64{r.cut, r.stall} {
		if r.at < mark && mark < r.at+int64(len(piece)) {
			piece = piece[:mark-r.at]
		}
	}
	if 0 <= r.cut && r.cut <= r.at {
		return 0, r.cutError()
	}
	if 0 <= r.stall && !r.stalled && r.stall <= r.at {
		r.stalled = true
		if 0 < r.ms {
			if err := r.sleep(r.ms); nil != err {
				return 0, err
			}
		}
	}
	n := copy(p, piece)
	if r.at <= r.corrupt && r.corrupt < r.at+int64(n) {
		p[r.corrupt-r.at] ^= 0xff
	}
	r.pending = r.pending[n:]
	r.at += int64(n)
	return n, nil
}

func (r *faultReader) Close() error {
	if closer, ok := r.source.(io.Closer); ok {
		return closer.Close()
	}
	return nil
}
