// Package resume is the binary feature's resume plugin: a Save() that
// survives a broken body, and the token that resumes a kept partial in a
// later call. It imports nothing of the SDK, since the generated config
// imports it: the feature hands each save over as a Job.
package resume

import (
	"encoding/base64"
	"encoding/json"
	"hash"
	"io"
	"math"
	"regexp"
	"strconv"
	"strings"
	"sync"
)

const attemptsDefault = 5

const maxSafeInteger = 1<<53 - 1

// Failures another attempt cannot mend.
var final = map[string]bool{
	"binary_truncated": true, "binary_too_large": true, "binary_digest_mismatch": true,
	"binary_type_unexpected": true, "binary_changed": true, "binary_range_ignored": true,
	"binary_resume_invalid": true, "binary_path_refused": true, "binary_exists": true,
	"request_aborted": true, "request_status": true,
	"binary_link_refused": true, "binary_link_missing": true, "binary_link_expired": true,
	"binary_link_failed": true,
}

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
	return "resume"
}

// What one Save() hands the loop: the feature's own checks and transport,
// and the transfer record it counts in. An answer is opaque here.
type Job interface {
	Option(name string) any
	// Where a caller sets the feature's option of that name.
	OptionPath(name string) string
	// The token this save continues, checked, or nil.
	From() map[string]any
	// A range the caller asked for is one answer, never resumed.
	Ranged() bool
	KeepPartial() bool
	Call() (entity string, match map[string]any, slot string)

	First() any
	// What the first answer's body must add up to: length, cap, capName,
	// algorithm and digest, each absent where the answer gave none.
	Expected() map[string]any
	// The feature's checks of a whole answer, as of a first one.
	Expect(answer any) (map[string]any, error)
	AnsweredFile(answer any) error
	Coded(answer any) bool
	Status(answer any) int
	Header(answer any, name string) string
	ContentRange(header string) (first int64, last int64, total int64, hasTotal bool, ok bool)
	OfferedDigest(header string) (algorithm string, value string, invalid bool)
	// The digest of the file that its link states, each empty where it has none.
	LinkDigest() (algorithm string, value string)
	// A hash for a digest algorithm, nil without the digest plugin.
	Hasher(algorithm string) hash.Hash
	Chunks(answer any) (next func() ([]byte, error), cancel func())
	// The request again, with Range and If-Range: by its link where it has one,
	// which counts an attempt for each request that it takes.
	Again(rangeHeader string, ifRange string) (any, error)
	Attempt() int

	Error(code string, msg string) error
	BodyFailure(err error, count int64, total int64, hasTotal bool) error
	Code(err error) string
	Aborted() bool

	Counted(count int64, total int64, hasTotal bool, attempt int)
	Restarted(restarted bool)
	Digest(algorithm string, verified bool)
	Tick()
	// A kept partial's token, recorded for the slot and put on the error.
	Kept(token map[string]any, err error) error
	Drop(part string)

	Sink() any
}

// The file a save writes into, as the fs plugin's sink answers it.
type partial interface {
	Size() int64
	Write(chunk []byte) error
	Truncate() error
	Read() func() ([]byte, error)
	Sha256() string
	Part() string
	Keep()
	Commit() error
	Abort()
}

var quoted = regexp.MustCompile(`^"[^"]*"$`)

// Only a strong validator names one version of a file.
func strong(etag string) bool {
	return quoted.MatchString(strings.TrimSpace(etag))
}

var sha256Form = regexp.MustCompile(`^[A-Za-z0-9+/]{43}=$`)

func invalid(why string) error {
	return &Refusal{Code: "binary_resume_invalid", Msg: "The resume token does not fit this download: " +
		why + "."}
}

func whole(value any) (int64, bool) {
	switch v := value.(type) {
	case int:
		return int64(v), true
	case int64:
		return v, true
	case int32:
		return int64(v), true
	case float64:
		if math.IsNaN(v) || math.IsInf(v, 0) || v != math.Trunc(v) || math.Abs(v) > maxSafeInteger {
			return 0, false
		}
		return int64(v), true
	}
	return 0, false
}

// A whole option at least min, else the default: core.NumericOption's rule.
func numeric(value any, fallback int64, min int64) int64 {
	n, ok := whole(value)
	if !ok || n < min {
		return fallback
	}
	return n
}

