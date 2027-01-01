package binarytest

import (
	"io"
	"net/http"
	"slices"
	"strings"

	sdk "GOMODULE"
	"GOMODULE/core"
)

// What the suites of a file that goes by a link share.

// The operations that move the slot's bytes themselves.
func directOps(ref linkSlot) []string {
	side, ops := "response", []string{"load"}
	if "write" == ref.way {
		side, ops = "body", []string{"create", "update", "patch"}
	}
	return slices.DeleteFunc(ops, func(op string) bool {
		return !slices.ContainsFunc(opPoints(ref.entity, op), func(point map[string]any) bool {
			return rawBinary(core.ToMapAny(point[side])) && ref.slot.slot == action(point)
		})
	})
}

// Runs with the slot's links stated as `facts`, in place of the model's.
func stating[T any](ref linkSlot, facts []any, run func() T) T {
	entity, ok := vsGet(binaryConfig, "entity", ref.entity).(map[string]any)
	if !ok {
		return run()
	}
	links, paths := ref.point["links"], entity["links"]
	held, _ := paths.([]any)
	stated := slices.Clone(held)
	for _, fact := range facts {
		stated = append(stated, vsGet(fact, "url"))
	}
	ref.point["links"], entity["links"] = facts, stated
	defer func() { ref.point["links"], entity["links"] = links, paths }()
	return run()
}

// Answers the storage's first requests with these, each a refusal or a 202 to ask again.
func refusing(s *linkWorld, statuses ...int) {
	s.holds = func(n int, w http.ResponseWriter, _ *http.Request) bool {
		if len(statuses) < n {
			return false
		}
		w.Header().Set("Retry-After", "0")
		w.WriteHeader(statuses[n-1])
		return true
	}
}

// Gives each answer from `base` beside an error, if any, and says which are still held.
func heldBodies(client *sdk.ProjectNameSDK, base string, beside error) func() []int {
	utility, bodies := client.GetRootCtx().Utility, []*closingBody{}
	next := utility.Fetcher
	utility.Fetcher = func(ctx *core.Context, url string, def map[string]any) (any, error) {
		got, err := next(ctx, url, def)
		answer, ok := got.(map[string]any)
		if !ok || !strings.HasPrefix(url, base) {
			return got, err
		}
		body := &closingBody{Reader: answer["body"].(io.Reader)}
		answer["body"], bodies = body, append(bodies, body)
		return answer, beside
	}
	return func() []int {
		held := []int{}
		for i, body := range bodies {
			if !body.wasClosed() {
				held = append(held, i)
			}
		}
		return held
	}
}
