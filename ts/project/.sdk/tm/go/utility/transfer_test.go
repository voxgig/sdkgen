package utility

import (
	"net/url"
	"testing"

	"GOMODULE/core"
)

func TestTransferHopRule(t *testing.T) {
	listed := &core.Context{Options: map[string]any{"feature": map[string]any{
		"binary": map[string]any{"hosts": []any{"files.example.com"}}}}}
	read := &core.Transfer{Direction: "read"}
	write := &core.Transfer{Direction: "write"}

	for _, row := range []struct {
		ctx      *core.Context
		transfer *core.Transfer
		from, to string
		refused  bool
	}{
		{nil, read, "https://api.example.com/a", "https://cdn.example.net/b", false},
		{nil, read, "https://api.example.com/a", "http://cdn.example.net/b", true},
		{nil, read, "https://api.example.com/a", "http://api.example.com/b", true},
		{nil, read, "https://127.0.0.1:1/a", "http://localhost:2/b", true},
		{nil, read, "http://api.example.com/a", "http://cdn.example.net/b", true},
		{nil, read, "https://api.example.com/a", "ftp://cdn.example.net/b", true},
		{nil, read, "http://127.0.0.1:1/a", "http://localhost:2/b", false},
		{listed, read, "http://api.example.com/a", "http://files.example.com/b", false},
		{listed, read, "https://api.example.com/a", "http://files.example.com/b", true},
		{nil, write, "https://api.example.com/a", "https://cdn.example.net/b", true},
		{nil, write, "https://api.example.com/a", "https://api.example.com/b", false},
	} {
		from, _ := url.Parse(row.from)
		to, _ := url.Parse(row.to)
		why := hopRefusal(row.ctx, row.transfer, map[string]any{}, from, to)
		if row.refused == ("" == why) {
			t.Errorf("%s %s -> %s: refused %v, expected %v (%s)",
				row.transfer.Direction, row.from, row.to, "" != why, row.refused, why)
		}
	}
}
