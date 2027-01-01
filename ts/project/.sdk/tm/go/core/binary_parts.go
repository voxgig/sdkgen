package core

// What a loop of the SDK hears of a call that it makes, with lowercased header names.
type Heard struct {
	Of      *HeardOf
	Sent    bool
	Status  int
	Record  any
	Headers map[string]any
}

// What the call is to an upload of so many parts, for the mock of test mode.
type HeardOf struct {
	Entity string
	Key    any
	Role   string
	Index  int64
	Count  int64
}

// PartsFar is the API where a file goes in parts, as the mock stands for it.
type PartsFar interface {
	// Nil where the mock has to answer.
	Answer(mock PartsMock, ctx *Context, fetchdef map[string]any) (map[string]any, error)
	// A create is about to keep this record.
	Opened(ctx *Context, record map[string]any)
	// False where the file is of no part.
	Takes(mock PartsMock, ctx *Context, data []byte, etag string) (map[string]any, bool)
}

// PartsMock is what that uses of the mock. A record is a copy: the one with this
// value in a field, or the one of an id, else the first.
type PartsMock interface {
	RecordBy(entity string, field string, value any) map[string]any
	RecordOr(entity string, id any) map[string]any
	Respond(ctx *Context, status int, data any, extra map[string]any) map[string]any
	Linked(ctx *Context, record any) map[string]any
	FileSent(fetchdef map[string]any, field string) (data []byte, etag string, err error)
	Fill(entity string, id any, slot string, data []byte)
}
