package sdktest

import (
	"bytes"
	"compress/gzip"
	"compress/zlib"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"regexp"
	"strings"
	"testing"

	sdk "GOMODULE"
	"GOMODULE/core"
	"GOMODULE/test/testsupport"
)

// plClient builds a client + isolated utility + context factory for
// pipeline utility tests.
func plClient(t *testing.T, sdkopts map[string]any) (*sdk.ProjectNameSDK, *sdk.Utility) {
	t.Helper()
	client := sdk.TestSDK(nil, atPath(sdkopts))
	return client, client.GetUtility()
}

func plCtx(client *sdk.ProjectNameSDK, utility *sdk.Utility, ctrl map[string]any) *sdk.Context {
	ctxmap := map[string]any{
		"opname":  "load",
		"client":  client,
		"utility": utility,
	}
	if ctrl != nil {
		ctxmap["ctrl"] = ctrl
	}
	ctx := utility.MakeContext(ctxmap, client.GetRootCtx())
	return ctx
}

// plEntity is a minimal fake entity for the list-wrap test.
type plEntity struct {
	deleted bool
	name    string
	made    *[]any
}

func (e *plEntity) GetName() string  { return e.name }
func (e *plEntity) Make() sdk.Entity { return &plEntity{name: e.name, made: e.made} }
func (e *plEntity) Data(args ...any) any {
	if len(args) > 0 && args[0] != nil {
		*e.made = append(*e.made, args[0])
	}
	return nil
}
func (e *plEntity) Match(args ...any) any { return nil }

// Every operation resolves to the entity; `remove` marks it. The fake has
// to satisfy the same interface the real entities do.
func (e *plEntity) MarkDeleted()  { e.deleted = true }
func (e *plEntity) Deleted() bool { return e.deleted }

// A stream that reads from its body, and closes it as it closes.
type plReading struct {
	fhLetGo
	body *fhLetGo
}

func (s *plReading) Read(p []byte) (int, error) { return s.body.Read(p) }

func (s *plReading) Close() error {
	s.fhLetGo.Close()
	return s.body.Close()
}

func TestPipelineMakeResponse(t *testing.T) {
	client, utility := plClient(t, nil)

	t.Run("guards-missing-spec-response-result", func(t *testing.T) {
		ctx := plCtx(client, utility, nil)
		ctx.Spec = nil
		ctx.Response = sdk.NewResponse(map[string]any{})
		ctx.Result = sdk.NewResult(map[string]any{})
		if _, err := utility.MakeResponse(ctx); fhErrCode(err) != "response_no_spec" {
			t.Errorf("expected response_no_spec, got %v", err)
		}

		ctx = plCtx(client, utility, nil)
		ctx.Spec = sdk.NewSpec(map[string]any{"step": "s"})
		ctx.Response = nil
		ctx.Result = sdk.NewResult(map[string]any{})
		if _, err := utility.MakeResponse(ctx); fhErrCode(err) != "response_no_response" {
			t.Errorf("expected response_no_response, got %v", err)
		}

		ctx = plCtx(client, utility, nil)
		ctx.Spec = sdk.NewSpec(map[string]any{"step": "s"})
		ctx.Response = sdk.NewResponse(map[string]any{})
		ctx.Result = nil
		if _, err := utility.MakeResponse(ctx); fhErrCode(err) != "response_no_result" {
			t.Errorf("expected response_no_result, got %v", err)
		}
	})

	t.Run("4xx-sets-result-err-and-copies-headers", func(t *testing.T) {
		ctx := plCtx(client, utility, nil)
		ctx.Spec = sdk.NewSpec(map[string]any{"step": "s"})
		ctx.Response = sdk.NewResponse(fhResponse(404, nil, map[string]any{"x-a": "1"}))
		ctx.Result = sdk.NewResult(map[string]any{})
		if _, err := utility.MakeResponse(ctx); err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if ctx.Result.Err == nil {
			t.Error("expected result.Err set on 4xx")
		}
		if ctx.Result.Status != 404 {
			t.Errorf("expected 404, got %d", ctx.Result.Status)
		}
		if ctx.Result.Headers["x-a"] != "1" {
			t.Errorf("expected header copied, got %v", ctx.Result.Headers)
		}
	})

	t.Run("2xx-parses-body-and-marks-ok", func(t *testing.T) {
		ctx := plCtx(client, utility, nil)
		ctx.Spec = sdk.NewSpec(map[string]any{"step": "s"})
		ctx.Response = sdk.NewResponse(fhResponse(200, map[string]any{"v": 1}, nil))
		ctx.Result = sdk.NewResult(map[string]any{})
		if _, err := utility.MakeResponse(ctx); err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if !ctx.Result.Ok {
			t.Error("expected ok result")
		}
		body, _ := ctx.Result.Body.(map[string]any)
		if body == nil || body["v"] != 1 {
			t.Errorf("expected parsed body, got %v", ctx.Result.Body)
		}
	})

	t.Run("records-to-ctrl-explain", func(t *testing.T) {
		ctx := plCtx(client, utility, map[string]any{"explain": map[string]any{}})
		ctx.Spec = sdk.NewSpec(map[string]any{"step": "s"})
		ctx.Response = sdk.NewResponse(fhResponse(200, map[string]any{"v": 2}, nil))
		ctx.Result = sdk.NewResult(map[string]any{})
		if _, err := utility.MakeResponse(ctx); err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if ctx.Ctrl.Explain["result"] == nil {
			t.Error("expected explain.result recorded")
		}
	})
}

func TestPipelineMakeResult(t *testing.T) {
	client, utility := plClient(t, nil)

	t.Run("guards-missing-spec-result", func(t *testing.T) {
		ctx := plCtx(client, utility, nil)
		ctx.Spec = nil
		ctx.Result = sdk.NewResult(map[string]any{})
		if _, err := utility.MakeResult(ctx); fhErrCode(err) != "result_no_spec" {
			t.Errorf("expected result_no_spec, got %v", err)
		}

		ctx = plCtx(client, utility, nil)
		ctx.Spec = sdk.NewSpec(map[string]any{"step": "s"})
		ctx.Result = nil
		if _, err := utility.MakeResult(ctx); fhErrCode(err) != "result_no_result" {
			t.Errorf("expected result_no_result, got %v", err)
		}
	})

	t.Run("list-op-wraps-resdata-into-entities", func(t *testing.T) {
		var made []any
		ctx := plCtx(client, utility, nil)
		ctx.Op = sdk.NewOperation(map[string]any{"entity": "x", "name": "list"})
		ctx.Entity = &plEntity{name: "x", made: &made}
		ctx.Spec = sdk.NewSpec(map[string]any{"step": "s"})
		ctx.Result = sdk.NewResult(map[string]any{
			"resdata": []any{map[string]any{"a": 1}, "b.md"},
		})
		result, err := utility.MakeResult(ctx)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		resdata, _ := result.Resdata.([]any)
		if len(resdata) != 2 {
			t.Errorf("expected 2 wrapped entities, got %v", result.Resdata)
		}
		if len(made) != 2 || made[1] != "b.md" {
			t.Errorf("expected a Data() call per item, the scalar included, got %v", made)
		}
	})

	t.Run("empty-list-yields-empty-resdata", func(t *testing.T) {
		var made []any
		ctx := plCtx(client, utility, nil)
		ctx.Op = sdk.NewOperation(map[string]any{"entity": "x", "name": "list"})
		ctx.Entity = &plEntity{name: "x", made: &made}
		ctx.Spec = sdk.NewSpec(map[string]any{"step": "s"})
		ctx.Result = sdk.NewResult(map[string]any{"resdata": []any{}})
		result, err := utility.MakeResult(ctx)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		resdata, ok := result.Resdata.([]any)
		if !ok || len(resdata) != 0 {
			t.Errorf("expected empty resdata slice, got %v", result.Resdata)
		}
	})
}

// The entities the client makes, whatever this API names them, each of what the
// accessor is given.
func plEntities(client *sdk.ProjectNameSDK, given map[string]any) []sdk.Entity {
	out := []sdk.Entity{}
	argType := reflect.TypeOf(given)
	entType := reflect.TypeOf((*sdk.Entity)(nil)).Elem()
	accessors := reflect.ValueOf(client)
	for i := 0; i < accessors.NumMethod(); i++ {
		acc := accessors.Method(i)
		at := acc.Type()
		if 1 != at.NumIn() || argType != at.In(0) || 1 != at.NumOut() || !at.Out(0).Implements(entType) {
			continue
		}
		if ent, ok := acc.Call([]reflect.Value{reflect.ValueOf(given)})[0].Interface().(sdk.Entity); ok && nil != ent {
			out = append(out, ent)
		}
	}
	return out
}

func plAnEntity(t *testing.T, client *sdk.ProjectNameSDK) sdk.Entity {
	t.Helper()
	all := plEntities(client, nil)
	if 0 == len(all) {
		t.Skip("this SDK has no entity")
	}
	return all[0]
}

// A hook that records each name it fires, in front of the utility's own.
func plRecording(utility *sdk.Utility) *[]string {
	fired := []string{}
	hook := utility.FeatureHook
	utility.FeatureHook = func(ctx *sdk.Context, name string) {
		fired = append(fired, name)
		hook(ctx, name)
	}
	return &fired
}

// These records as a list operation's result, shaped by MakeResult.
func plListed(t *testing.T, client *sdk.ProjectNameSDK, ent sdk.Entity, records []any) []any {
	t.Helper()
	utility := client.GetRootCtx().Utility
	ctx := utility.MakeContext(map[string]any{"opname": "list", "entity": ent}, client.GetRootCtx())
	ctx.Spec = sdk.NewSpec(map[string]any{"step": ""})
	ctx.Result = sdk.NewResult(map[string]any{"resdata": records})
	result, err := utility.MakeResult(ctx)
	if err != nil {
		t.Fatalf("MakeResult failed: %v", err)
	}
	listed, _ := result.Resdata.([]any)
	return listed
}

// Whether an entity holds this utility, read off the entity.
func plHolds(t *testing.T, ent any, utility *sdk.Utility) bool {
	t.Helper()
	held := reflect.Indirect(reflect.ValueOf(ent)).FieldByName("utility")
	if !held.IsValid() || reflect.Pointer != held.Kind() {
		t.Fatalf("%T holds no utility", ent)
	}
	return held.Pointer() == reflect.ValueOf(utility).Pointer()
}