func encode(sum hash.Hash) string {
	return base64.StdEncoding.EncodeToString(sum.Sum(nil))
}

// A token the caller kept, checked against the call that would use it. The
// feature compares a match and a link's URL: it knows what clean masks.
func (plugin) Check(given any, entity string, slot string, sameMatch func(held any) bool,
	sameLink func(held any) bool) (map[string]any, error) {
	token, ok := given.(map[string]any)
	if !ok || "resume" != token["binary$"] {
		return nil, invalid("it is not a resume token")
	}
	if tentity, _ := token["entity"].(string); tentity != entity {
		return nil, invalid("it is for another entity or slot")
	}
	if tslot, ok := token["slot"].(string); !ok || tslot != slot {
		return nil, invalid("it is for another entity or slot")
	}
	tmatch, _ := token["match"].(map[string]any)
	if nil == tmatch {
		tmatch = map[string]any{}
	}
	if !sameMatch(tmatch) {
		return nil, invalid("it is for another record")
	}
	if !sameLink(token["url"]) {
		return nil, invalid("it is for a file at another link")
	}
	etag, _ := token["etag"].(string)
	if !strong(etag) {
		return nil, invalid("it holds no strong validator")
	}
	offset, okOffset := whole(token["offset"])
	size, okSize := whole(token["size"])
	if !okOffset || !okSize || offset < 1 || size <= offset {
		return nil, invalid("its offset is not within its size")
	}
	sum, _ := token["sha256"].(string)
	if !sha256Form.MatchString(sum) {
		return nil, invalid("it does not bind its partial file's content")
	}
	part, _ := token["part"].(string)
	var copied map[string]any
	raw, _ := json.Marshal(tmatch)
	json.Unmarshal(raw, &copied)
	return map[string]any{
		"binary$": "resume", "entity": entity, "match": copied, "slot": slot, "part": part,
		"offset": offset, "size": size, "etag": etag, "sha256": sum,
	}, nil
}

// A partial answer that continues a partial file: the same strong
// validator, from the offset, to the end of the file. The file's length, and
// false where it does not continue; one not yet known is the answer's.
func continues(job Job, res any, offset int64, total int64, hasTotal bool, etag string) (int64, bool) {
	first, last, answered, known, ok := job.ContentRange(job.Header(res, "content-range"))
	if 206 != job.Status(res) || !strong(etag) ||
		strings.TrimSpace(job.Header(res, "etag")) != etag || !ok || first != offset {
		return 0, false
	}
	end := total
	if !hasTotal {
		end = last + 1
		if known {
			end = answered
		}
	}
	return end, (!hasTotal || (known && answered == total)) && last == end-1
}

type digest struct {
	algorithm string
	value     string
}

// An answer's release, run once whoever asks for it first.
func once(job Job, answer any) func() {
	_, release := job.Chunks(answer)
	var done sync.Once
	return func() { done.Do(release) }
}

