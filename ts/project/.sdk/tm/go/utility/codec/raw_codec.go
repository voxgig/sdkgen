package codec

import (
	"bytes"
	"fmt"
	"io"
	"strconv"
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

const defaultMaxBuffer = 16777216

func maxBuffer(ctx *core.Context) int64 {
	return core.NumericOption(core.Option(ctx, core.OPTION["limit.buffer"]),
		core.NumericOption(core.OptionWalk(core.OPTSPEC, core.OptionPath("limit.buffer")),
			defaultMaxBuffer, 0), 0)
}

func cancel(body any) {
	if closer, ok := body.(io.Closer); ok {
		closer.Close()
	}
}

func tooLarge(ctx *core.Context, code string, max int64, declared int64) error {
	what := "is longer than"
	if 0 <= declared {
		what = "of " + strconv.FormatInt(declared, 10) + " bytes exceeds"
	}
	return ctx.MakeError(code, fmt.Sprintf("response: body %s %s (%d bytes)", what,
		core.OptionPath("limit.buffer"), max))
}

// The whole body, refused past the bound: by its declared length before a
// byte is read, else by the count as it arrives. A file is held to its
// declared length as well, and a failed read of it is the SDK's.
func readBounded(ctx *core.Context, response *core.Response, max int64, code string,
	file bool) ([]byte, error) {
	var body any = response.Body
	if nil != response.Stream {
		body = response.Stream
	}
	length, declared, fits := core.HeaderInteger(response.Headers, "content-length")
	if !fits || (declared && max < length) {
		cancel(body)
		if !fits {
			length = -1
		}
		return nil, tooLarge(ctx, code, max, length)
	}

	var data []byte
	switch b := body.(type) {
	case nil:
		data = []byte{}
	case []byte:
		data = b
	case string:
		data = []byte(b)
	case io.Reader:
		defer cancel(b)
		var out bytes.Buffer
		buf := make([]byte, 65536)
		for {
			n, err := b.Read(buf)
			out.Write(buf[:n])
			if max < int64(out.Len()) {
				return nil, tooLarge(ctx, code, max, -1)
			}
			if file {
				if over := core.LengthFailure(ctx, int64(out.Len()), length, declared, false); nil != over {
					return nil, over
				}
			}
			if io.EOF == err {
				break
			}
			if nil != err {
				if file {
					return nil, core.BodyFailure(ctx, err, int64(out.Len()), length, declared)
				}
				return nil, err
			}
		}
		data = out.Bytes()
	default:
		data = core.ToBytes(b)
	}

	if max < int64(len(data)) {
		return nil, tooLarge(ctx, code, max, -1)
	}
	if file {
		if over := core.LengthFailure(ctx, int64(len(data)), length, declared, true); nil != over {
			return nil, over
		}
	}
	return data, nil
}

// A raw success body: text into the record under `$body`, and as the result's
// text; bytes only into a binary handle's read, never into the record.
func ReadRaw(ctx *core.Context) error {
	response := ctx.Response
	result := ctx.Result
	max := maxBuffer(ctx)

	var transfer *core.Transfer
	if nil != ctx.Ctrl {
		transfer = ctx.Ctrl.Transfer
	}

	if true == vs.GetPath(ctx.Point, []any{"response", "binary"}) {
		result.Body = nil
		if nil != transfer && nil != transfer.Receive {
			return transfer.Receive(ctx, response)
		}
		if nil != transfer && "read" == transfer.Direction {
			// A file is a 200's body; any other answer is its status's error.
			if 200 != response.Status {
				cancel(response.Body)
				cancel(response.Stream)
				failed := ctx.MakeError("request_status", "request: "+strconv.Itoa(response.Status)+
					": "+response.StatusText)
				failed.Status = response.Status
				return failed
			}
			if _, err := core.AnsweredFile(ctx, response.Headers, true); nil != err {
				cancel(response.Body)
				cancel(response.Stream)
				return err
			}
			data, err := readBounded(ctx, response, max, "binary_too_large", true)
			if err != nil {
				return err
			}
			transfer.Bytes = data
		} else {
			cancel(response.Body)
		}
		return nil
	}

	data, err := readBounded(ctx, response, max, "response_too_large", false)
	if err != nil {
		return err
	}
	text := strings.ToValidUTF8(string(data), "�")
	result.Body = map[string]any{"$body": text}
	result.Text = text
	return nil
}