func TestPipelineListedRecords(t *testing.T) {
	items := func() []any {
		return []any{
			map[string]any{"id": "item0"},
			map[string]any{"id": "item1"},
			map[string]any{"id": "item2"},
		}
	}

	t.Run("each-record-is-one-entity-on-the-client-utility-with-each-hook-once", func(t *testing.T) {
		client := sdk.TestSDK(nil, nil)
		ent := plAnEntity(t, client)
		utility := client.GetRootCtx().Utility
		fired := plRecording(utility)

		listed := plListed(t, client, ent, items())

		count := func(name string) int {
			n := 0
			for _, f := range *fired {
				if name == f {
					n++
				}
			}
			return n
		}
		counts := []int{count("PostConstructEntity"), count("SetData"), count("GetData")}
		if !reflect.DeepEqual([]int{3, 3, 3}, counts) {
			t.Errorf("PostConstructEntity, SetData and GetData fired %v times for 3 records", counts)
		}
		if 3 != len(listed) {
			t.Fatalf("expected 3 entities, got %v", listed)
		}
		for i, e := range listed {
			if !plHolds(t, e, utility) {
				t.Errorf("listed record %d holds a utility of its own, not the client's", i)
			}
			if data := e.(sdk.Entity).Data(); !reflect.DeepEqual(items()[i], data) {
				t.Errorf("listed record %d holds %v", i, data)
			}
		}
	})

	t.Run("an-entity-sees-a-utility-member-the-client-sets-after-the-entity-was-made", func(t *testing.T) {
		client := sdk.TestSDK(nil, nil)
		ent := plAnEntity(t, client)
		fired := plRecording(client.GetRootCtx().Utility)
		ent.Data(map[string]any{"id": "item0"})
		if !reflect.DeepEqual([]string{"SetData", "GetData"}, *fired) {
			t.Errorf("expected SetData and GetData through the client's hook, got %v", *fired)
		}
	})

	// Counted against a base lacking one of the two, so that only what
	// differs between the runs is compared.
	t.Run("a-context-makes-no-control-or-meta-it-takes-from-its-base", func(t *testing.T) {
		client := sdk.TestSDK(nil, nil)
		ent := plAnEntity(t, client)
		utility := client.GetRootCtx().Utility
		ctxmap := map[string]any{"entity": ent}
		made := func(base *sdk.Context) float64 {
			return testing.AllocsPerRun(1000, func() { utility.MakeContext(ctxmap, base) })
		}
		base := utility.MakeContext(map[string]any{}, client.GetRootCtx())
		noctrl, nometa := *base, *base
		noctrl.Ctrl = nil
		nometa.Meta = nil
		taken, ctrl, meta := made(base), made(&noctrl), made(&nometa)
		if taken >= ctrl || taken >= meta {
			t.Errorf("a context taking its base's control and meta made %v objects, one making its "+
				"control %v, one making its meta %v", taken, ctrl, meta)
		}
	})
}

func TestPipelineMakeRequest(t *testing.T) {
	client, _ := plClient(t, nil)

	// A utility view whose fetcher is overridden.
	utilWith := func(fetcher sdk.FetcherFunc) *sdk.Utility {
		u := client.GetUtility()
		u.Fetcher = fetcher
		return u
	}

	reqSpec := func() *sdk.Spec {
		return sdk.NewSpec(map[string]any{
			"base":    "http://h",
			"path":    "a",
			"method":  "GET",
			"headers": map[string]any{},
			"step":    "s",
		})
	}

	t.Run("guards-missing-spec", func(t *testing.T) {
		utility := utilWith(func(_ *sdk.Context, _ string, _ map[string]any) (any, error) {
			return fhResponse(200, nil, nil), nil
		})
		ctx := plCtx(client, utility, nil)
		ctx.Spec = nil
		if _, err := utility.MakeRequest(ctx); fhErrCode(err) != "request_no_spec" {
			t.Errorf("expected request_no_spec, got %v", err)
		}
	})

	t.Run("transport-error-carried-on-response", func(t *testing.T) {
		utility := utilWith(func(ctx *sdk.Context, _ string, _ map[string]any) (any, error) {
			return nil, ctx.MakeError("boom", "boom")
		})
		ctx := plCtx(client, utility, nil)
		ctx.Spec = reqSpec()
		resp, err := utility.MakeRequest(ctx)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if resp.Err == nil || fhErrCode(resp.Err) != "boom" {
			t.Errorf("expected transport error carried, got %v", resp.Err)
		}
	})

	t.Run("nil-transport-result-becomes-response-error", func(t *testing.T) {
		utility := utilWith(func(_ *sdk.Context, _ string, _ map[string]any) (any, error) {
			return nil, nil
		})
		ctx := plCtx(client, utility, nil)
		ctx.Spec = reqSpec()
		resp, err := utility.MakeRequest(ctx)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if resp.Err == nil {
			t.Error("expected response error for nil transport result")
		}
	})

	t.Run("normal-transport-response-wrapped", func(t *testing.T) {
		utility := utilWith(func(_ *sdk.Context, _ string, _ map[string]any) (any, error) {
			return fhResponse(200, map[string]any{"a": 1}, nil), nil
		})
		ctx := plCtx(client, utility, nil)
		ctx.Spec = reqSpec()
		resp, err := utility.MakeRequest(ctx)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if resp.Status != 200 {
			t.Errorf("expected 200, got %d", resp.Status)
		}
	})

	t.Run("records-fetchdef-to-ctrl-explain", func(t *testing.T) {
		utility := utilWith(func(_ *sdk.Context, _ string, _ map[string]any) (any, error) {
			return fhResponse(200, nil, nil), nil
		})
		ctx := plCtx(client, utility, map[string]any{"explain": map[string]any{}})
		ctx.Spec = reqSpec()
		if _, err := utility.MakeRequest(ctx); err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if ctx.Ctrl.Explain["fetchdef"] == nil {
			t.Error("expected explain.fetchdef recorded")
		}
	})

	t.Run("cleaned-explain-keeps-the-body-size-never-a-sensitive-field", func(t *testing.T) {
		field := "CANARY-PW-j4k8m2n6p0"
		sent := ""
		utility := utilWith(func(_ *sdk.Context, _ string, fetchdef map[string]any) (any, error) {
			sent, _ = fetchdef["body"].(string)
			return fhResponse(200, nil, nil), nil
		})
		ctx := plCtx(client, utility, map[string]any{"explain": map[string]any{}})
		ctx.Spec = sdk.NewSpec(map[string]any{
			"base": "http://h", "path": "a", "method": "POST", "headers": map[string]any{}, "step": "s",
			"body": map[string]any{"password": field, "title": "t"},
		})
		if _, err := utility.MakeRequest(ctx); err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		ctx.Ctrl.Explain["spec"] = ctx.Spec
		ctx.Result.Ok = true
		if _, err := utility.Done(ctx); err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if !strings.Contains(sent, field) {
			t.Fatalf("the transport was not handed the field: %q", sent)
		}
		record, err := json.Marshal(ctx.Ctrl.Explain)
		if err != nil || strings.Contains(string(record), field) || !strings.Contains(string(record), "fetchdef") {
			t.Errorf("the explain record carries the field: %s (%v)", record, err)
		}
		fetchdef, _ := ctx.Ctrl.Explain["fetchdef"].(map[string]any)
		if _, has := fetchdef["body"]; has {
			t.Errorf("the explain record keeps the body: %v", fetchdef)
		}
		if fetchdef["bodySize"] != len(sent) || fetchdef["method"] != "POST" {
			t.Errorf("expected bodySize %d and POST, got %v", len(sent), fetchdef)
		}
	})

	t.Run("an-answer-beside-an-error-held-as-stream-and-body-is-let-go-once", func(t *testing.T) {
		body := &fhLetGo{}
		utility := utilWith(func(ctx *sdk.Context, _ string, _ map[string]any) (any, error) {
			res := fhHeld(200, body)
			res["stream"] = body
			return res, ctx.MakeError("boom", "boom")
		})
		ctx := plCtx(client, utility, nil)
		ctx.Spec = reqSpec()
		resp, err := utility.MakeRequest(ctx)
		if err != nil || fhErrCode(resp.Err) != "boom" {
			t.Fatalf("expected the transport error carried, got %v", err)
		}
		if released := body.count(); 1 != released {
			t.Errorf("the answer was let go %d time(s)", released)
		}
	})

	t.Run("an-answer-whose-stream-reads-its-body-closes-each-reader-once", func(t *testing.T) {
		body := &fhLetGo{}
		stream := &plReading{body: body}
		utility := utilWith(func(ctx *sdk.Context, _ string, _ map[string]any) (any, error) {
			res := fhHeld(200, body)
			res["stream"] = stream
			return res, ctx.MakeError("boom", "boom")
		})
		ctx := plCtx(client, utility, nil)
		ctx.Spec = reqSpec()
		resp, err := utility.MakeRequest(ctx)
		if err != nil || fhErrCode(resp.Err) != "boom" {
			t.Fatalf("expected the transport error carried, got %v", err)
		}
		got := map[string]int{"stream": stream.count(), "body": body.count()}
		if want := map[string]int{"stream": 1, "body": 1}; !reflect.DeepEqual(want, got) {
			t.Errorf("the readers were closed %v time(s), not %v", got, want)
		}
	})

	// A failed call's answer that offers no json(): no step reads its body.
	t.Run("an-unread-answer-to-a-failed-call-is-let-go-once", func(t *testing.T) {
		shapes := map[string]int{}
		for shape, status := range map[string]int{"its own error": 200, "a failed status": 503} {
			body := &fhLetGo{}
			utility := utilWith(func(ctx *sdk.Context, _ string, _ map[string]any) (any, error) {
				res := fhHeld(status, body)
				delete(res, "json")
				if 200 == status {
					res["err"] = ctx.MakeError("own", "own")
				}
				return res, nil
			})
			ctx := plCtx(client, utility, nil)
			ctx.Spec = reqSpec()
			if _, err := utility.MakeRequest(ctx); err != nil {
				t.Fatalf("%s: %v", shape, err)
			}
			if _, err := utility.MakeResponse(ctx); err != nil || nil == ctx.Result.Err {
				t.Fatalf("%s: expected the call to fail, got %v", shape, err)
			}
			shapes[shape] = body.count()
		}
		if want := map[string]int{"its own error": 1, "a failed status": 1}; !reflect.DeepEqual(want, shapes) {
			t.Errorf("the answers were let go %v time(s)", shapes)
		}
	})
}

const plStream = "event: ping\ndata: {\"id\": \"e1\"}\n\ndata: [DONE]\n\n"

