//go:build !unix

package fs

import "os"

// No flag refuses a link here: the name is held to the opened file instead.
const noFollow = 0

func alone(info os.FileInfo) bool {
	return true
}
