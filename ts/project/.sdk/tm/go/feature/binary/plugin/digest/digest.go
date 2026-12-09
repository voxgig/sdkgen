// Package digest is the binary feature's digest plugin: the hashers for
// verifying a download and sending Repr-Digest with an upload.
package digest

import (
	"crypto/sha256"
	"crypto/sha512"
	"hash"
)

type plugin struct{}

// Plugin is the definition the generated config lists for the binary feature.
var Plugin = plugin{}

func (plugin) PluginName() string {
	return "digest"
}

// A hash fed chunk by chunk, for a digest field algorithm name; MD5 is not one.
func (plugin) Hasher(algorithm string) hash.Hash {
	switch algorithm {
	case "sha-256":
		return sha256.New()
	case "sha-512":
		return sha512.New()
	}
	return nil
}