// plAnswered runs one operation through the pipeline's own steps and the SDK's
// own transport, against a server that answers it so.
func plAnswered(t *testing.T, opname string, sdkopts map[string]any, answer http.HandlerFunc) *sdk.Context {
	t.Helper()
	server := httptest.NewServer(answer)
	defer server.Close()
	client := newClient(atPath(merged(map[string]any{"base": server.URL}, sdkopts)))
	utility := client.GetUtility()
	ctx := plCtx(client, utility, nil)
	ctx.Op = sdk.NewOperation(map[string]any{"name": opname})
	ctx.Point = map[string]any{
		"response":  map[string]any{"kind": "json", "media": "application/json"},
		"transform": map[string]any{"res": "`body.item`"},
	}
	ctx.Spec = sdk.NewSpec(map[string]any{
		"base": server.URL, "path": "thing", "method": "POST", "headers": map[string]any{}, "step": "s",
	})
	if _, err := utility.MakeRequest(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := utility.MakeResponse(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := utility.MakeResult(ctx); err != nil {
		t.Fatal(err)
	}
	return ctx
}

func plReply(status int, ctype string, body string) http.HandlerFunc {
	return func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", ctype)
		w.WriteHeader(status)
		io.WriteString(w, body)
	}
}

// A server that answers with an event stream where the model gives JSON: its
// text is the record.
func TestPipelineEventStream(t *testing.T) {
	const ctype = "text/event-stream"
	record := func(text string) any { return map[string]any{"$body": text} }

	t.Run("its-text-is-the-record-which-no-response-transform-reads", func(t *testing.T) {
		for _, opname := range []string{"load", "create", "update", "patch", "remove"} {
			result := plAnswered(t, opname, nil, plReply(200, ctype, plStream)).Result
			if result.Err != nil || !result.Ok || plStream != result.Text ||
				!reflect.DeepEqual(record(plStream), result.Resdata) {
				t.Errorf("%s: got %#v, text %#v (%v)", opname, result.Resdata, result.Text, result.Err)
			}
		}
	})

	t.Run("its-type-counts-in-any-case-and-with-parameters", func(t *testing.T) {
		for _, name := range []string{ctype + "; charset=utf-8", "TEXT/Event-Stream", ctype + ";x=y"} {
			result := plAnswered(t, "create", nil, plReply(200, name, plStream)).Result
			if !reflect.DeepEqual(record(plStream), result.Resdata) {
				t.Errorf("%s: got %#v (%v)", name, result.Resdata, result.Err)
			}
		}
	})

	t.Run("an-empty-one-is-an-empty-text-and-a-204-has-none", func(t *testing.T) {
		result := plAnswered(t, "load", nil, plReply(200, ctype, "")).Result
		if !result.Ok || !reflect.DeepEqual(record(""), result.Resdata) {
			t.Errorf("got %#v (%v)", result.Resdata, result.Err)
		}
		result = plAnswered(t, "load", nil, plReply(204, ctype, "")).Result
		if !result.Ok || nil != result.Resdata {
			t.Errorf("a 204 gave %#v (%v)", result.Resdata, result.Err)
		}
	})

	// A server may send plain JSON under this type, which has always given its record.
	t.Run("a-body-that-is-one-json-value-is-its-record-not-a-text", func(t *testing.T) {
		result := plAnswered(t, "load", nil, plReply(200, ctype, `{"item": {"id": "e1"}}`)).Result
		if !reflect.DeepEqual(map[string]any{"id": "e1"}, result.Resdata) {
			t.Errorf("got %#v (%v)", result.Resdata, result.Err)
		}
	})

	t.Run("a-reader-a-transport-of-the-callers-hands-over-is-read-once", func(t *testing.T) {
		for text, want := range map[string]any{
			plStream:                 record(plStream),
			`{"item": {"id": "e1"}}`: map[string]any{"id": "e1"},
		} {
			fetch := func(string, map[string]any) (map[string]any, error) {
				body := strings.NewReader(text)
				return map[string]any{
					"status": 200, "headers": map[string]any{"content-type": ctype}, "body": body,
					"json": func() any {
						var value any
						json.NewDecoder(body).Decode(&value)
						return value
					},
				}, nil
			}
			result := plAnswered(t, "load", map[string]any{"system": map[string]any{"fetch": fetch}}, nil).Result
			if result.Err != nil || !reflect.DeepEqual(want, result.Resdata) || text != result.Text {
				t.Errorf("got %#v, text %#v (%v)", result.Resdata, result.Text, result.Err)
			}
		}
	})

	t.Run("a-list-another-type-and-a-failed-status-keep-their-errors", func(t *testing.T) {
		for name, c := range map[string]struct {
			opname, code string
			answer       http.HandlerFunc
		}{
			"a list":     {"list", "response_content_type", plReply(200, ctype, plStream)},
			"text/html":  {"load", "response_content_type", plReply(200, "text/html", plStream)},
			"text/plain": {"load", "response_content_type", plReply(200, "text/plain", plStream)},
			"a 401":      {"load", "request_status", plReply(401, ctype, plStream)},
		} {
			result := plAnswered(t, c.opname, nil, c.answer).Result
			if result.Ok || c.code != fhErrCode(result.Err) {
				t.Errorf("%s: expected %s, got %v", name, c.code, result.Err)
			} else if !strings.Contains(result.Err.Error(), "body: event: ping") {
				t.Errorf("%s: the message lacks the body: %v", name, result.Err)
			}
		}
	})

	// The long one ends far past what the sockets hold, so a client that reads it whole fails.
	t.Run("it-is-held-to-limit-buffer-and-a-long-one-is-let-go", func(t *testing.T) {
		bound := map[string]any{"limit": map[string]any{"buffer": 64}}
		result := plAnswered(t, "load", bound, plReply(200, ctype, strings.Repeat("x", 64))).Result
		if !reflect.DeepEqual(record(strings.Repeat("x", 64)), result.Resdata) {
			t.Errorf("a text at the bound gave %#v (%v)", result.Resdata, result.Err)
		}
		whole := false
		result = plAnswered(t, "load", bound, func(w http.ResponseWriter, _ *http.Request) {
			w.Header().Set("Content-Type", ctype)
			events := strings.Repeat(plStream, 1024)
			for i := 0; i < 1024; i++ {
				if _, err := io.WriteString(w, events); err != nil {
					return
				}
			}
			whole = true
		}).Result
		if result.Ok || "response_too_large" != fhErrCode(result.Err) || whole {
			t.Errorf("expected response_too_large, got %v, read whole: %v", result.Err, whole)
		}
	})

	t.Run("a-cleaned-copy-masks-a-secret-in-it-and-calls-it-no-file", func(t *testing.T) {
		secret := "PIPELINE-STREAM-a1b2c3d4e5f6"
		sdkopts := map[string]any{"clean": map[string]any{"values": []any{secret}, "mask": "[redacted]"}}
		ctx := plAnswered(t, "load", sdkopts, plReply(200, ctype, "data: "+secret+"\n\n"))
		shown, err := json.Marshal(ctx.Utility.Clean(ctx, ctx.Result.Body))
		if err != nil || `{"$body":"data: [redacted]\n\n"}` != string(shown) {
			t.Errorf("the cleaned copy holds %s (%v)", shown, err)
		}
	})

	t.Run("direct-answers-its-text-as-the-data", func(t *testing.T) {
		direct := func(answer http.HandlerFunc) map[string]any {
			server := httptest.NewServer(answer)
			defer server.Close()
			res, err := newClient(atPath(map[string]any{"base": server.URL})).Direct(map[string]any{
				"method": "POST", "path": "thing", "body": map[string]any{"stream": true},
			})
			if err != nil {
				t.Fatal(err)
			}
			return res
		}
		for _, text := range []string{plStream, ""} {
			res := direct(plReply(200, ctype+"; charset=utf-8", text))
			if true != res["ok"] || text != res["data"] || text != res["text"] || nil != res["err"] {
				t.Errorf("got %#v", res)
			}
		}
		if res := direct(plReply(200, ctype, `{"id": "e1"}`)); !reflect.DeepEqual(map[string]any{"id": "e1"}, res["data"]) {
			t.Errorf("one JSON value gave %#v", res)
		}
		for _, kept := range []struct {
			status      int
			ctype, code string
		}{{200, "text/html", "response_content_type"}, {401, ctype, "request_status"}} {
			res := direct(plReply(kept.status, kept.ctype, plStream))
			err, _ := res["err"].(*core.ProjectNameError)
			if true == res["ok"] || nil == err || kept.code != err.Code || kept.status != err.Status {
				t.Errorf("expected %s, got %#v", kept.code, res)
			}
		}
	})
}

func TestPipelineFailedGraphqlRequest(t *testing.T) {
	for _, tc := range []struct {
		first   map[string]any
		code    string
		missing bool
	}{
		{map[string]any{"type": "NOT_FOUND", "message": "No such thing"}, "request_notfound", true},
		{map[string]any{"extensions": map[string]any{"code": "THROTTLED"}, "message": "Too fast"}, "request_ratelimit", false},
		{map[string]any{"message": "No kind"}, "request_graphql", false},
	} {
		answer, _ := json.Marshal(map[string]any{"data": nil, "errors": []any{tc.first}})
		server := httptest.NewServer(plReply(200, "application/json", string(answer)))
		res, err := newClient(atPath(map[string]any{"base": server.URL})).Graphql("query { a }", nil, nil)
		server.Close()
		if err != nil {
			t.Fatal(err)
		}
		failed, _ := res["err"].(*core.ProjectNameError)
		if nil == failed || false != res["ok"] || tc.code != failed.Code || 200 != failed.Status ||
			tc.missing != failed.NotFound() || fmt.Sprintf("ProjectNameSDK: graphql: %s", tc.first["message"]) != failed.Error() {
			t.Errorf("%s: got %#v", tc.code, res["err"])
		}
	}
}

func plPacked(data string, packer func(io.Writer) io.WriteCloser) string {
	var out bytes.Buffer
	w := packer(&out)
	io.WriteString(w, data)
	w.Close()
	return out.String()
}

// A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
func TestPipelineMethodOfADirectRequest(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Content-Length", "11")
		w.Header().Set("X-Asked", r.Method)
		if "HEAD" != r.Method {
			io.WriteString(w, `{"id":"e1"}`)
		}
	}))
	defer server.Close()
	methods := []any{"HEAD", "OPTIONS", "PURGE"}
	client := newClient(atPath(map[string]any{
		"base": server.URL, "auth": map[string]any{"active": false}, "allow": map[string]any{"method": methods},
		"feature": map[string]any{
			"retry": map[string]any{"active": false}, "cache": map[string]any{"active": false},
		},
	}))
	for _, method := range methods {
		want := []any{true, 200, method, map[string]any{"id": "e1"}}
		if "HEAD" == method {
			want[3] = nil
		}
		res, err := client.Direct(map[string]any{"path": "a", "method": method})
		if err != nil {
			t.Fatal(err)
		}
		headers, _ := res["headers"].(map[string]any)
		if got := []any{res["ok"], res["status"], headers["x-asked"], res["data"]}; !reflect.DeepEqual(got, want) {
			t.Errorf("%v: got %v, want %v (%v)", method, got, want, res["err"])
		}
	}
	res, err := client.Direct(map[string]any{"path": "a", "method": "TRACE"})
	if err != nil {
		t.Fatal(err)
	}
	refused, _ := res["err"].(*sdk.ProjectNameError)
	if refused == nil || "spec_method_allow" != refused.Code || !strings.Contains(refused.Error(), `"HEAD,OPTIONS,PURGE"`) {
		t.Errorf("TRACE: got %v", res)
	}
}

// A connection that ends in the middle of an answer.
func TestPipelineAnswerThatBreaksOff(t *testing.T) {
	lines, title := strings.Repeat("data: one\n\n", 40), strings.Repeat("one ", 100)
	kinds := map[string]struct {
		ctype, text string
		response    map[string]any
		body        any
	}{
		"a-JSON-answer": {"application/json", `{"id": "mock01", "title": "` + title + `"}`,
			map[string]any{"kind": "json"}, map[string]any{"id": "mock01", "title": title}},
		"an-event-stream": {"text/event-stream", lines,
			map[string]any{"kind": "json"}, map[string]any{"$body": lines}},
		"a-declared-text": {"text/csv", lines,
			map[string]any{"kind": "raw", "media": "text/csv"}, map[string]any{"$body": lines}},
	}
	half := func(data string) string { return data[:len(data)/2] }
	chunk := func(data string) string { return fmt.Sprintf("%x\r\n%s\r\n", len(data), data) }
	gzipped := func(data string) string {
		return plPacked(data, func(w io.Writer) io.WriteCloser { return gzip.NewWriter(w) })
	}
	deflated := func(data string) string {
		return plPacked(data, func(w io.Writer) io.WriteCloser { return zlib.NewWriter(w) })
	}
	length := func(data string) string { return fmt.Sprintf("Content-Length: %d", len(data)) }

	// Each form of its end: the headers that say where the body ends, what is
	// sent of it, and whether that is all.
	const chunked = "Transfer-Encoding: chunked"
	ends := map[string]func(string) (string, string, bool){
		"at-its-length":           func(s string) (string, string, bool) { return length(s), s, true },
		"at-its-last-chunk":       func(s string) (string, string, bool) { return chunked, chunk(s) + "0\r\n\r\n", true },
		"with-its-gzip-data":      func(s string) (string, string, bool) { return "Content-Encoding: gzip", gzipped(s), true },
		"with-its-deflate-data":   func(s string) (string, string, bool) { return "Content-Encoding: deflate", deflated(s), true },
		"short-of-its-length":     func(s string) (string, string, bool) { return length(s), half(s), false },
		"between-two-chunks":      func(s string) (string, string, bool) { return chunked, chunk(s), false },
		"inside-a-chunk":          func(s string) (string, string, bool) { return chunked, half(chunk(s)), false },
		"inside-its-gzip-data":    func(s string) (string, string, bool) { return "Content-Encoding: gzip", half(gzipped(s)), false },
		"inside-its-deflate-data": func(s string) (string, string, bool) { return "Content-Encoding: deflate", half(deflated(s)), false },
	}

	for name, kind := range kinds {
		for form, ending := range ends {
			t.Run(name+"-that-ends-"+form, func(t *testing.T) {
				more, sent, whole := ending(kind.text)
				server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
					conn, _, err := w.(http.Hijacker).Hijack()
					if err != nil {
						return
					}
					defer conn.Close()
					io.WriteString(conn, "HTTP/1.1 200 OK\r\nContent-Type: "+kind.ctype+"\r\n"+more+
						"\r\nConnection: close\r\n\r\n"+sent)
				}))
				defer server.Close()
				client := newClient(atPath(map[string]any{
					"base": server.URL,
					"auth": map[string]any{"active": false},
					"feature": map[string]any{
						"retry": map[string]any{"active": false}, "cache": map[string]any{"active": false},
					},
				}))
				utility := client.GetUtility()
				// Only an SDK with an operation that answers a text carries its reader.
				if "raw" == kind.response["kind"] && nil == utility.Codec.Raw {
					t.Skip("no declared text in this SDK")
				}
				ctx := plCtx(client, utility, nil)
				ctx.Point = map[string]any{"response": kind.response}
				ctx.Spec = sdk.NewSpec(map[string]any{
					"base": server.URL, "path": "a", "method": "GET", "headers": map[string]any{}, "step": "s",
				})
				utility.MakeRequest(ctx)
				utility.MakeResponse(ctx)
				if whole != ctx.Result.Ok || whole != (nil == ctx.Result.Err) {
					t.Fatalf("got ok %v (%v)", ctx.Result.Ok, ctx.Result.Err)
				}
				if whole {
					if !reflect.DeepEqual(kind.body, ctx.Result.Body) {
						t.Errorf("got %#v", ctx.Result.Body)
					}
					return
				}
				if res, _ := client.Direct(map[string]any{"path": "a"}); true == res["ok"] || nil == res["err"] {
					t.Errorf("direct gave %#v", res)
				}
			})
		}
	}
}

