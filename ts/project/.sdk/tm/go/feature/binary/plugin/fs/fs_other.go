//go:build !unix && !windows

package fs

import (
	"errors"
	"os"
)

// No flag refuses a link here: the name is held to the opened file instead.
const noFollow = 0

func identity(_ *os.File, _ os.FileInfo) (uint64, bool, error) {
	return 0, true, errors.ErrUnsupported
}
