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
	// Cancels the request in flight: the transport and every wait end with it.
	Signal context.Context
	// One of the point's declared response types, sent as Accept.
	Accept string
}
