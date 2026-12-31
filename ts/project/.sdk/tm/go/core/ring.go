package core

import (
	"reflect"
	"strconv"
	"strings"

	vs "github.com/voxgig/struct"
)

// A value nested deeper than this is read again by a walk that remembers where
// it has been, as one that holds itself has no end.
const ringDepth = 64

// CopyOf is a value's own copy: its maps and lists anew, all else as it is. One
// that holds itself gets a copy that holds itself in the same places.
func CopyOf(val any) any {
	tree := copier{}
	if out := tree.copy(val, 0); !tree.deep {
		return out
	}
	return graphCopy(val, nil)
}

func graphCopy(val any, leaf func(val any) any) any {
	graph := copier{made: map[nodeKey]any{}, leaf: leaf}
	return graph.copy(val, 0)
}

// Without a table of the copies it has made, a copier stops where a value is deep.
type copier struct {
	made map[nodeKey]any
	leaf func(val any) any
	deep bool
}

func (c *copier) copy(val any, depth int) any {
	if nil == c.made && ringDepth < depth {
		c.deep = true
	}
	if c.deep {
		return nil
	}
	switch node := val.(type) {
	case map[string]any:
		out := make(map[string]any, len(node))
		if made, met := c.met(val, out); met {
			return made
		}
		for name, item := range node {
			out[name] = c.copy(item, depth+1)
		}
		return out
	case []any:
		out := make([]any, len(node))
		if made, met := c.met(val, out); met {
			return made
		}
		for i, item := range node {
			out[i] = c.copy(item, depth+1)
		}
		return out
	case *vs.ListRef[any]:
		list, _ := c.copy(node.List, depth).([]any)
		return &vs.ListRef[any]{List: list}
	}
	if nil != c.leaf {
		return c.leaf(val)
	}
	return val
}

// The copy made of a map or a list before, else this one from now on.
func (c *copier) met(node any, copied any) (any, bool) {
	if nil == c.made || vs.IsEmpty(node) {
		return nil, false
	}
	key := keyOf(reflect.ValueOf(node))
	made, met := c.made[key]
	if !met {
		c.made[key] = copied
	}
	return made, met
}

// RingAt is the place where a value first meets one that holds it, and whether
// it does.
func RingAt(val any) (string, bool) {
	if !deeper(val, ringDepth) {
		return "", false
	}
	at, found := ringAt(val, map[nodeKey]bool{})
	return strings.Join(at, "."), found
}

// Whether a value is nested deeper than this many levels.
func deeper(val any, levels int) bool {
	switch node := val.(type) {
	case map[string]any:
		for _, item := range node {
			if 0 == levels || deeper(item, levels-1) {
				return true
			}
		}
	case []any:
		for _, item := range node {
			if 0 == levels || deeper(item, levels-1) {
				return true
			}
		}
	case *vs.ListRef[any]:
		return deeper(node.List, levels)
	}
	return false
}

// The nodes a walk has met: true while it is within one, false from then on.
func ringAt(val any, within map[nodeKey]bool) ([]string, bool) {
	if ref, is := val.(*vs.ListRef[any]); is {
		val = ref.List
	}
	names, _ := val.(map[string]any)
	list, _ := val.([]any)
	if 0 == len(names)+len(list) {
		return nil, false
	}
	key := keyOf(reflect.ValueOf(val))
	if open, met := within[key]; met {
		return nil, open
	}
	within[key] = true
	for _, name := range vs.KeysOf(names) {
		if at, found := ringAt(names[name], within); found {
			return append([]string{name}, at...), true
		}
	}
	for i, item := range list {
		if at, found := ringAt(item, within); found {
			return append([]string{strconv.Itoa(i)}, at...), true
		}
	}
	within[key] = false
	return nil, false
}
