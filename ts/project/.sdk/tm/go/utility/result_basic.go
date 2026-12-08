package utility

import (
	"fmt"
	"strings"

	"GOMODULE/core"
)

func resultBasicUtil(ctx *core.Context) *core.Result {
	response := ctx.Response
	result := ctx.Result

	if result != nil && response != nil {
		result.Status = response.Status
		result.StatusText = response.StatusText

		if result.Status >= 400 {
			msg := "request: " + fmt.Sprintf("%d", result.Status) + ": " + result.StatusText +
				credentialHint(ctx, result.Status)
			if result.Err != nil {
				prevmsg := result.Err.Error()
				result.Err = ctx.MakeError("request_status", prevmsg+": "+msg)
			} else {
				result.Err = ctx.MakeError("request_status", msg)
			}
		} else if response.Err != nil {
			result.Err = response.Err
		}
	}

	return result
}

// A 401 or 403 to a request the auth step marked as sent without a
// credential says so, and names the options that set one. No mark, no hint.
func credentialHint(ctx *core.Context, status int) string {
	mark, _ := ctx.Out["credential"].(map[string]any)
	needs, _ := mark["needs"].([]any)
	if (401 != status && 403 != status) || false != mark["sent"] || 0 == len(needs) {
		return ""
	}
	if true == mark["off"] {
		return ": no credential was sent: auth is switched off for this client"
	}
	names := make([]string, 0, len(needs))
	for _, name := range needs {
		names = append(names, fmt.Sprint(name))
	}
	plural := ""
	if 1 < len(needs) {
		plural = "s"
	}
	return ": no credential was sent: set the " + strings.Join(names, " and ") + " option" + plural + " to send one"
}
