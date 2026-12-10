// Package filecall holds the calls the binary feature's fs plugin writes and
// truncates a partial file through: the platform's own, replaced only by
// this SDK's own tests, which no other module can import.
package filecall

import "os"

var WriteAt = (*os.File).WriteAt

var Truncate = (*os.File).Truncate
