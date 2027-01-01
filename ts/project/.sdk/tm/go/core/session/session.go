// Package session is what the dialects say of an upload session at a URL. The
// generated config imports them, so this imports nothing of the SDK.
package session

type Asked struct {
	Method  string
	Headers map[string]string
}

// Count is a number of bytes, Unfit where what states it cannot be read.
type Count struct {
	N     int64
	Said  bool
	Unfit bool
}

func Bytes(n int64) Count { return Count{N: n, Said: true} }

func Read(n int64, stated bool, fits bool) Count {
	return Count{N: n, Said: stated && fits, Unfit: !fits}
}

type Answer struct {
	Phase   string
	Status  int
	Headers map[string]string
	Record  any
	Size    int64
}

type Told struct {
	Offset      Count
	Size        Count
	Limit       int64
	Complete    bool
	HasComplete bool
	Expires     any
}

type Held struct {
	Phase    string
	Offset   int64
	Size     Count
	Complete bool
	Expires  any
	Record   any
}

// Far is the other end of a dialect, as the mock speaks it.
type Far struct {
	Asked  func(method string, headers map[string]string) (phase string, offset Count)
	Answer func(held Held) (status int, headers map[string]string, json any)
}

// Full has no empty append, Sized needs the size first, and Bodied answers in
// JSON. Partial is the status of an append taken, beside each 2xx.
type Link struct {
	Signals bool
	Full    bool
	Sized   bool
	Bodied  bool
	Partial int
	Grain   int64
	Most    int64
	Offset  func(size int64) Asked
	Append  func(offset, length, size int64, last bool) Asked
	Abandon func() Asked
	Told    func(answer Answer) Told
	Far     Far
}
