// Package sessiongraph is the binary feature's session-graph plugin: Microsoft
// Graph's upload session, ranges put to the URL that createUploadSession answers,
// which says in JSON what it still expects. It imports no part of the SDK that
// reads the generated config, since that imports it.
package sessiongraph

import (
	"regexp"
	"strconv"
	"strings"

	"GOMODULE/core/session"
)

const revision = "microsoft graph 1.0"

// Each append but the last is a multiple of this, and each is under 60 MiB.
const grain = 327680
const most = 191 * grain

const maxSafeInteger = 1<<53 - 1

var expected = regexp.MustCompile(`^\s*(\d+)\s*-\s*\d*\s*$`)
var sent = regexp.MustCompile(`^bytes (\d+)`)

type plugin struct{}

// Plugin is the definition the generated config lists for the binary feature.
var Plugin = plugin{}

func (plugin) PluginName() string { return "session-graph" }
func (plugin) Dialect() string    { return "graph" }
func (plugin) Revision() string   { return revision }

// Link is what the dialect puts on the wire at a URL that an answer hands out.
func (plugin) Link() *session.Link {
	return &session.Link{
		Signals: true, Grain: grain, Most: most, Full: true, Sized: true, Bodied: true,
		Offset: func(int64) session.Asked { return session.Asked{Method: "GET"} },
		Append: func(offset, length, size int64, _ bool) session.Asked {
			return session.Asked{Method: "PUT", Headers: map[string]string{
				"content-range": "bytes " + strconv.FormatInt(offset, 10) + "-" +
					strconv.FormatInt(offset+length-1, 10) + "/" + strconv.FormatInt(size, 10),
			}}
		},
		Abandon: func() session.Asked { return session.Asked{Method: "DELETE"} },
		Told:    told,
		Far:     session.Far{Asked: asked, Answer: answer},
	}
}

// An offset read never completes an upload: the URL is gone once one is.
func told(answer session.Answer) session.Told {
	if "append" == answer.Phase && (200 == answer.Status || 201 == answer.Status) {
		return session.Told{Complete: true, HasComplete: true}
	}
	if answer.Status < 200 || 300 <= answer.Status {
		return session.Told{}
	}
	record, _ := answer.Record.(map[string]any)
	return session.Told{
		Offset: offsetOf(record, answer.Size), HasComplete: true, Expires: record["expirationDateTime"],
	}
}

// The lowest start of the ranges a session expects: its list need not name
// each of them. Unfit where the answer holds no list that can be read.
func offsetOf(record map[string]any, size int64) session.Count {
	ranges, listed := record["nextExpectedRanges"].([]any)
	lowest := size
	for i, one := range ranges {
		text, _ := one.(string)
		start := countOf(expected, text)
		listed = listed && start.Said
		if 0 == i || start.N < lowest {
			lowest = start.N
		}
	}
	return session.Count{N: lowest, Said: listed, Unfit: !listed}
}

func countOf(form *regexp.Regexp, text string) session.Count {
	found := form.FindStringSubmatch(text)
	if nil == found {
		return session.Count{}
	}
	n, err := strconv.ParseInt(found[1], 10, 64)
	return session.Read(n, true, nil == err && n <= maxSafeInteger)
}

func asked(method string, headers map[string]string) (string, session.Count) {
	switch method {
	case "GET":
		return "offset", session.Count{}
	case "DELETE":
		return "abandon", session.Count{}
	}
	return "append", countOf(sent, strings.TrimSpace(headers["content-range"]))
}

func answer(held session.Held) (int, map[string]string, any) {
	appended := "append" == held.Phase
	switch {
	case "abandon" == held.Phase:
		return 204, nil, nil
	case held.Complete && appended:
		return 201, nil, held.Record
	case held.Complete:
		return 404, nil, nil
	}
	status := 200
	if appended {
		status = 202
	}
	return status, nil, map[string]any{
		"expirationDateTime": held.Expires,
		"nextExpectedRanges": []any{strconv.FormatInt(held.Offset, 10) + "-"},
	}
}
