package core

import "context"

type Control struct {
	Throw   *bool
	Err     error
	Explain map[string]any
	Actor   string
	Paging  map[string]any
	// Set by an entity's binary handle: the slot and the direction its bytes move.
	Transfer *Transfer
	// Called as a binary transfer moves, at most every 100 ms and once at the end.
	Progress func(map[string]any)
	// The call's cancellation, which the transport and a transfer honour.
	Context context.Context
}
