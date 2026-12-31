package binary

import (
	"context"
	"encoding/json"
	"errors"
	"hash"
	"strings"

	"GOMODULE/core"
)

// One Save() as the resume plugin sees it: what the reference hands over as
// RESUME_ENV and the transfer record, as methods, since the plugin package
// imports nothing of the SDK. Answers are *core.Response, opaque to it.
type resumeJob struct {
	f        *BinaryFeature
	gctx     context.Context
	ctx      *core.Context
	call     *core.BinaryCall
	transfer *core.Transfer
	first    *core.Response
	expect   *expectation
	out      *fsSink
}

func answerOf(answer any) *core.Response {
	res, _ := answer.(*core.Response)
	return res
}

func expectMap(ex *expectation) map[string]any {
	out := map[string]any{}
	if ex.hasLength {
		out["length"] = ex.length
	}
	if ex.hasCap {
		out["cap"] = ex.cap
		out["capName"] = ex.capName
	}
	if "" != ex.algorithm {
		out["algorithm"] = ex.algorithm
		out["digest"] = ex.digest
	}
	return out
}

func (j *resumeJob) Option(name string) any              { return j.f.options[name] }
func (j *resumeJob) OptionPath(name string) string       { return core.FeaturePath("binary", name) }
func (j *resumeJob) From() map[string]any                { return j.transfer.ResumeFrom }
func (j *resumeJob) Ranged() bool                        { return nil != j.transfer.Range && nil == j.transfer.ResumeFrom }
func (j *resumeJob) KeepPartial() bool                   { return j.transfer.KeepPartial }
func (j *resumeJob) First() any                          { return j.first }
func (j *resumeJob) Expected() map[string]any            { return expectMap(j.expect) }
func (j *resumeJob) Sink() any                           { return j.out }
func (j *resumeJob) Tick()                               { j.transfer.Report(false) }
func (j *resumeJob) Aborted() bool                       { return nil != j.gctx.Err() }
func (j *resumeJob) Restarted(restarted bool)            { j.transfer.Restarted = &restarted }
func (j *resumeJob) Coded(answer any) bool               { return "" != core.ContentCoding(answerOf(answer).Headers) }
func (j *resumeJob) Status(answer any) int               { return answerOf(answer).Status }
func (j *resumeJob) Error(code string, msg string) error { return j.ctx.MakeError(code, msg) }

func (j *resumeJob) Call() (string, map[string]any, string) {
	return j.call.Entity.GetName(), copyInfo(matchOf(j.call.Entity)), j.call.Slot
}

func (j *resumeJob) Header(answer any, name string) string {
	return headerValue(answerOf(answer).Headers, name)
}

// The feature's own checks of a whole answer, the caller's range set aside:
// a 200 to a resume is taken as a first answer.
func (j *resumeJob) Expect(answer any) (map[string]any, error) {
	asked := j.transfer.Range
	j.transfer.Range = nil
	defer func() { j.transfer.Range = asked }()
	ex, err := j.f.expect(j.ctx, answerOf(answer), j.transfer, "sink")
	if nil != err {
		return nil, err
	}
	return expectMap(ex), nil
}

func (j *resumeJob) AnsweredFile(answer any) error {
	_, err := core.AnsweredFile(j.ctx, answerOf(answer).Headers,
		optBool(j.f.options, "identity", true), j.transfer.Media)
	return err
}

func (j *resumeJob) ContentRange(header string) (int64, int64, int64, bool, bool) {
	answered := core.ContentRange(header)
	if nil == answered {
		return 0, 0, 0, false, false
	}
	return answered.First, answered.Last, answered.Total, answered.HasTotal, true
}

func (j *resumeJob) OfferedDigest(header string) (string, string, bool) {
	return OfferedDigest(header)
}

func (j *resumeJob) Hasher(algorithm string) hash.Hash {
	if plugin, ok := j.f.plugins["digest"].(digestPlugin); ok {
		return plugin.Hasher(algorithm)
	}
	return nil
}

func (j *resumeJob) Chunks(answer any) (func() ([]byte, error), func()) {
	return bodyChunks(answerOf(answer))
}

// The rest of the file asked again through the transport seam, so retry,
// timeout, netsim and the test mock all apply to it.
func (j *resumeJob) Again(rangeHeader string, ifRange string) (any, error) {
	aborted := func() error {
		return j.ctx.MakeError("request_aborted", "request: aborted by the caller's context")
	}
	def, err := j.ctx.Utility.MakeFetchDef(j.ctx)
	if nil != err {
		return nil, err
	}
	headers := map[string]any{}
	given, _ := def["headers"].(map[string]any)
	for name, value := range given {
		if lower := strings.ToLower(name); "range" != lower && "if-range" != lower {
			headers[name] = value
		}
	}
	headers["range"] = rangeHeader
	headers["if-range"] = ifRange
	def["headers"] = headers
	if nil != j.gctx.Err() {
		return nil, aborted()
	}
	url, _ := def["url"].(string)
	fetched, err := j.ctx.Utility.Fetcher(j.ctx, url, def)
	answer, ok := fetched.(map[string]any)
	if nil != err {
		// A transport may return an answer beside its error.
		if ok {
			letGo(core.NewResponse(answer))
		}
		if nil != j.gctx.Err() {
			return nil, aborted()
		}
		return nil, err
	}
	if !ok {
		return nil, j.ctx.MakeError("request_invalid_response", "response: invalid type")
	}
	res := core.NewResponse(answer)
	if nil != res.Err {
		letGo(res)
		return nil, res.Err
	}
	return res, nil
}

func letGo(res *core.Response) {
	_, release := bodyChunks(res)
	release()
}

func (j *resumeJob) BodyFailure(err error, count int64, total int64, hasTotal bool) error {
	return core.BodyFailure(j.ctx, err, count, total, hasTotal)
}

func (j *resumeJob) Code(err error) string {
	var coded *core.ProjectNameError
	if errors.As(err, &coded) {
		return coded.Code
	}
	return ""
}

func (j *resumeJob) Counted(count int64, total int64, hasTotal bool, attempt int) {
	j.transfer.Count, j.transfer.Total, j.transfer.HasTotal = count, total, hasTotal
	j.transfer.Attempt = attempt
}

func (j *resumeJob) Digest(algorithm string, verified bool) {
	if nil == j.transfer.Info {
		j.transfer.Info = map[string]any{}
	}
	j.transfer.Info["digest"] = map[string]any{"algorithm": algorithm, "verified": verified}
}

// The failing call's own token goes on its error as `resume`, never under
// `token`, a name clean masks whole.
func (j *resumeJob) Kept(token map[string]any, err error) error {
	j.f.keepToken(j.call.Entity, j.call.Slot, plainCopy(token))
	var coded *core.ProjectNameError
	if errors.As(err, &coded) {
		coded.Resume = plainCopy(token)
	}
	return err
}

func (j *resumeJob) Drop(part string) {
	j.f.dropToken(j.call.Entity, j.call.Slot, part)
}

func plainCopy(value map[string]any) map[string]any {
	raw, _ := json.Marshal(value)
	out := map[string]any{}
	json.Unmarshal(raw, &out)
	return out
}
