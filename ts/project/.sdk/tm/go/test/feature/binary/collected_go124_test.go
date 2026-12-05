//go:build go1.24

package binarytest

import (
	"runtime"
	"sync/atomic"

	"GOMODULE/core"
)

// Whether a transfer record has been collected. runtime.AddCleanup, unlike a
// finalizer, runs for a record its own functions refer back to.
func watchCollected(transfer *core.Transfer) func() bool {
	var freed int32
	runtime.AddCleanup(transfer, func(flag *int32) { atomic.StoreInt32(flag, 1) }, &freed)
	return func() bool { return 1 == atomic.LoadInt32(&freed) }
}
