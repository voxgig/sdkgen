package sdktest

import (
	"encoding/hex"
	"encoding/json"
	"strings"
	"testing"
)

// The content rule a file flow's steps share with apidef, which pins the same
// rows in its own content fixture: bytes as hex, text as a JSON string.
func TestFileContent(t *testing.T) {
	for _, row := range []struct {
		content  string
		size     int
		seed     int
		expected string
	}{
		{"bytes", 8, 0, "000007070e0e1515"},
		{"bytes", 6, 250, "fafa01010808"},
		{"bytes", 1, 9, "09"},
		{"bytes", 0, 3, ""},
		{"text", 6, 0, `"  ''.."`},
		{"text", 4, 94, `"~~%%"`},
		{"text", 3, 95, `"\n\n&"`},
	} {
		got := fileContent(row.content, row.size, row.seed)
		shown := hex.EncodeToString(got)
		if "text" == row.content {
			var raw strings.Builder
			encoder := json.NewEncoder(&raw)
			encoder.SetEscapeHTML(false)
			encoder.Encode(string(got))
			shown = strings.TrimSuffix(raw.String(), "\n")
		}
		if row.expected != shown {
			t.Errorf("%s %d %d: %s, expected %s", row.content, row.size, row.seed, shown, row.expected)
		}
	}

	pairs := hex.EncodeToString(fileContent("bytes", 512, 1))
	spaced := []string{}
	for i := 0; i < len(pairs); i += 2 {
		spaced = append(spaced, pairs[i:i+2])
	}
	for _, pair := range []string{"00 00", "ff ff", "0d 0d", "0a 0a", "22 22", "2d 2d"} {
		if !strings.Contains(strings.Join(spaced, " "), pair) {
			t.Errorf("a full write lacks the pair %s", pair)
		}
	}
	text := string(fileContent("text", 192, 1))
	for _, pair := range []string{"\n\n", `""`, "--"} {
		if !strings.Contains(text, pair) {
			t.Errorf("a full text write lacks the pair %q", pair)
		}
	}
}
