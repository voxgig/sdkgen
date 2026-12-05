// VENDORED: @voxgig/sekreto sdk-20261204-2100-0 (cpp/plugins/Gcpsecrets.hpp)
// Source: https://github.com/voxgig/sekreto @ 82e890eeebd9c3f6f8bbe9926cf350d7be310f6f  [tag: sdk-20261204-2100-0]
// License: MIT (c) voxgig - see repository LICENSE. Do not edit: resync from upstream.
// GCP Secret Manager.
//
// A PLUGIN, not a built-in: this kind opens a socket, signs a request or
// spawns a process, so a chain that does not name it links none of that.
// The calling project includes this header and passes what it declares to
// the Sekreto constructor (docs/design/plugin-providers.md).

#ifndef SEKRETO_PLUGINS_GCPSECRETS_HPP
#define SEKRETO_PLUGINS_GCPSECRETS_HPP

#include "../sekreto/Provider.hpp"

namespace sekreto {

/// The `gcpsecrets` provider kind, as a voxgig/plugin definition.
Definition gcpsecrets();

}  // namespace sekreto

#endif
