// VENDORED: @voxgig/sekreto 0.2.1 (javascript/src/provider/env.js)
// Source: https://github.com/voxgig/sekreto @ 82e890eeebd9c3f6f8bbe9926cf350d7be310f6f  [tag: sdk-20261204-2100-0]
// License: MIT (c) voxgig - see repository LICENSE. Do not edit: resync from upstream.
/* Copyright (c) 2025 Voxgig Ltd, MIT License */

const { envkey } = require('./support')

/** Environment variables: `api.token` from `API_TOKEN`. */
function envprovider(prefix, source) {
  const env = source || process.env

  return {
    lookup: (name) => {
      const value = env[envkey(name, prefix)]
      return undefined === value || null === value ? undefined : String(value)
    },
    describe: () => 'env' + (prefix ? ':' + prefix : ''),
  }
}

module.exports = { envprovider }
