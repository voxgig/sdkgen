package utility

import (
	"math"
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

func TestTransferNumbers(t *testing.T) {
	for _, header := range []string{"bytes 5-2/*", "bytes 0-9/5", "bytes 0-9/9", "bytes +0-9/10",
		"bytes 0x0-9/10", "bytes 0-9/99999999999999999999", "bytes 0-9/9007199254740993", "bytes 0-9",
		"Bytes 0-9/10", "bytes  0-9/10"} {
		if nil != core.ContentRange(header) {
			t.Errorf("%q was read", header)
		}
	}
	if got := core.ContentRange("bytes 0-9/10"); nil == got || 0 != got.First || 9 != got.Last || 10 != got.Total {
		t.Errorf("bytes 0-9/10: %+v", got)
	}
	if got := core.ContentRange("bytes 3-4/*"); nil == got || got.HasTotal {
		t.Errorf("bytes 3-4/*: %+v", got)
	}

	for _, row := range []struct {
		asked  core.BinaryRange
		header string
		taken  bool
	}{
		{core.BinaryRange{Start: 0, Length: 10}, "bytes 0-9/*", true},
		{core.BinaryRange{Start: 5, Length: 10}, "bytes 5-7/8", true},
		{core.BinaryRange{Start: 5, Length: 10}, "bytes 5-7/*", false},
		{core.BinaryRange{Last: 4}, "bytes 6-9/10", true},
		{core.BinaryRange{Last: 10}, "bytes 0-9/*", false},
		{core.BinaryRange{Last: 3}, "bytes 6-9/10", false},
		{core.BinaryRange{Last: 100}, "bytes 900-999/1000", true},
		{core.BinaryRange{Last: 100}, "bytes 998-999/1000", false},
		{core.BinaryRange{Last: 100}, "bytes 0-69/70", true},
	} {
		asked := row.asked
		if taken := core.RangeAnswered(&asked, core.ContentRange(row.header)); row.taken != taken {
			t.Errorf("%+v %q: taken %v", row.asked, row.header, taken)
		}
	}
	if core.RangeAnswered(nil, core.ContentRange("bytes 0-9/10")) {
		t.Error("a 206 to no range was taken")
	}

	for _, bad := range []any{-1, math.NaN(), math.Inf(1), 1.5, "10", nil, float64(1 << 53), int64(1 << 53)} {
		if 7 != core.NumericOption(bad, 7, 0) {
			t.Errorf("%v was taken", bad)
		}
	}
	if 0 != core.NumericOption(0, 7, 0) || 7 != core.NumericOption(0, 7, 1) || 3 != core.NumericOption(3.0, 7, 1) {
		t.Error("a whole number in range was not taken")
	}

	for _, row := range []struct {
		value    string
		n        int64
		declared bool
		fits     bool
	}{
		{"10", 10, true, true}, {" 10 ", 10, true, true}, {"0x10", 0, false, true}, {"-1", 0, false, true},
		{"1e3", 0, false, true}, {"", 0, false, true}, {"9007199254740991", 9007199254740991, true, true},
		{"9007199254740992", 0, true, false}, {"99999999999999999999", 0, true, false},
	} {
		n, declared, fits := core.HeaderInteger(map[string]any{"content-length": row.value}, "Content-Length")
		if row.n != n || row.declared != declared || row.fits != fits {
			t.Errorf("%q: %d %v %v", row.value, n, declared, fits)
		}
	}
}
