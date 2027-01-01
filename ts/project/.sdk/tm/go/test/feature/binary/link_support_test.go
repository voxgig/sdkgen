package binarytest

import (
	"io"
	"net/http"
	"slices"
	"sort"
	"strings"

	vs "github.com/voxgig/struct"

	sdk "GOMODULE"
	"GOMODULE/core"
)

// What the suites of a file that goes by a link share.

// How a slot's link is come by is its kind: an action hands one out at each
// call, a load answers the record that states one, and what a create or an
// update answered is the only record that will. `complete` is the operation that
// ends a write, as the model states it.
type linkSlot struct {
	slot
	way      string
	kind     string
	complete map[string]any
	rank     int
}

// The slots, as the generator makes them: each link a point states, by its slot
// and direction, an action's first, then a plain load's, then a plain create's.
// One that opens an upload session of `sessions` comes after any to the file.
func linkSlots(sessions []string) []linkSlot {
	acc, out := accessors(probe), []linkSlot{}
	for _, entity := range vs.KeysOf(binaryConfig["entity"]) {
		accessor, has := acc[entity]
		if !has {
			continue
		}
		found := []linkSlot{}
		for _, op := range []string{"load", "list", "create", "update", "patch", "remove"} {
			for _, point := range opPoints(entity, op) {
				kind, rank := "record", 3
				switch {
				case "" != action(point):
					kind, rank = "action", 0
				case "load" == op:
					kind, rank = "load", 1
				case "create" == op:
					rank = 2
				}
				links, _ := point["links"].([]any)
				for _, one := range links {
					link, _ := one.(map[string]any)
					name, _ := link["slot"].(string)
					way, _ := link["dir"].(string)
					session, _ := link["session"].(string)
					made := linkSlot{slot: slot{entity, accessor, name, op, point}, way: way, kind: kind, rank: rank,
						complete: core.ToMapAny(link["complete"])}
					if "" != session {
						made.rank += 4
					}
					if "" == session || ("write" == way && slices.Contains(sessions, session)) {
						found = append(found, made)
					}
				}
			}
		}
		sort.SliceStable(found, func(i, j int) bool { return found[i].rank < found[j].rank })
		for _, one := range found {
			if !slices.ContainsFunc(out, func(held linkSlot) bool {
				return entity == held.entity && one.slot.slot == held.slot.slot && one.way == held.way
			}) {
				out = append(out, one)
			}
		}
	}
	return out
}

// The first of these slots that takes a file of any size at its own endpoint, by no link.
func takesAny(writes []slot) (slot, bool) {
	linked := []linkSlot{}
	if has["indirect"] {
		linked = linkSlots([]string{"graph", "google", "ietf", "tus"})
	}
	for _, one := range writes {
		if !slices.ContainsFunc(linked, func(link linkSlot) bool {
			return "write" == link.way && one.entity == link.entity && one.slot == link.slot.slot
		}) {
			return one, true
		}
	}
	return slot{}, false
}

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
