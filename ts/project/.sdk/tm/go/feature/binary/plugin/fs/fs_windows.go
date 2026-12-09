//go:build windows

package fs

import (
	"os"
	"syscall"
)

// No flag refuses a link here: the name is held to the opened file instead.
const noFollow = 0

// A file here has no owner uid, and its FileInfo no link count: the count is
// read from the open handle.
func identity(handle *os.File, _ os.FileInfo) (uint64, bool, error) {
	var info syscall.ByHandleFileInformation
	if err := syscall.GetFileInformationByHandle(syscall.Handle(handle.Fd()), &info); nil != err {
		return 0, false, err
	}
	return uint64(info.NumberOfLinks), true, nil
}