// As a supplied transport's body may.
func TestPipelineTextWhoseReadFails(t *testing.T) {
	cut := errors.New("the connection is gone")
	for code, cancel := range map[string]bool{"response_body_read": false, "request_aborted": true} {
		signal, stop := context.WithCancel(context.Background())
		defer stop()
		client, utility := plClient(t, nil)
		ctx := plCtx(client, utility, nil)
		ctx.Ctrl.Signal = signal
		if cancel {
			stop()
		}
		_, err := core.ReadText(ctx, sdk.NewResponse(map[string]any{
			"status": 200, "body": &fhSource{text: "data: ", after: cut},
		}))
		if code != fhErrCode(err) || cancel == errors.Is(err, cut) {
			t.Errorf("expected %s, got %v", code, err)
		}
	}
}

func TestPipelineDirectLetsGo(t *testing.T) {
	body := &fhLetGo{}
	client := newClient(atPath(map[string]any{
		"auth":  map[string]any{"active": false},
		"base":  "http://direct.test/api",
		"allow": map[string]any{"op": []any{"direct"}},
		"system": map[string]any{
			"fetch": func(string, map[string]any) (map[string]any, error) {
				return fhHeld(200, body), errors.New("read: connection reset by peer")
			},
		},
		"feature": map[string]any{"retry": map[string]any{"active": false}},
	}))
	res, err := client.Direct(map[string]any{"path": "/thing"})
	if nil != err || true == res["ok"] {
		t.Fatalf("expected the direct call to fail in-band, got %v (%v)", res, err)
	}
	if released := body.count(); 1 != released {
		t.Errorf("the answer returned beside the error was let go %d time(s)", released)
	}
}

func TestPipelineDirectLetsGoUnread(t *testing.T) {
	shapes := map[string]int{}
	for _, shape := range []string{"no content", "no reader", "a null body", "read"} {
		body := &fhLetGo{}
		status := 200
		if "no content" == shape {
			status = 204
		}
		client := newClient(atPath(map[string]any{
			"auth":  map[string]any{"active": false},
			"base":  "http://direct.test/api",
			"allow": map[string]any{"op": []any{"direct"}},
			"system": map[string]any{
				"fetch": func(string, map[string]any) (map[string]any, error) {
					res := fhHeld(status, body)
					if "no reader" == shape {
						delete(res, "json")
					}
					if "a null body" == shape {
						res["stream"], res["body"] = body, nil
					}
					return res, nil
				},
			},
			// A cache would read the answer itself.
			"feature": map[string]any{"cache": map[string]any{"active": false}},
		}))
		res, err := client.Direct(map[string]any{"path": "/thing"})
		if nil != err || true != res["ok"] {
			t.Fatalf("%s: expected the direct call to succeed, got %v (%v)", shape, res, err)
		}
		shapes[shape] = body.count()
	}
	want := map[string]int{"no content": 1, "no reader": 1, "a null body": 1, "read": 0}
	if !reflect.DeepEqual(want, shapes) {
		t.Errorf("the answers were let go %v time(s)", shapes)
	}
}

func TestPipelinePrepareBody(t *testing.T) {
	t.Run("a-fractional-limit-buffer-reads-a-bare-stream-within-the-default", func(t *testing.T) {
		client, utility := plClient(t, map[string]any{"limit": map[string]any{"buffer": 2.5}})
		ctx := plCtx(client, utility, nil)
		ctx.Op = sdk.NewOperation(map[string]any{"input": "data"})
		ctx.Point = map[string]any{"body": map[string]any{"kind": "raw"}}
		ctx.Reqdata = map[string]any{"$body": strings.NewReader("0123456789")}
		ctx.Spec = sdk.NewSpec(map[string]any{"headers": map[string]any{}})
		body := utility.PrepareBody(ctx)
		if data, ok := body.([]byte); !ok || "0123456789" != string(data) {
			t.Fatalf("expected the whole stream, got %v", body)
		}
	})

	// The point is what the generated config holds for an update whose
	// definition declares no body.
	for name, c := range map[string]struct {
		data, call, headers map[string]any
		body                any
	}{
		"an-operation-that-declares-no-body-sends-its-arguments-without-one": {
			data:    map[string]any{"id": "t1", "trace": "a1", "full": true},
			headers: map[string]any{},
		},
		"without-a-body-the-content-type-a-call-passes-itself-stays": {
			data:    map[string]any{"id": "t1"},
			call:    map[string]any{"Content-Type": "text/plain"},
			headers: map[string]any{"Content-Type": "text/plain"},
		},
		"a-name-beyond-the-arguments-is-sent-as-the-body": {
			data:    map[string]any{"id": "t1", "trace": "a1", "note": "n"},
			headers: map[string]any{"content-type": "application/json"},
			body:    map[string]any{"note": "n"},
		},
	} {
		t.Run(name, func(t *testing.T) {
			client, utility := plClient(t, nil)
			ctx := plCtx(client, utility, map[string]any{"headers": c.call})
			ctx.Op = sdk.NewOperation(map[string]any{"name": "update", "input": "data"})
			ctx.Point = map[string]any{
				"method": "PUT", "parts": []any{"thing", "{id}", "seen"}, "params": []any{"id"},
				"args": map[string]any{
					"params": []any{map[string]any{"name": "id", "orig": "id", "kind": "param"}},
					"header": []any{map[string]any{"name": "trace", "orig": "X-Trace", "kind": "header"}},
					"query":  []any{map[string]any{"name": "full", "orig": "full", "kind": "query"}},
					"path":   []any{map[string]any{"name": "id"}},
				},
				"transform": map[string]any{"req": "`reqdata`", "res": "`body`"},
				"body":      map[string]any{"kind": "none"},
			}
			ctx.Reqdata = c.data
			ctx.Spec = sdk.NewSpec(map[string]any{"base": "http://h", "path": "a", "method": "PUT", "headers": plHeaders(c.call)})
			ctx.Spec.Body = utility.PrepareBody(ctx)
			if !reflect.DeepEqual(c.body, ctx.Spec.Body) {
				t.Errorf("body: got %v, want %v", ctx.Spec.Body, c.body)
			}
			if _, err := utility.MakeFetchDef(ctx); err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(c.headers, ctx.Spec.Headers) {
				t.Errorf("headers: got %v, want %v", ctx.Spec.Headers, c.headers)
			}
			if params := utility.PrepareParams(ctx); !reflect.DeepEqual(map[string]any{"id": "t1"}, params) {
				t.Errorf("params: got %v", params)
			}
		})
	}
}

// The headers a request goes out with: the call's own, or else the client's.
func plHeaders(call map[string]any) map[string]any {
	if nil == call {
		return map[string]any{"content-type": "application/json"}
	}
	headers := map[string]any{}
	for key, val := range call {
		headers[key] = val
	}
	return headers
}

func TestPipelineMakeFetchDefContentType(t *testing.T) {
	own := map[string]any{"Content-Type": "text/plain"}
	for name, c := range map[string]struct {
		method     string
		body       any
		call, want map[string]any
	}{
		"a-delete-without-a-body-states-none":                   {method: "DELETE", want: map[string]any{}},
		"a-post-without-a-body-states-none":                     {method: "POST", want: map[string]any{}},
		"a-put-without-a-body-states-none":                      {method: "PUT", want: map[string]any{}},
		"a-patch-without-a-body-states-none":                    {method: "PATCH", want: map[string]any{}},
		"a-delete-without-a-body-keeps-the-one-its-call-passes": {method: "DELETE", call: own, want: own},
		"a-delete-with-a-body-keeps-that-of-the-client":         {method: "DELETE", body: map[string]any{"x": 1}, want: plHeaders(nil)},
		"a-get-without-a-body-keeps-that-of-the-client":         {method: "GET", want: plHeaders(nil)},
		"a-head-without-a-body-keeps-that-of-the-client":        {method: "HEAD", want: plHeaders(nil)},
	} {
		t.Run(name, func(t *testing.T) {
			client, utility := plClient(t, nil)
			ctx := plCtx(client, utility, map[string]any{"headers": c.call})
			ctx.Spec = sdk.NewSpec(map[string]any{"base": "http://h", "path": "a", "method": c.method, "headers": plHeaders(c.call)})
			ctx.Spec.Body = c.body
			fetchdef, err := utility.MakeFetchDef(ctx)
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(c.want, fetchdef["headers"]) {
				t.Errorf("headers: got %v, want %v", fetchdef["headers"], c.want)
			}
		})
	}
}

// With no origin in the base, a path that starts with // names a host.
func TestPipelineMakeUrlFollowedLink(t *testing.T) {
	client, utility := plClient(t, nil)
	for _, c := range [][3]string{
		{"http://h", "/v1//a", "http://h/v1//a"},
		{"http://h", "//other.test/a", "http://h//other.test/a"},
		{"", "//other.test/a", "/other.test/a"},
	} {
		ctx := plCtx(client, utility, nil)
		ctx.Spec = sdk.NewSpec(map[string]any{"base": c[0], "path": c[1]})
		ctx.Spec.Followed = true
		ctx.Result = sdk.NewResult(map[string]any{})
		if url, err := utility.MakeUrl(ctx); err != nil || c[2] != url {
			t.Errorf("base %q, path %q: got %q (%v), want %q", c[0], c[1], url, err, c[2])
		}
	}
}

