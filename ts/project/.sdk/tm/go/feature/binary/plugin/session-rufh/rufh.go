// Package sessionrufh is the binary feature's session-rufh plugin, pinned to
// draft-ietf-httpbis-resumable-upload-16, interop version 11. It imports
// nothing of the SDK, since the generated config imports it.
package sessionrufh

import (
	"regexp"
	"strconv"
	"strings"
)

const revision = "draft-ietf-httpbis-resumable-upload-16"

const interopVersion = "11"

const appendType = "application/partial-upload"

const maxSafeInteger = 1<<53 - 1

var digitsOnly = regexp.MustCompile(`^\d+$`)

var appendSize = regexp.MustCompile(`^\s*max-append-size\s*=\s*(\d+)\s*(?:;.*)?$`)

type plugin struct{}

// Plugin is the definition the generated config lists for the binary feature.
var Plugin = plugin{}

func (plugin) PluginName() string { return "session-rufh" }
func (plugin) Dialect() string    { return "ietf" }
func (plugin) Revision() string   { return revision }

func (plugin) OffsetHeaders() map[string]string {
	return map[string]string{"upload-draft-interop-version": interopVersion}
}

func (plugin) AppendHeaders(offset int64, _ int64, last bool) map[string]string {
	complete := "?0"
	if last {
		complete = "?1"
	}
	return map[string]string{
		"upload-draft-interop-version": interopVersion,
		"upload-offset":                strconv.FormatInt(offset, 10),
		"upload-complete":              complete,
		"content-type":                 appendType,
	}
}

func (plugin) OffsetOf(headers map[string]string) (int64, bool, bool) {
	return headerInteger(headers, "upload-offset")
}

func (plugin) SizeOf(headers map[string]string) (int64, bool, bool) {
	return headerInteger(headers, "upload-length")
}

// Upload-Complete is a structured boolean; anything else says nothing.
func (plugin) CompleteOf(headers map[string]string) (complete bool, stated bool) {
	switch bareItem(headers, "upload-complete") {
	case "?1":
		return true, true
	case "?0":
		return false, true
	}
	return false, false
}

// Only max-append-size bounds an append, and zero is no bound.
func (plugin) LimitOf(headers map[string]string) (int64, bool) {
	for _, item := range strings.Split(headers["upload-limit"], ",") {
		if m := appendSize.FindStringSubmatch(item); nil != m {
			n, err := strconv.ParseInt(m[1], 10, 64)
			if nil == err && 0 < n && n <= maxSafeInteger {
				return n, true
			}
		}
	}
	return 0, false
}

// A header's value without the parameters a structured field may carry.
func bareItem(headers map[string]string, name string) string {
	text, _, _ := strings.Cut(headers[name], ";")
	return strings.TrimSpace(text)
}

func headerInteger(headers map[string]string, name string) (int64, bool, bool) {
	text := bareItem(headers, name)
	if !digitsOnly.MatchString(text) {
		return 0, false, true
	}
	n, err := strconv.ParseInt(text, 10, 64)
	if nil != err || maxSafeInteger < n {
		return 0, true, false
	}
	return n, true, true
}
