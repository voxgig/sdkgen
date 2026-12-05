package feature

import (
	"GOMODULE/feature/binary"
)

// The binary feature lives in its own package, beside its plugins.
func NewBinaryFeature() *binary.BinaryFeature {
	return binary.New()
}
