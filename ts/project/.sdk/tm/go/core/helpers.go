package core

import (
	"fmt"
	"maps"
	"slices"
	"strings"
)

// UnsupportedOp is returned by entity stub methods for operations the API does
// not define: the ProjectNameEntityBase interface requires every CRUD method
// of every entity, so an absent one errors at runtime.
func UnsupportedOp(opname, entityname string) (any, error) {
	return nil, fmt.Errorf("operation '%s' not supported by entity '%s'", opname, entityname)
}

// Allowed reports whether a comma-separated allow option names the item:
// whole names, any case.
func Allowed(names any, item string) bool {
	list, ok := names.(string)
	if !ok || "" == item {
		return false
	}
	for _, name := range strings.Split(list, ",") {
		if strings.EqualFold(strings.TrimSpace(name), item) {
			return true
		}
	}
	return false
}

// DropHeaders removes the headers of these lower-case names, however each is spelled.
func DropHeaders(headers map[string]any, names ...string) {
	for key := range headers {
		if slices.Contains(names, strings.ToLower(key)) {
			delete(headers, key)
		}
	}
}

// DirectCtrl returns the control of a direct call, with the headers the call
// passes beside it over the control's own.
func DirectCtrl(fetchargs map[string]any) map[string]any {
	ctrl := map[string]any{}
	maps.Copy(ctrl, ToMapAny(fetchargs["ctrl"]))
	if own := headersOf(fetchargs["headers"]); nil != own {
		headers := map[string]any{}
		maps.Copy(headers, headersOf(ctrl["headers"]))
		for name := range own {
			DropHeaders(headers, strings.ToLower(name))
		}
		maps.Copy(headers, own)
		ctrl["headers"] = headers
	}
	return ctrl
}

func ToMapAny(v any) map[string]any {
	if v == nil {
		return nil
	}
	if m, ok := v.(map[string]any); ok {
		return m
	}
	return nil
}

func ToInt(v any) int {
	switch n := v.(type) {
	case int:
		return n
	case float64:
		return int(n)
	case float32:
		return int(n)
	case int64:
		return int(n)
	default:
		return -1
	}
}

func getCtxProp(m map[string]any, key string) any {
	if m == nil {
		return nil
	}
	return m[key]
}
