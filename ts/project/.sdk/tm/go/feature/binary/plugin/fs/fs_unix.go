//go:build unix

package fs

import (
	"errors"
	"os"
	"syscall"
)

const noFollow = syscall.O_NOFOLLOW

func identity(_ *os.File, info os.FileInfo) (uint64, bool, error) {
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return 0, true, errors.ErrUnsupported
	}
	return uint64(stat.Nlink), uint32(os.Getuid()) == stat.Uid, nil
}
