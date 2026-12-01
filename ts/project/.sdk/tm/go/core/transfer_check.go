package core

import (
	"errors"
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
// identity holds, and of a type the operation declares. Its essence.
func AnsweredFile(ctx *Context, headers any, identity bool) (string, error) {
	if coding := ContentCoding(headers); "" != coding && identity {
		return "", ctx.MakeError("binary_type_unexpected", "The server answered a file compressed ("+
			"content-encoding "+coding+"), which a file transfer never decodes.")
	}
	mtype := Essence(HeaderValue(headers, "content-type"))
	if !DeclaredType(ctx.Point, mtype) {
		shown := mtype
		if "" == shown {
			shown = "no media type"
		}
		response, _ := ctx.Point["response"].(map[string]any)
		declared, _ := response["media"].(string)
		return "", ctx.MakeError("binary_type_unexpected", "The server answered "+shown+
			" where the operation declares "+Essence(declared)+".")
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
