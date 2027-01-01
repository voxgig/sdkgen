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
	// Cancels the request in flight: the transport and every wait end with it.
	Signal context.Context
	// One of the point's declared response types, sent as Accept.
	Accept string
	// Headers for this call alone, over the client's headers option.
	Headers map[string]any
	// Takes what the call was answered, where a loop of the SDK makes it.
	Heard *Heard
}