// The parameters follow the query a path holds, and its fragment ends the URL.
func TestPipelineMakeUrlPathWithAQuery(t *testing.T) {
	client, utility := plClient(t, nil)
	asked := func(path string, query map[string]any) (string, error) {
		ctx := plCtx(client, utility, nil)
		ctx.Spec = sdk.NewSpec(map[string]any{"base": "http://h", "path": path,
			"params": map[string]any{"id": "u1"}, "query": query})
		ctx.Spec.AuthQuery = []string{"api_key"}
		ctx.Result = sdk.NewResult(map[string]any{})
		url, err := utility.MakeUrl(ctx)
		if _, held := ctx.Result.Resmatch["api_key"]; held {
			t.Errorf("path %q: the credential is recorded as the match", path)
		}
		return url, err
	}
	for _, c := range []struct {
		path  string
		query map[string]any
		url   string
	}{
		{"/x?page=2", nil, "http://h/x?page=2"},
		{"/x?page=2", map[string]any{"size": 5}, "http://h/x?page=2&size=5"},
		{"/x?page=2", map[string]any{"api_key": "KEY01"}, "http://h/x?page=2&api_key=KEY01"},
		{"/x?page=2#top", map[string]any{"size": 5}, "http://h/x?page=2&size=5#top"},
		{"/x?", map[string]any{"size": 5}, "http://h/x?size=5"},
		{"/x/?next=https://a/b", nil, "http://h/x/?next=https://a/b"},
		{"/x/{id}?user={id}", nil, "http://h/x/u1?user=u1"},
	} {
		if url, err := asked(c.path, c.query); err != nil || c.url != url {
			t.Errorf("path %q: got %q (%v), want %q", c.path, url, err, c.url)
		}
	}
	if _, err := asked("/x?user={name}", nil); err == nil || !strings.Contains(err.Error(), "{name}") {
		t.Errorf("expected the placeholder left in the query to be refused, got %v", err)
	}
}

func TestPipelineDoneMakeError(t *testing.T) {
	client, utility := plClient(t, nil)

	t.Run("done-returns-resdata-on-success", func(t *testing.T) {
		ctx := plCtx(client, utility, nil)
		ctx.Result = sdk.NewResult(map[string]any{
			"ok":      true,
			"resdata": map[string]any{"id": "i1"},
		})
		out, err := utility.Done(ctx)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		om, _ := out.(map[string]any)
		if om == nil || om["id"] != "i1" {
			t.Errorf("expected resdata, got %v", out)
		}
	})

	t.Run("done-errors-when-not-ok", func(t *testing.T) {
		ctx := plCtx(client, utility, nil)
		ctx.Result = sdk.NewResult(map[string]any{"ok": false})
		if _, err := utility.Done(ctx); err == nil {
			t.Error("expected an error when result not ok")
		}
	})

	t.Run("makeError-returns-resdata-when-throw-false", func(t *testing.T) {
		ctx := plCtx(client, utility, nil)
		throw := false
		ctx.Ctrl.Throw = &throw
		ctx.Result = sdk.NewResult(map[string]any{
			"ok":      false,
			"resdata": "fallback",
		})
		out, err := utility.MakeError(ctx, ctx.MakeError("test_code", "test message"))
		if err != nil {
			t.Fatalf("expected no error with throw=false, got %v", err)
		}
		if out != "fallback" {
			t.Errorf("expected fallback resdata, got %v", out)
		}
	})

	t.Run("makeError-records-to-ctrl-explain", func(t *testing.T) {
		ctx := plCtx(client, utility, map[string]any{"explain": map[string]any{}})
		throw := false
		ctx.Ctrl.Throw = &throw
		ctx.Result = sdk.NewResult(map[string]any{"ok": false})
		if _, err := utility.MakeError(ctx, ctx.MakeError("x", "x")); err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if ctx.Ctrl.Explain["err"] == nil {
			t.Error("expected explain.err recorded")
		}
	})
}

// An allow list entry may name an action: `<entity>.<op>:<action>`.
func TestPipelineMakePointAllowAction(t *testing.T) {
	client, utility := plClient(t, nil)
	plain := map[string]any{"method": "GET", "parts": []any{"episode", "{id}"},
		"select": map[string]any{"exist": []any{"id"}}}
	audio := map[string]any{"method": "GET", "parts": []any{"episode", "{id}", "audio"},
		"select": map[string]any{"exist": []any{"id"}, "$action": "audio"}}
	point := func(allow string, reqmatch map[string]any) (string, string) {
		ctx := plCtx(client, utility, nil)
		ctx.Op = sdk.NewOperation(map[string]any{"name": "load", "entity": "episode",
			"input": "match", "points": []any{plain, audio}})
		options := map[string]any{}
		for k, v := range atHome(ctx.Options) {
			options[k] = v
		}
		options["allow"] = map[string]any{"op": []any{allow}}
		// A context built by hand reads its own options, not its client's table.
		ctx.Options = atPath(options)
		ctx.Optable = nil
		ctx.Reqmatch = reqmatch
		ctx.Match = map[string]any{}
		got, err := utility.MakePoint(ctx)
		if err != nil {
			if se, ok := err.(*sdk.ProjectNameError); ok {
				return "", se.Code
			}
			return "", err.Error()
		}
		if 3 == len(got["parts"].([]any)) {
			return "audio", ""
		}
		return "plain", ""
	}
	AUDIO := func() map[string]any { return map[string]any{"$action": "audio", "id": "e1"} }
	RECORD := func() map[string]any { return map[string]any{"id": "e1"} }

	cases := []struct {
		allow    string
		reqmatch map[string]any
		point    string
		code     string
	}{
		{"episode.load:audio", AUDIO(), "audio", ""},
		{"episode.load:audio", RECORD(), "", "point_op_allow"},
		{"Episode.Load:AUDIO", AUDIO(), "audio", ""},
		{"episode.load:video", AUDIO(), "", "point_op_allow"},
		{"episode.load", AUDIO(), "audio", ""},
		{"load", AUDIO(), "audio", ""},
		{"load", RECORD(), "plain", ""},
		{"list", RECORD(), "", "point_op_allow"},
	}
	for _, c := range cases {
		got, code := point(c.allow, c.reqmatch)
		if got != c.point || code != c.code {
			t.Errorf("allow %q, reqmatch %v: expected %q %q, got %q %q",
				c.allow, c.reqmatch, c.point, c.code, got, code)
		}
	}

	ctx := plCtx(client, utility, nil)
	ctx.Op = sdk.NewOperation(map[string]any{"name": "load", "entity": "episode",
		"input": "match", "points": []any{plain, audio}})
	ctx.Options = atPath(map[string]any{"allow": map[string]any{"op": []any{"list"}}})
	ctx.Optable = nil
	ctx.Reqmatch = AUDIO()
	if _, err := utility.MakePoint(ctx); err == nil ||
		!regexp.MustCompile(`Operation "load:audio" not allowed`).MatchString(err.Error()) {
		t.Errorf("expected the refusal to name load:audio, got %v", err)
	}
}

// A create reaches a route its match or a params default fills, and of the
// routes a call fills, takes the one whose path it names most closely.
func TestPipelineMakePointRoute(t *testing.T) {
	byid := map[string]any{"method": "POST", "parts": []any{"pet", "{id}"},
		"args":   map[string]any{"params": []any{map[string]any{"name": "id", "orig": "petId"}}},
		"select": map[string]any{"exist": []any{"id"}}}
	plain := map[string]any{"method": "POST", "parts": []any{"pet"},
		"args": map[string]any{"params": []any{}}, "select": map[string]any{}}
	create := func(sdkopts map[string]any, match, reqdata map[string]any) map[string]any {
		client, utility := plClient(t, sdkopts)
		ctx := plCtx(client, utility, nil)
		ctx.Op = sdk.NewOperation(map[string]any{"name": "create", "entity": "pet",
			"input": "data", "points": []any{byid, plain}})
		ctx.Match = match
		ctx.Reqmatch = map[string]any{}
		ctx.Reqdata = reqdata
		ctx.Data = map[string]any{}
		got, err := utility.MakePoint(ctx)
		if err != nil {
			t.Fatalf("create: %v", err)
		}
		return got
	}
	for _, c := range []struct {
		name    string
		sdkopts map[string]any
		match   map[string]any
		reqdata map[string]any
		parts   int
	}{
		{"match", nil, map[string]any{"id": 101}, map[string]any{}, 2},
		{"default", map[string]any{"params": map[string]any{"id": 101}}, map[string]any{}, map[string]any{}, 2},
		{"default, API name", map[string]any{"params": map[string]any{"petId": 101}}, map[string]any{}, map[string]any{}, 2},
		{"data", nil, map[string]any{}, map[string]any{"id": 101}, 2},
		{"nothing given", nil, map[string]any{}, map[string]any{}, 1},
	} {
		if got := create(c.sdkopts, c.match, c.reqdata); c.parts != len(got["parts"].([]any)) {
			t.Errorf("%s: expected %d parts, got %v", c.name, c.parts, got["parts"])
		}
	}

	header := []any{map[string]any{"name": "lw_client", "orig": "Lw-Client"}}
	users := map[string]any{"method": "GET", "parts": []any{"v2", "users"},
		"args":   map[string]any{"header": header, "params": []any{}},
		"select": map[string]any{"exist": []any{"lw_client"}}}
	seat := map[string]any{"method": "GET", "parts": []any{"v2", "seats", "{seat_id}", "users"},
		"args":   map[string]any{"header": header, "params": []any{map[string]any{"name": "seat_id", "orig": "id"}}},
		"select": map[string]any{"exist": []any{"seat_id"}}}
	client, utility := plClient(t, nil)
	ctx := plCtx(client, utility, nil)
	ctx.Op = sdk.NewOperation(map[string]any{"name": "list", "entity": "user",
		"input": "match", "points": []any{users, seat}})
	ctx.Reqmatch = map[string]any{"seat_id": "p1", "lw_client": "h1"}
	ctx.Match = map[string]any{}
	got, err := utility.MakePoint(ctx)
	if err != nil || 4 != len(got["parts"].([]any)) {
		t.Errorf("expected the seat route, got %v %v", got["parts"], err)
	}
}

func TestPipelineFeatureAdd(t *testing.T) {
	t.Run("appends-by-default", func(t *testing.T) {
		client, utility := plClient(t, nil)
		ctx := plCtx(client, utility, nil)
		start := len(client.Features)
		f := sdk.NewBaseFeature()
		utility.FeatureAdd(ctx, f)
		if len(client.Features) != start+1 {
			t.Fatalf("expected %d features, got %d", start+1, len(client.Features))
		}
		if client.Features[len(client.Features)-1] != sdk.Feature(f) {
			t.Error("expected the feature appended last")
		}
	})

	t.Run("ordering-before-after-replace", func(t *testing.T) {
		named := func(name string) *sdk.BaseFeature {
			f := sdk.NewBaseFeature()
			f.Name = name
			return f
		}

		client, utility := plClient(t, nil)
		ctx := plCtx(client, utility, nil)
		client.Features = nil

		names := func() string {
			out := ""
			for i, ef := range client.Features {
				if i > 0 {
					out += ","
				}
				out += ef.GetName()
			}
			return out
		}
		utility.FeatureAdd(ctx, named("a"))
		utility.FeatureAdd(ctx, named("b"))
		if got := names(); got != "a,b" {
			t.Fatalf("setup: expected a,b got %s", got)
		}

		before := named("z1")
		before.AddOpts = map[string]any{"__before__": "b"}
		utility.FeatureAdd(ctx, before)
		if got := names(); got != "a,z1,b" {
			t.Fatalf("__before__: expected a,z1,b got %s", got)
		}

		after := named("z2")
		after.AddOpts = map[string]any{"__after__": "a"}
		utility.FeatureAdd(ctx, after)
		if got := names(); got != "a,z2,z1,b" {
			t.Fatalf("__after__: expected a,z2,z1,b got %s", got)
		}

		repl := named("z3")
		repl.AddOpts = map[string]any{"__replace__": "z1"}
		utility.FeatureAdd(ctx, repl)
		if got := names(); got != "a,z2,z3,b" {
			t.Fatalf("__replace__: expected a,z2,z3,b got %s", got)
		}

		// An ordering option naming no existing feature falls back to append.
		miss := named("z4")
		miss.AddOpts = map[string]any{"__before__": "missing"}
		utility.FeatureAdd(ctx, miss)
		if got := names(); got != "a,z2,z3,b,z4" {
			t.Fatalf("fallback append: expected a,z2,z3,b,z4 got %s", got)
		}
	})
}