// The receive step of a Save(): a body that breaks is asked again from the
// verified offset with If-Range, appended where the answer is the same
// version, restarted from zero where it is not, and never a file that joins
// one version to another. It runs inside the operation, which stays one.
func (plugin) Receive(given any) error {
	job := given.(Job)
	out := job.Sink().(partial)
	from := job.From()

	attempts := 1
	if !job.Ranged() {
		attempts = int(numeric(job.Option("attempts"), attemptsDefault, 1))
	}
	restart := false != job.Option("restart")

	hasher := func(d *digest) hash.Hash {
		if nil == d {
			return nil
		}
		return job.Hasher(d.algorithm)
	}

	res := job.First()
	etag := strings.TrimSpace(job.Header(res, "etag"))
	expect := job.Expected()
	total, hasTotal := whole(expect["length"])
	var want *digest
	if alg, _ := expect["algorithm"].(string); "" != alg {
		value, _ := expect["digest"].(string)
		want = &digest{alg, value}
	}
	offset := int64(0)
	shorts := map[error]bool{}

	// A continuation's own digest: of its part, never of the file.
	var part *digest
	var partHash hash.Hash

	cancel := once(job, res)
	// An answer the loop leaves behind is let go as it is replaced.
	adopt := func(answer any) {
		cancel()
		res = answer
		cancel = once(job, answer)
	}
	fail := func(failure error) error {
		err := job.BodyFailure(failure, offset, total, hasTotal)
		cancel()
		// A partial is kept only while it holds exactly the bytes its token binds.
		keep := job.KeepPartial() && 0 < offset && offset == out.Size() && strong(etag) && hasTotal &&
			offset < total && "binary_digest_mismatch" != job.Code(err)
		if keep {
			out.Keep()
			entity, match, slot := job.Call()
			return job.Kept(map[string]any{
				"binary$": "resume", "entity": entity, "match": match, "slot": slot, "part": out.Part(),
				"offset": offset, "size": total, "etag": etag, "sha256": out.Sha256(),
			}, err)
		}
		out.Abort()
		job.Drop(out.Part())
		return err
	}

	// The Content-Digest a continuation offers, checked over its own bytes.
	partOf := func(answer any) error {
		part, partHash = nil, nil
		if job.Coded(answer) || nil == job.Hasher("sha-256") {
			return nil
		}
		alg, value, bad := job.OfferedDigest(job.Header(answer, "content-digest"))
		if bad {
			return fail(job.Error("binary_digest_mismatch", "The server's "+alg+
				" digest is not a base64 value."))
		}
		if "" != alg {
			part, partHash = &digest{alg, value}, job.Hasher(alg)
		}
		return nil
	}

	// A whole answer (a 200) replaces whatever the partial held.
	restartWith := func(answer any, ex map[string]any) error {
		if err := out.Truncate(); nil != err {
			return err
		}
		offset = 0
		total, hasTotal = whole(ex["length"])
		want = nil
		if alg, _ := ex["algorithm"].(string); "" != alg {
			value, _ := ex["digest"].(string)
			want = &digest{alg, value}
		}
		etag = strings.TrimSpace(job.Header(answer, "etag"))
		return nil
	}

	// A token's partial takes only its continuation, or a whole file where a
	// restart is allowed; anything else leaves it as it was.
	if nil != from {
		fromOffset, _ := whole(from["offset"])
		fromSize, _ := whole(from["size"])
		fromEtag, _ := from["etag"].(string)
		if _, ok := continues(job, res, fromOffset, fromSize, true, fromEtag); ok {
			offset, total, hasTotal = fromOffset, fromSize, true
			want = nil
			if !job.Coded(res) {
				alg, value := job.LinkDigest()
				bad := false
				if "" == alg {
					alg, value, bad = job.OfferedDigest(job.Header(res, "repr-digest"))
				}
				if bad {
					return fail(job.Error("binary_digest_mismatch", "The server's "+alg+
						" digest is not a base64 value."))
				}
				if "" != alg && nil != job.Hasher(alg) {
					want = &digest{alg, value}
				}
			}
			// Only a digest of the whole file can stand for it.
			if nil == want && true == job.Option("requireDigest") {
				cancel()
				out.Keep()
				return job.Error("binary_digest_required", "The server offered no digest of the whole "+
					"file with the rest of it, and this SDK requires one (option "+
					job.OptionPath("requireDigest")+").")
			}
			if err := partOf(res); nil != err {
				return err
			}
			job.Restarted(false)
		} else if 206 == job.Status(res) || !restart {
			cancel()
			out.Keep()
			if 206 == job.Status(res) {
				return invalid("the server answered a range other than the rest of the file")
			}
			if etag != fromEtag {
				return job.Error("binary_changed", "The file changed since the partial was kept.")
			}
			return invalid("the server answered the whole file where the rest was asked for")
		} else {
			if err := restartWith(res, expect); nil != err {
				return fail(err)
			}
			job.Restarted(true)
		}
	}

	sum := hasher(want)
	if nil != sum && 0 < offset {
		read := out.Read()
		for {
			chunk, err := read()
			if io.EOF == err {
				break
			}
			if nil != err {
				return fail(err)
			}
			sum.Write(chunk)
		}
	}
	attempt := job.Attempt() + 1
	job.Counted(offset, total, hasTotal, attempt)

	capOf, hasCap := whole(expect["cap"])
	capName, _ := expect["capName"].(string)

	// One answer's body appended to the partial: nil when it is whole. The
	// answer is let go however its body ends, before the rest is asked for.
	drain := func() error {
		defer cancel()
		next, _ := job.Chunks(res)
		for {
			if job.Aborted() {
				return job.Error("request_aborted", "request: aborted by the caller's context")
			}
			chunk, err := next()
			if io.EOF == err {
				break
			}
			if nil != err {
				if job.Aborted() {
					return job.Error("request_aborted", "request: aborted by the caller's context")
				}
				return err
			}
			if 0 == len(chunk) {
				continue
			}
			size := int64(len(chunk))
			if hasTotal && total < offset+size {
				return job.Error("binary_truncated", "The server sent more than the "+
					strconv.FormatInt(total, 10)+" bytes it declared.")
			}
			if hasCap && capOf < offset+size {
				return job.Error("binary_too_large", "response: body is longer than "+capName+" ("+
					strconv.FormatInt(capOf, 10)+" bytes)")
			}
			if nil != sum {
				sum.Write(chunk)
			}
			if nil != partHash {
				partHash.Write(chunk)
			}
			if err := out.Write(chunk); nil != err {
				return err
			}
			offset += size
			job.Counted(offset, total, hasTotal, attempt)
			job.Tick()
		}
		if hasTotal && offset != total {
			short := job.Error("binary_truncated", "The server sent "+strconv.FormatInt(offset, 10)+
				" of the "+strconv.FormatInt(total, 10)+" bytes it declared.")
			shorts[short] = true
			return short
		}
		return nil
	}

	resumable := func(err error) bool {
		return nil != err && (shorts[err] || !final[job.Code(err)]) && !job.Aborted()
	}

	for failure := drain(); nil != failure; failure = drain() {
		if !resumable(failure) || 0 == offset || !strong(etag) || attempts <= attempt {
			return fail(failure)
		}

		for {
			job.Counted(offset, total, hasTotal, attempt+1)
			rangeHeader := "bytes=" + strconv.FormatInt(offset, 10) + "-"
			if hasTotal {
				rangeHeader += strconv.FormatInt(total-1, 10)
			}
			next, err := job.Again(rangeHeader, etag)
			attempt = job.Attempt()
			if nil != err || nil == next {
				if attempts <= attempt || (nil != err && !resumable(err)) {
					if nil == err {
						err = failure
					}
					return fail(err)
				}
				continue
			}

			if 206 == job.Status(next) {
				adopt(next)
				end, ok := continues(job, next, offset, total, hasTotal, etag)
				if !ok {
					return fail(job.Error("binary_truncated", "The server answered a resume with a "+
						"range other than the rest of the file."))
				}
				total, hasTotal = end, true
				job.Counted(offset, total, hasTotal, attempt)
				if err := job.AnsweredFile(next); nil != err {
					return fail(err)
				}
				if err := partOf(next); nil != err {
					return err
				}
				job.Restarted(false)
				break
			}

			if 200 == job.Status(next) {
				answered := strings.TrimSpace(job.Header(next, "etag"))
				adopt(next)
				if !restart && answered != etag {
					return fail(job.Error("binary_changed", "The file changed during the download, and "+
						"this SDK does not restart one (option restart: false)."))
				}
				ex, err := job.Expect(next)
				if nil != err {
					return fail(err)
				}
				part, partHash = nil, nil
				if err := restartWith(next, ex); nil != err {
					// Returned as it is, past fail(): the answer in hand and the
					// partial are still let go.
					cancel()
					out.Abort()
					job.Drop(out.Part())
					return err
				}
				expect = ex
				capOf, hasCap = whole(ex["cap"])
				capName, _ = ex["capName"].(string)
				sum = hasher(want)
				job.Counted(0, total, hasTotal, attempt)
				job.Restarted(true)
				break
			}

			adopt(next)
			of := ""
			if hasTotal {
				of = " of " + strconv.FormatInt(total, 10)
			}
			return fail(job.Error("binary_truncated", "The download broke at "+
				strconv.FormatInt(offset, 10)+of+" bytes, and a resume was answered with status "+
				strconv.Itoa(job.Status(next))+"."))
		}
	}

	if nil != partHash && encode(partHash) != part.value {
		return fail(job.Error("binary_digest_mismatch", "The rest of the file does not match its "+
			part.algorithm+" digest."))
	}

	if nil != sum {
		if encode(sum) != want.value {
			return fail(job.Error("binary_digest_mismatch", "The file does not match its "+
				want.algorithm+" digest."))
		}
		job.Digest(want.algorithm, true)
	} else if nil != want {
		job.Digest(want.algorithm, false)
	}

	if err := out.Commit(); nil != err {
		return err
	}
	job.Drop(out.Part())
	return nil
}
