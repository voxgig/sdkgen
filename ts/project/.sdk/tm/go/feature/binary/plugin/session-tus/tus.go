// Package sessiontus is the binary feature's session-tus plugin: tus 1.0.0,
// the core protocol. The client sends Tus-Resumable on every request,
// appends with Upload-Offset, and reads the offset back from the answer; no
// extension is asked for. It imports no part of the SDK that reads the
// generated config, since that imports it.
package sessiontus

import (
	"regexp"
	"strconv"
	"strings"

	"GOMODULE/core/session"
)

const tusVersion = "1.0.0"

const appendType = "application/offset+octet-stream"

const maxSafeInteger = 1<<53 - 1

var digitsOnly = regexp.MustCompile(`^\d+$`)

type plugin struct{}

// Plugin is the definition the generated config lists for the binary feature.
var Plugin = plugin{}

func (plugin) PluginName() string { return "session-tus" }
func (plugin) Dialect() string    { return "tus" }
func (plugin) Revision() string   { return "tus 1.0.0" }

func (plugin) OffsetHeaders() map[string]string {
	return map[string]string{"tus-resumable": tusVersion}
}

func (plugin) AppendHeaders(offset int64, _ int64, _ bool) map[string]string {
	return map[string]string{
		"tus-resumable": tusVersion,
		"upload-offset": strconv.FormatInt(offset, 10),
		"content-type":  appendType,
	}
}

// Digits only; fits false when the value is past a safe integer.
func (plugin) OffsetOf(headers map[string]string) (int64, bool, bool) {
	return headerInteger(headers, "upload-offset")
}

func (plugin) SizeOf(headers map[string]string) (int64, bool, bool) {
	return headerInteger(headers, "upload-length")
}

func headerInteger(headers map[string]string, name string) (int64, bool, bool) {
	text := strings.TrimSpace(headers[name])
	if !digitsOnly.MatchString(text) {
		return 0, false, true
	}
	n, err := strconv.ParseInt(text, 10, 64)
	if nil != err || maxSafeInteger < n {
		return 0, true, false
	}
	return n, true, true
}

// Link is what the dialect puts on the wire at a URL that an answer hands out.
func (p plugin) Link() *session.Link {
	return &session.Link{
		Offset: func(int64) session.Asked { return session.Asked{Method: "HEAD", Headers: p.OffsetHeaders()} },
		Append: func(offset, length, _ int64, last bool) session.Asked {
			return session.Asked{Method: "PATCH", Headers: p.AppendHeaders(offset, length, last)}
		},
		Abandon: func() session.Asked { return session.Asked{Method: "DELETE", Headers: p.OffsetHeaders()} },
		Told: func(answer session.Answer) session.Told {
			return session.Told{
				Offset: session.Read(p.OffsetOf(answer.Headers)), Size: session.Read(p.SizeOf(answer.Headers)),
			}
		},
		Far: session.Far{Asked: p.asked, Answer: p.answer},
	}
}

func (p plugin) asked(method string, headers map[string]string) (string, session.Count) {
	if "PATCH" == method {
		return "append", session.Read(p.OffsetOf(headers))
	}
	if "HEAD" == method {
		return "offset", session.Count{}
	}
	return "abandon", session.Count{}
}

func (p plugin) answer(held session.Held) (int, map[string]string, any) {
	status, headers := 204, p.OffsetHeaders()
	if "abandon" != held.Phase {
		headers["upload-offset"] = strconv.FormatInt(held.Offset, 10)
	}
	if "offset" == held.Phase {
		status = 200
		if held.Size.Said {
			headers["upload-length"] = strconv.FormatInt(held.Size.N, 10)
		}
	}
	return status, headers, nil
}