func TestPipelineFeatureOrder(t *testing.T) {
	// The config declares each feature named here, and the server the options
	// name: makeOptions refuses any other. The order is of the active ones, as
	// the constructor reads it: an option filled in names its feature too.
	resolve := func(feature any) string {
		client, utility := plClient(t, nil)
		ctx := utility.MakeContext(map[string]any{
			"client":  client,
			"utility": utility,
		}, client.GetRootCtx())
		ctx.Options = atPath(map[string]any{"feature": feature})
		server := map[string]any{
			"name": walk(ctx.Options, pathOf("server.name")), "url": "https://order.example.test"}
		ctx.Config = map[string]any{"options": map[string]any{}, "servers": []any{server},
			"feature": map[string]any{
				"cache": map[string]any{}, "metrics": map[string]any{},
				"retry": map[string]any{}, "test": map[string]any{}}}
		if _, err := utility.MakeOptions(ctx); err != nil {
			t.Fatal(err)
		}
		order, _ := core.Option(ctx, core.DERIVED.FeatureOrder).([]string)
		active := []string{}
		for _, name := range order {
			if true == core.FeatureOption(ctx, name, "active") {
				active = append(active, name)
			}
		}
		return strings.Join(active, ",")
	}

	t.Run("map-form-is-test-first", func(t *testing.T) {
		got := resolve(map[string]any{
			"metrics": map[string]any{"active": true},
			"test":    map[string]any{"active": true},
		})
		if got != "test,metrics" {
			t.Fatalf("expected test,metrics got %s", got)
		}
	})

	t.Run("array-form-preserves-order", func(t *testing.T) {
		got := resolve([]any{
			map[string]any{"name": "metrics", "active": true},
			map[string]any{"name": "test", "active": true},
		})
		if got != "metrics,test" {
			t.Fatalf("expected metrics,test got %s", got)
		}
	})

	t.Run("map-form-no-test-deterministic", func(t *testing.T) {
		got := resolve(map[string]any{
			"retry": map[string]any{"active": true},
			"cache": map[string]any{"active": true},
		})
		if got != "cache,retry" {
			t.Fatalf("expected cache,retry got %s", got)
		}
	})
}

// plAuthCookiePair matches a cookie credential as PrepareAuth writes it:
// `<scheme>=K` for the probe key, with no scheme prefix and nothing else in
// the bag.
var plAuthCookiePair = regexp.MustCompile(`^[^=;]+=K$`)

// plAuthCred is where this SDK's PrepareAuth actually puts the credential.
// The name is the API's own scheme name, not always "authorization", so the
// cases below read it from a probe run instead of asserting a name. Pair is
// the `<scheme>=` lead-in of a COOKIE credential, which rides the header bag
// under the key "cookie" instead of taking a header of its own.
type plAuthCred struct {
	where string
	name  string
	value any
	pair  string
}

// plAuthBag picks the container by placement. A cookie credential rides the
// header bag, because a cookie IS a header.
func plAuthBag(spec *sdk.Spec, where string) map[string]any {
	if "query" == where {
		return spec.Query
	}
	return spec.Headers
}

// plAuth is the options auth block every case passes.
func plAuth(prefix string) map[string]any {
	return map[string]any{"prefix": prefix}
}

// plKeyed is a credential, the first scheme's slots set in order, beside other options.
func plKeyed(values []any, more map[string]any) map[string]any {
	opts := credential(values...)
	for k, v := range more {
		opts[k] = v
	}
	return opts
}

// plAuthCredential runs PrepareAuth once with both containers present and
// reports which one it wrote to, and under what name. Nil means this SDK
// places no credential at all - a public API - which is a legitimate shape.
func plAuthProbe(t *testing.T, sdkopts map[string]any) *plAuthCred {
	t.Helper()
	client, utility := plClient(t, sdkopts)
	ctx := plCtx(client, utility, nil)
	ctx.Spec = sdk.NewSpec(map[string]any{"step": "s"})
	if _, err := utility.PrepareAuth(ctx); err != nil {
		return nil
	}
	for _, where := range []string{"headers", "query"} {
		for name, value := range plAuthBag(ctx.Spec, where) {
			pair := ""
			text, is := value.(string)
			if "headers" == where && "cookie" == name && is &&
				plAuthCookiePair.MatchString(text) {
				pair = text[:len(text)-1]
			}
			return &plAuthCred{where: where, name: name, value: value, pair: pair}
		}
	}
	return nil
}

func plAuthCredential(t *testing.T) *plAuthCred {
	t.Helper()
	return plAuthProbe(t, keyed(plKeyed([]any{"K"}, map[string]any{"auth": plAuth("Bearer")})))
}

// plAuthAnyCredential is every credential this SDK could place: each slot its
// scheme binds set, so something lands unless the API is public.
func plAuthAnyCredential(t *testing.T) *plAuthCred {
	t.Helper()
	return plAuthProbe(t, keyed(plKeyed([]any{"K", "S"}, map[string]any{"auth": plAuth("Bearer")})))
}

func TestPipelinePrepareAuth(t *testing.T) {
	// A first set of several schemes places each where the API declares it, and
	// takes no auth.prefix.
	if sets := configSets(); 0 < len(sets) && 1 < len(core.SetSchemes(sets[0])) {
		t.Skip("the first set of this SDK sends several schemes, each placed where the API declares it")
	}

	t.Run("guards-missing-spec", func(t *testing.T) {
		client, utility := plClient(t, credential("K"))
		ctx := plCtx(client, utility, nil)
		ctx.Spec = nil
		if _, err := utility.PrepareAuth(ctx); fhErrCode(err) != "auth_no_spec" {
			t.Errorf("expected auth_no_spec, got %v", err)
		}
	})

	// A client that signs leaves the credential to the hmac feature, so the
	// cases below run on the scheme keyed pins.
	if nil == keyed(nil) {
		t.Skip(unkeyed)
	}

	// The scheme the cases run on decides what goes out: a key or a token as it
	// is, HTTP Basic the user and password joined and base64-encoded (RFC 7617).
	chosen := schemeOf(keyed(plKeyed([]any{"K"}, map[string]any{"auth": plAuth("Bearer")})))
	basic := nil != chosen && "basic" == chosen["kind"]

	// A primary scheme that is static and signs nothing places its credential.
	primary, _ := sdk.MakeConfig()["schemes"].([]any)
	static := false
	for _, kind := range placing {
		static = static || (0 < len(primary) && kind == core.ToMapAny(primary[0])["kind"])
	}
	b64 := func(text string) string { return base64.StdEncoding.EncodeToString([]byte(text)) }
	sent := func(key string) string {
		if basic {
			return b64(key + ":")
		}
		return key
	}

	cred := plAuthCredential(t)

	// placed runs PrepareAuth over a fresh spec, seeding the credential slot
	// first when seed is non-nil, and reports what is left there.
	placed := func(t *testing.T, sdkopts map[string]any, seed any) (any, bool) {
		t.Helper()
		client, utility := plClient(t, keyed(sdkopts))
		ctx := plCtx(client, utility, nil)
		ctx.Spec = sdk.NewSpec(map[string]any{"step": "s"})
		if cred != nil && seed != nil {
			// Seed what prepareAuth would have written: cred.pair is the
			// `<scheme>=` lead-in for a cookie and "" for a header or query,
			// so an opaque seed is never mistaken for a stranger's cookie.
			plAuthBag(ctx.Spec, cred.where)[cred.name] = cred.pair + seed.(string)
		}
		if _, err := utility.PrepareAuth(ctx); err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if cred == nil {
			return nil, false
		}
		value, has := plAuthBag(ctx.Spec, cred.where)[cred.name]
		return value, has
	}

	// Without this the cases below cannot fail for an SDK whose credential the
	// probe misses: every one of them takes the public-API path instead.
	t.Run("probe-finds-the-credential-this-sdk-places", func(t *testing.T) {
		if (cred == nil) != (plAuthAnyCredential(t) == nil) {
			t.Error("the probe missed a credential this SDK places, so every " +
				"case below takes the public-API path")
		}
		if static && cred == nil {
			t.Error("the probe found no credential, though the primary scheme places one")
		}
	})

	t.Run("credential-placed-where-this-api-puts-it", func(t *testing.T) {
		if cred == nil {
			// A public API places nothing, and that is the whole assertion.
			if _, has := placed(t, plKeyed([]any{"K"}, map[string]any{"auth": plAuth("Bearer")}), nil); has {
				t.Errorf("expected no credential placed at all")
			}
			return
		}
		if cred.where != "headers" && cred.where != "query" {
			t.Fatalf("unexpected credential container %q", cred.where)
		}
		if "" != cred.pair {
			// A cookie credential is a `<scheme>=<key>` pair, and the scheme
			// name leaves no room for the option's prefix.
			text, _ := cred.value.(string)
			if !plAuthCookiePair.MatchString(text) {
				t.Errorf("expected a cookie pair, got %v", cred.value)
			}
			return
		}
		// A header credential is prefix-joined; a query credential is the raw
		// key, because a query parameter has nowhere to put a scheme name.
		want := "Bearer " + sent("K")
		if "query" == cred.where {
			want = "K"
		}
		if cred.value != want {
			t.Errorf("expected %q in %s[%q], got %v",
				want, cred.where, cred.name, cred.value)
		}
	})

	t.Run("raw-credential-empty-prefix-as-is", func(t *testing.T) {
		value, has := placed(t, plKeyed([]any{"K"}, map[string]any{"auth": plAuth("")}), nil)
		if cred == nil {
			if has {
				t.Errorf("expected no credential placed at all")
			}
			return
		}
		if value != cred.pair+sent("K") {
			t.Errorf("expected %q, got %v", cred.pair+sent("K"), value)
		}
	})

	// Where no credential is placed, what holds the scheme's name is the caller's and goes out.
	var left any
	if nil != cred {
		left = cred.pair + "stale"
	}

	t.Run("empty-credential-places-none", func(t *testing.T) {
		value, _ := placed(t, plKeyed([]any{""}, map[string]any{"auth": plAuth("Bearer")}), "stale")
		if left != value {
			t.Errorf("expected %v, got %v", left, value)
		}
	})

	t.Run("auth-switched-off-places-no-credential", func(t *testing.T) {
		off := plKeyed([]any{"K"}, map[string]any{"auth": map[string]any{"active": false}})
		if value, _ := placed(t, off, "stale"); left != value {
			t.Errorf("expected %v, got %v", left, value)
		}
	})

	t.Run("missing-credential-option-places-no-credential", func(t *testing.T) {
		sdkopts := map[string]any{"auth": plAuth("Bearer")}
		client, _ := plClient(t, keyed(sdkopts))
		options := atHome(client.Options())
		for _, id := range slotIds(schemeOf(nil)) {
			if value, _ := walk(options, id).(string); "" != value {
				t.Skip("SDK options carry a configured credential; case not reproducible here")
			}
		}
		if value, _ := placed(t, sdkopts, "stale"); left != value {
			t.Errorf("expected %v, got %v", left, value)
		}
	})

	// A header's name has no case, the header that holds the cookies included; a
	// cookie's and a query parameter's name has one. A query argument gives way.
	t.Run("credential-replaces-the-callers-and-what-a-call-passes-stays", func(t *testing.T) {
		if nil == cred {
			return
		}
		kind, name := "header", cred.name
		if "" != cred.pair {
			kind, name = "cookie", strings.TrimSuffix(cred.pair, "=")
		} else if "query" == cred.where {
			kind = "query"
		}
		upper := strings.ToUpper(name)
		if upper == name {
			upper = strings.ToLower(name)
		}
		seeded := map[string]map[string]any{
			"header": {"x-other": "1", upper: "stale"},
			"cookie": {"Cookie": "other=1; " + upper + "=2; " + name + "=stale"},
			"query":  {"other": "1", upper: "2", name: "stale"},
		}[kind]
		wanted := map[string]map[string]any{
			"header": {"x-other": "1", name: sent("K")},
			"cookie": {"cookie": "other=1; " + upper + "=2; " + name + "=K"},
			"query":  {"other": "1", upper: "2", name: "K"},
		}[kind]
		point := map[string]any{"args": map[string]any{kind: []any{map[string]any{"name": "own", "orig": name}}}}
		passed := seeded
		if "query" == kind {
			passed = wanted
		}
		for _, c := range []struct{ given, want map[string]any }{{nil, wanted}, {map[string]any{"own": "stale"}, passed}} {
			client, utility := plClient(t, keyed(plKeyed([]any{"K"}, map[string]any{"auth": plAuth("")})))
			ctx := plCtx(client, utility, nil)
			ctx.Spec = sdk.NewSpec(map[string]any{"step": "s"})
			ctx.Point, ctx.Reqmatch = point, c.given
			for key, value := range seeded {
				plAuthBag(ctx.Spec, cred.where)[key] = value
			}
			if _, err := utility.PrepareAuth(ctx); nil != err {
				t.Fatalf("unexpected error: %v", err)
			}
			if bag := plAuthBag(ctx.Spec, cred.where); !reflect.DeepEqual(c.want, bag) {
				t.Errorf("%v: expected %v, got %v", c.given, c.want, bag)
			}
		}
	})

	// HTTP Basic joins the user with a password, which may be empty (RFC 7617):
	// Lob documents its key as the user with a blank password.
	t.Run("http-basic-sends-the-user-with-a-blank-password", func(t *testing.T) {
		if basic && nil == cred {
			t.Fatal("the probe found no credential where the scheme is HTTP Basic")
		}
		if !basic || "headers" != cred.where || "" != cred.pair {
			return
		}
		auth := map[string]any{"auth": plAuth("Basic")}
		for _, c := range []struct {
			values []any
			want   string
		}{
			{[]any{"K", "S"}, "Basic " + b64("K:S")},
			{[]any{"K"}, "Basic " + b64("K:")},
			{[]any{"K", ""}, "Basic " + b64("K:")},
		} {
			if value, _ := placed(t, plKeyed(c.values, auth), nil); c.want != value {
				t.Errorf("%v: expected %q, got %v", c.values, c.want, value)
			}
		}
		if value, _ := placed(t, plKeyed([]any{"", "S"}, auth), "stale"); left != value {
			t.Errorf("a blank user should place no credential, got %v", value)
		}
	})
}

