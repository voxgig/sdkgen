//go:build !go1.24

package binarytest

import "GOMODULE/core"

// A toolchain before AddCleanup cannot watch a record that refers to itself.
func watchCollected(_ *core.Transfer) func() bool {
	return nil
}
