package core

import (
	"strings"

	vs "github.com/voxgig/struct"
)

// What a server calls an error's kind, less its separators, by the SDK's code.
var graphqlKinds = []struct {
	code  string
	words []string
}{
	{"request_notfound", []string{"NOTFOUND"}},
	{"request_auth", []string{"AUTH", "FORBIDDEN", "ACCESSDENIED", "INSUFFICIENTSCOPES"}},
	{"request_ratelimit", []string{"RATELIMIT", "TOOMANY", "THROTTLED"}},
	{"request_invalid", []string{"BADUSERINPUT", "VALIDATION", "INVALID"}},
}

// GraphqlErrorCode is the SDK's code for a GraphQL error. A server names its
// kind in `extensions.code`, in `extensions.type` or beside the message in
// `type`; the first of them that says one listed above decides.
func GraphqlErrorCode(gqlerr any) string {
	ext := vs.GetProp(gqlerr, "extensions")
	for _, val := range []any{vs.GetProp(ext, "code"), vs.GetProp(ext, "type"), vs.GetProp(gqlerr, "type")} {
		kind, _ := val.(string)
		said := strings.Map(func(r rune) rune {
			if ('A' <= r && r <= 'Z') || ('0' <= r && r <= '9') {
				return r
			}
			return -1
		}, strings.ToUpper(kind))
		for _, known := range graphqlKinds {
			for _, word := range known.words {
				if strings.Contains(said, word) {
					return known.code
				}
			}
		}
	}
	return "request_graphql"
}