func TestPipelineFilePointErrorPastAByteOrderMark(t *testing.T) {
	client, utility := plClient(t, nil)
	ctx := plCtx(client, utility, nil)
	ctx.Point = map[string]any{"response": map[string]any{"kind": "raw", "binary": true}}
	ctx.Response = sdk.NewResponse(map[string]any{"status": 422, "body": "\uFEFF{\"id\":\"e1\"}"})
	ctx.Result = sdk.NewResult(map[string]any{"status": 422})
	utility.ResultBody(ctx)
	if want := any(map[string]any{"id": "e1"}); !reflect.DeepEqual(want, ctx.Result.Body) {
		t.Errorf("expected %v, got %v", want, ctx.Result.Body)
	}
}

func plRecord() map[string]any {
	return map[string]any{"id": "item0", "b": []any{1.0, map[string]any{"x": nil}}, "a": 2.5}
}

var plSingle = map[string]string{
	"load": "GET", "create": "POST", "update": "PUT", "patch": "PATCH", "remove": "DELETE"}

// plDriven is a client whose every operation takes the test's transform and
// answer. Its hooks are the test's alone, so that no feature of the project
// takes a part.
type plDriven struct {
	client *sdk.ProjectNameSDK
	sent   []any
	asked  map[string]any
	ctx    *sdk.Context
	hook   func(ctx *sdk.Context, name string)
}

func plDrive(res any, clean bool, on ...map[string]any) *plDriven {
	d, off := &plDriven{}, func() map[string]any { return map[string]any{"active": false} }
	feature := map[string]any{"retry": off(), "cache": off()}
	for _, set := range on {
		for name, options := range set {
			feature[name] = options
		}
	}
	d.client = newClient(atPath(map[string]any{
		"base": "http://h", "auth": off(), "clean": map[string]any{"active": clean},
		"feature": feature,
		"system": map[string]any{"fetch": func(_ string, fetchdef map[string]any) (map[string]any, error) {
			d.sent, d.asked = append(d.sent, fetchdef["body"]), fetchdef
			return map[string]any{"status": 200, "statusText": "OK", "headers": map[string]any{},
				"json": func() any { return map[string]any{"items": plRecord()} }}, nil
		}}}))
	d.client.GetRootCtx().Utility.FeatureHook = func(ctx *sdk.Context, name string) {
		if "PrePoint" == name {
			d.ctx = ctx
			ctx.Out["point"] = map[string]any{"method": plSingle[ctx.Op.Name], "parts": []any{"a"},
				"params": []any{}, "args": map[string]any{}, "transform": map[string]any{"req": "`reqdata`", "res": res}}
		}
		if nil != d.hook {
			d.hook(ctx, name)
		}
	}
	return d
}

// run drives an operation of the first entity that has it.
func (d *plDriven) run(t *testing.T, op string, arg map[string]any, ctrl map[string]any) sdk.Entity {
	t.Helper()
	for _, ent := range plEntities(d.client, nil) {
		base, is := ent.(sdk.ProjectNameEntityBase)
		if !is {
			continue
		}
		d.ctx = nil
		ops := map[string]func(map[string]any, map[string]any) (any, error){"load": base.Load,
			"create": base.Create, "update": base.Update, "patch": base.Patch, "remove": base.Remove}
		if _, err := ops[op](arg, ctrl); nil != d.ctx {
			if nil != err {
				t.Fatal(err)
			}
			return ent
		}
	}
	t.Skip("this SDK has no entity with a " + op)
	return nil
}

func TestPipelineTransformThatIsOnePath(t *testing.T) {
	change := func(record any) {
		held := record.(map[string]any)
		held["id"], held["b"].([]any)[1].(map[string]any)["x"] = "changed", "changed"
	}

	for op := range plSingle {
		t.Run("an-entity-holds-the-value-itself-and-hands-out-copies-"+op, func(t *testing.T) {
			d := plDrive("`body.items`", true)
			ent := d.run(t, op, map[string]any{}, nil)
			if !reflect.DeepEqual(any(plRecord()), d.ctx.Result.Resdata) {
				t.Fatalf("the operation gave %v", d.ctx.Result.Resdata)
			}
			held := reflect.ValueOf(ent).Elem().FieldByName("data").Elem()
			if held.Pointer() != reflect.ValueOf(d.ctx.Result.Body.(map[string]any)["items"]).Pointer() {
				t.Error("the record was copied")
			}
			change(ent.Data())
			if !reflect.DeepEqual(any(plRecord()), ent.Data()) {
				t.Errorf("a change to what Data gave reached the entity: %v", ent.Data())
			}
		})
	}

	t.Run("a-path-that-leads-nowhere-gives-nothing-and-a-map-is-shaped", func(t *testing.T) {
		for _, c := range []struct{ res, want any }{
			{"`body.nope`", nil}, {"`body.items.b.1.x`", nil}, {"`body.items.id`", "item0"},
			{map[string]any{"id": "`body.items.id`", "none": "`body.nope`"}, map[string]any{"id": "item0"}},
		} {
			d := plDrive(c.res, true)
			d.run(t, "load", nil, nil)
			if !reflect.DeepEqual(c.want, d.ctx.Result.Resdata) {
				t.Errorf("%v gave %#v, want %#v", c.res, d.ctx.Result.Resdata, c.want)
			}
		}
	})

	for _, op := range []string{"create", "update", "patch"} {
		t.Run("a-body-is-a-copy-of-the-callers-data-which-a-hook-may-write-into-"+op, func(t *testing.T) {
			made := func() map[string]any {
				return map[string]any{"name": "n", "list": []any{map[string]any{"n": 1.5}}, "none": nil}
			}
			d, data := plDrive("`body.items`", true), made()
			d.run(t, op, data, nil)
			d.hook = func(ctx *sdk.Context, name string) {
				if "PreRequest" == name {
					body := ctx.Spec.Body.(map[string]any)
					body["name"], body["list"].([]any)[0].(map[string]any)["n"] = "hook", "hook"
				}
			}
			d.run(t, op, data, nil)
			if want := []any{`{"list":[{"n":1.5}],"name":"n","none":null}`,
				`{"list":[{"n":"hook"}],"name":"hook","none":null}`}; !reflect.DeepEqual(want, d.sent) {
				t.Errorf("sent %v, want %v", d.sent, want)
			}
			if !reflect.DeepEqual(made(), data) {
				t.Errorf("a hook changed the data of the caller: %v", data)
			}
		})
	}

	t.Run("an-explain-record-holds-data-of-its-own-with-clean-off-too", func(t *testing.T) {
		for _, clean := range []bool{true, false} {
			explain := map[string]any{}
			ent := plDrive("`body.items`", clean).run(t, "load", nil, map[string]any{"explain": explain})
			body, resdata := any(nil), any(nil)
			if held, is := explain["result"].(*core.Result); is {
				body, resdata = held.Body, held.Resdata
			} else {
				held := explain["result"].(map[string]any)
				body, resdata = held["body"], held["resdata"]
			}
			for _, record := range []any{body.(map[string]any)["items"], resdata} {
				if !reflect.DeepEqual(any(plRecord()), record) {
					t.Errorf("clean %v: the record holds %v", clean, record)
				}
				change(record)
			}
			if !reflect.DeepEqual(any(plRecord()), ent.Data()) {
				t.Errorf("clean %v: a change to the record reached the entity: %v", clean, ent.Data())
			}
		}
	})
}

