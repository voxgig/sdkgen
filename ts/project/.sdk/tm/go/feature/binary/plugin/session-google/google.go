// Package sessiongoogle is the binary feature's session-google plugin: Google's
// resumable upload, ranges put to the URL that opening one answers. Its status says
// whether the file is there, and a header how much of it is until then. It imports
// no part of the SDK that reads the generated config, since that imports it.
package sessiongoogle

import (
	"regexp"
	"strconv"
	"strings"

	"GOMODULE/core/session"
)

const revision = "google resumable upload"

const partial = 308

// Each append but the last is a multiple of this.
const grain = 262144

const maxSafeInteger = 1<<53 - 1

var held = regexp.MustCompile(`(?i)^\s*bytes=0-(\d+)\s*$`)
var sent = regexp.MustCompile(`^bytes (\d+)`)

type plugin struct{}

// Plugin is the definition the generated config lists for the binary feature.
var Plugin = plugin{}

func (plugin) PluginName() string { return "session-google" }
func (plugin) Dialect() string    { return "google" }
func (plugin) Revision() string   { return revision }

// Link is what the dialect puts on the wire at a URL that an answer hands out.
func (plugin) Link() *session.Link {
	return &session.Link{
		Signals: true, Grain: grain, Sized: true, Partial: partial,
		Offset: func(size int64) session.Asked {
			return session.Asked{Method: "PUT", Headers: map[string]string{
				"content-length": "0", "content-range": "bytes */" + strconv.FormatInt(size, 10),
			}}
		},
		Append: func(offset, length, size int64, _ bool) session.Asked {
			part := "*"
			if 0 != length {
				part = strconv.FormatInt(offset, 10) + "-" + strconv.FormatInt(offset+length-1, 10)
			}
			return session.Asked{Method: "PUT", Headers: map[string]string{
				"content-range": "bytes " + part + "/" + strconv.FormatInt(size, 10),
			}}
		},
		Abandon: func() session.Asked {
			return session.Asked{Method: "DELETE", Headers: map[string]string{"content-length": "0"}}
		},
		Told: told,
		Far:  session.Far{Asked: asked, Answer: answer},
	}
}

func told(answer session.Answer) session.Told {
	switch answer.Status {
	case partial:
		return session.Told{Offset: offsetOf(answer.Headers), HasComplete: true}
	case 200, 201:
		out := session.Told{Complete: true, HasComplete: true}
		if "offset" == answer.Phase {
			out.Offset = session.Bytes(answer.Size)
		}
		return out
	}
	return session.Told{}
}

// How many bytes are held: none where the answer names no range.
func offsetOf(headers map[string]string) session.Count {
	if "" == headers["range"] {
		return session.Bytes(0)
	}
	last := countOf(held, headers["range"])
	return session.Count{N: last.N + 1, Said: last.Said, Unfit: !last.Said}
}

func countOf(form *regexp.Regexp, text string) session.Count {
	found := form.FindStringSubmatch(text)
	if nil == found {
		return session.Count{}
	}
	n, err := strconv.ParseInt(found[1], 10, 64)
	return session.Read(n, true, nil == err && n < maxSafeInteger)
}

func asked(method string, headers map[string]string) (string, session.Count) {
	if "DELETE" == method {
		return "abandon", session.Count{}
	}
	text := strings.TrimSpace(headers["content-range"])
	from := countOf(sent, text)
	if !from.Said && !strings.HasSuffix(text, "/0") {
		return "offset", session.Count{}
	}
	return "append", session.Bytes(from.N)
}

func answer(of session.Held) (int, map[string]string, any) {
	if "abandon" == of.Phase {
		return 499, nil, nil
	}
	if of.Complete {
		return 200, nil, of.Record
	}
	if 0 == of.Offset {
		return partial, nil, nil
	}
	return partial, map[string]string{"range": "bytes=0-" + strconv.FormatInt(of.Offset-1, 10)}, nil
}
