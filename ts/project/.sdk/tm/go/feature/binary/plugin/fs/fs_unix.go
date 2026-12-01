//go:build unix

package fs

import (
	"os"
	"syscall"
)

const noFollow = syscall.O_NOFOLLOW

// One name, and the process's own user.
func alone(info os.FileInfo) bool {
	stat, ok := info.Sys().(*syscall.Stat_t)
	return !ok || (1 == uint64(stat.Nlink) && uint32(os.Getuid()) == stat.Uid)
}