// A transport may answer with its json alone, as the README's does.
func TestPipelineAnswerAndItsBody(t *testing.T) {
	record := map[string]any{"id": "mock01"}
	none := map[string]any{"Content-Length": "0"}

	read := func(t *testing.T, more map[string]any, feature map[string]any) ([]any, int) {
		calls := 0
		off := map[string]any{"active": false}
		client := newClient(atPath(map[string]any{"base": "http://h", "auth": off, "feature": feature, "system": map[string]any{
			"fetch": func(url string, fetchdef map[string]any) (map[string]any, error) {
				res := map[string]any{"status": 200, "statusText": "OK", "headers": map[string]any{},
					"json": (func() any)(func() any { calls++; return record })}
				for key, val := range more {
					res[key] = val
				}
				return res, nil
			}}}))
		utility := client.GetUtility()
		out := []any{}
		for i := 0; i < 2; i++ {
			ctx := plCtx(client, utility, nil)
			ctx.Spec = sdk.NewSpec(map[string]any{"base": "http://h", "prefix": "", "suffix": "",
				"path": "a", "method": "GET", "headers": map[string]any{}, "step": "s"})
			if _, err := utility.MakeRequest(ctx); err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if _, err := utility.MakeResponse(ctx); err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			out = append(out, []any{ctx.Result.Ok, ctx.Result.Body, fhErrCode(ctx.Result.Err)})
			res, err := client.Direct(map[string]any{"path": "b"})
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			out = append(out, []any{res["ok"], res["data"], res["err"]})
		}
		return out, calls
	}

	// What an operation and a raw request make of an answer, and the calls of
	// its json in two of each, without the cache and with it.
	for _, c := range []struct {
		name          string
		more          map[string]any
		ok            bool
		body          any
		code          string
		calls, cached int
	}{
		{"names-no-body", nil, true, record, "", 4, 2},
		{"nil-body", map[string]any{"body": nil}, true, nil, "", 0, 0},
		{"status-204", map[string]any{"status": 204}, true, nil, "", 0, 0},
		{"no-length", map[string]any{"headers": none}, true, nil, "", 0, 0},
		{"http-failure", map[string]any{"status": 500}, false, record, "request_status", 4, 4},
	} {
		want := []any{[]any{c.ok, c.body, c.code}, []any{c.ok, c.body, nil}}
		want = append(want, want...)
		for _, cache := range []bool{false, true} {
			// A project may start retry or the cache for every client.
			name, calls, off := c.name, c.calls, map[string]any{"active": false}
			feature := map[string]any{"retry": off, "cache": off}
			if cache {
				name, calls = name+"-through-the-cache", c.cached
				feature["cache"] = map[string]any{"active": true, "ttl": 10000}
			}
			t.Run(name, func(t *testing.T) {
				if cache {
					fhSkipWithout(t, "cache")
				}
				if got, count := read(t, c.more, feature); !reflect.DeepEqual(want, got) || calls != count {
					t.Errorf("expected %v with %d calls of json, got %v with %d", want, calls, got, count)
				}
			})
		}
	}
}

// A value that holds itself.
func plRing() map[string]any {
	ring := map[string]any{"list": []any{1}}
	ring["self"] = ring
	return ring
}

func plHoldsItself(val any) bool {
	ring, _ := val.(map[string]any)
	self, _ := ring["self"].(map[string]any)
	return nil != self && reflect.ValueOf(ring).Pointer() == reflect.ValueOf(self).Pointer()
}

// Maps that all hold one another, along more ways than a walk could take.
func plLinked(count int) any {
	maps := make([]any, count)
	for i := range maps {
		maps[i] = map[string]any{}
	}
	for _, one := range maps {
		one.(map[string]any)["all"] = append([]any{}, maps...)
	}
	return maps[0]
}

// A value a number of levels deep, and how deep one is.
func plNested(levels int) any {
	var out any = "end"
	for i := 0; i < levels; i++ {
		out = map[string]any{"in": out}
	}
	return out
}

func plLevels(val any) int {
	levels := 0
	for in, is := val.(map[string]any); is; in, is = in["in"].(map[string]any) {
		levels++
	}
	return levels
}

func TestPipelineValueThatHoldsItself(t *testing.T) {
	noText := func(at string) string { return pnNoText(at+".self", "a circular reference") }
	noForm := func(at string) string {
		return "request_body_encode \"" + at + "\" has no JSON form (a circular reference)"
	}
	// What a client says of options it refuses, less its own name.
	refusal := func(make func() error) string {
		err := make()
		_, said, _ := strings.Cut(fmt.Sprint(err), ": ")
		return fhErrCode(err) + " " + said
	}
	refused := func(path string) string {
		return "options_invalid the " + path + ".self option is a circular reference"
	}

	t.Run("an-entity-keeps-it", func(t *testing.T) {
		client, given := sdk.TestSDK(nil, nil), plRing()
		ent := plAnEntity(t, client)
		for name, hold := range map[string]func(...any) any{"data": ent.Data, "match": ent.Match} {
			handed, _ := hold(given).(map[string]any)
			given["late"], handed["mine"] = true, true
			again, _ := hold().(map[string]any)
			delete(given, "late")
			if !plHoldsItself(handed) || !plHoldsItself(again) || 2 != len(again) {
				t.Errorf("%s holds %v", name, core.Plain(again))
			}
		}
		for _, ent := range plEntities(client, given) {
			if held := ent.Match(); !plHoldsItself(held) {
				t.Errorf("the accessor of %s gave %v", ent.GetName(), core.Plain(held))
			}
		}
	})

	for op := range plSingle {
		driven := func(t *testing.T) (*plDriven, func(ent sdk.Entity, args map[string]any, ctrl map[string]any) error, sdk.Entity) {
			d := plDrive("`body.items`", true)
			pnByID(d, nil)
			ent := d.run(t, op, map[string]any{"id": "i1"}, nil)
			d.sent = nil
			return d, func(ent sdk.Entity, args map[string]any, ctrl map[string]any) error {
				base := ent.(sdk.ProjectNameEntityBase)
				_, err := map[string]func(map[string]any, map[string]any) (any, error){"load": base.Load,
					"create": base.Create, "update": base.Update, "patch": base.Patch, "remove": base.Remove}[op](args, ctrl)
				return err
			}, ent
		}

		t.Run("a-call-that-would-send-it-is-refused-by-name-"+op, func(t *testing.T) {
			d, call, ent := driven(t)
			byData, byMatch, given := ent.Make(), ent.Make(), noText("more")
			byData.Data(map[string]any{"id": plRing()})
			byMatch.Match(map[string]any{"id": plRing()})
			if "create" == op || "update" == op || "patch" == op {
				given = noForm("more.self")
			}
			for _, c := range []struct {
				name string
				err  error
				want string
			}{
				{"the call", call(ent.Make(), map[string]any{"id": "i1", "more": plRing()}, nil), given},
				{"the path", call(ent.Make(), map[string]any{"id": plRing()}, nil), noText("id")},
				{"the entity's data", call(byData, map[string]any{}, nil), noText("id")},
				{"the entity's match", call(byMatch, map[string]any{}, nil), noText("id")},
				{"ctrl", call(ent.Make(), map[string]any{"id": "i1"},
					map[string]any{"headers": map[string]any{"x-a": plRing()}}), noText("x-a")},
			} {
				if got := pnRefusal(c.err); c.want != got {
					t.Errorf("%s: got %s, want %s", c.name, got, c.want)
				}
			}
			if 0 != len(d.sent) {
				t.Errorf("%d request(s) went out", len(d.sent))
			}
		})

		t.Run("a-call-that-does-not-send-it-succeeds-"+op, func(t *testing.T) {
			d, call, ent := driven(t)
			ent.Data(plRing())
			ent.Match(plRing())
			if err := call(ent, map[string]any{"id": "i1"}, nil); nil != err || 1 != len(d.sent) {
				t.Errorf("%d request(s) went out, and %v", len(d.sent), err)
			}
		})

		t.Run("what-is-written-of-it-ends-"+op, func(t *testing.T) {
			d, call, ent := driven(t)
			explain := map[string]any{"mine": plRing()}
			failed := call(ent, map[string]any{"id": "i1", "more": plLinked(40)}, map[string]any{"explain": explain})
			for name, written := range map[string]any{"error": failed, "explain": explain, "context": d.ctx} {
				if text, err := json.Marshal(written); nil != err || !strings.Contains(string(text), "circular") {
					t.Errorf("%s: %s %v", name, text, err)
				}
			}
			ent.Data(plRing())
			if text := fmt.Sprint(ent); !strings.Contains(text, "self:a circular reference") {
				t.Errorf("the entity prints as %s", text)
			}
		})
	}

	t.Run("a-raw-request-that-would-send-it-is-refused-by-name", func(t *testing.T) {
		d := plDrive("`body.items`", true)
		for _, c := range []struct {
			args map[string]any
			want string
		}{
			{map[string]any{"path": "x", "method": "POST", "body": plRing()}, noForm("self")},
			{map[string]any{"path": "x", "query": map[string]any{"q": plRing()}}, noText("q")},
			{map[string]any{"path": "x/{v}", "params": map[string]any{"v": plRing()}}, noText("v")},
			{map[string]any{"path": "x", "headers": map[string]any{"h": plRing()}}, noText("h")},
			{map[string]any{"path": "x", "ctrl": map[string]any{"headers": map[string]any{"h": plRing()}}}, noText("h")},
		} {
			res, err := d.client.Direct(c.args)
			if got := pnRefusal(res["err"]); nil != err || c.want != got {
				t.Errorf("direct: got %s, want %s", got, c.want)
			}
			if _, err := d.client.Prepare(c.args); c.want != pnRefusal(err) {
				t.Errorf("prepare: got %s, want %s", pnRefusal(err), c.want)
			}
		}
		res, err := d.client.Graphql("query($v: V) { a(v: $v) }", map[string]any{"v": plRing()}, nil)
		if got := pnRefusal(res["err"]); nil != err || noForm("variables.v.self") != got {
			t.Errorf("graphql: got %s", got)
		}
		if 0 != len(d.sent) {
			t.Errorf("%d request(s) went out", len(d.sent))
		}
	})

	t.Run("an-option-is-refused-by-name", func(t *testing.T) {
		build := func(opts map[string]any) string {
			return refusal(func() error { _, err := sdk.NewProjectNameSDK(opts); return err })
		}
		for _, entry := range core.OPTION {
			opts := map[string]any{}
			testsupport.Place(opts, entry.Path, plRing())
			if got := build(opts); refused(entry.Path) != got {
				t.Errorf("got %s, want %s", got, refused(entry.Path))
			}
		}
		feature := core.OptionPath("feature")
		for path, held := range map[string]any{
			feature + ".mine.held": map[string]any{"mine": map[string]any{"held": plRing()}},
			feature + ".0.held":    []any{map[string]any{"name": "mine", "held": plRing()}},
		} {
			opts := map[string]any{}
			testsupport.Place(opts, feature, held)
			if got := build(opts); refused(path) != got {
				t.Errorf("got %s, want %s", got, refused(path))
			}
		}
	})

	seeded := func(record any) string {
		return refusal(func() (err error) {
			defer func() { err, _ = recover().(error) }()
			sdk.TestSDK(map[string]any{"entity": map[string]any{"thing": map[string]any{"a": record}}}, nil)
			return nil
		})
	}

	t.Run("a-seed-is-refused-by-name", func(t *testing.T) {
		if got := seeded(plRing()); refused(core.FeaturePath("test", "entity")+".thing.a") != got {
			t.Errorf("got %s", got)
		}
	})

	t.Run("200-levels-work-everywhere", func(t *testing.T) {
		d, deep := plDrive("`body.items`", true), map[string]any{"id": "i1", "deep": plNested(200)}
		if got := seeded(deep); " " != got {
			t.Errorf("a seed: %s", got)
		}
		ent := plAnEntity(t, d.client)
		for name, hold := range map[string]func(...any) any{"data": ent.Data, "match": ent.Match} {
			held, _ := hold(deep).(map[string]any)
			if got := plLevels(held["deep"]); 200 != got {
				t.Errorf("%s holds %d levels", name, got)
			}
		}
		for _, ent := range plEntities(d.client, deep) {
			held, _ := ent.Match().(map[string]any)
			if got := plLevels(held["deep"]); 200 != got {
				t.Errorf("the accessor of %s keeps %d levels", ent.GetName(), got)
			}
		}
		d.run(t, "create", deep, nil)
		if text, _ := d.sent[0].(string); 200 != strings.Count(text, `{"in":`) {
			t.Errorf("sent %s", text)
		}
	})
}
