// VENDORED: @voxgig/sekreto 0.2.1 (javascript/src/provider/memory.js)
// Source: https://github.com/voxgig/sekreto @ ece11f20498efe001b027ae87a4b02250c66c964  [tag: sdk-20261209-1102-0]
// License: MIT (c) voxgig - see repository LICENSE. Do not edit: resync from upstream.
/* Copyright (c) 2025 Voxgig Ltd, MIT License */

const { envkey } = require('./support')

/** Literal values, keyed like environment variables. The spec uses this
 * to test chain behaviour without touching the outside world, and an app
 * uses it for defaults. */
function memoryprovider(values, prefix) {
  return {
    lookup: (name) => values[envkey(name, prefix)],
    describe: () => 'memory' + (prefix ? ':' + prefix : ''),
  }
}

module.exports = { memoryprovider }
