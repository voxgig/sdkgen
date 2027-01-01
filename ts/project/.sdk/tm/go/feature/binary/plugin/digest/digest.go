// Package digest is the binary feature's digest plugin: the hashers for
// verifying a download and sending Repr-Digest with an upload.
package digest

import (
	"crypto/md5"
	"crypto/sha1"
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

// A hash that an upload in parts states, by its name in the model. SHA-1 and MD5
// are for an API that asks for one, and verify no file.
func (plugin) Checksum(name string) hash.Hash {
	switch name {
	case "md5":
		return md5.New()
	case "sha1":
		return sha1.New()
	case "sha256":
		return sha256.New()
	case "sha512":
		return sha512.New()
	}
	return nil
}
