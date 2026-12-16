// VENDORED: @voxgig/sekreto 0.4.0 (typescript/src/provider/memory.ts)
// Source: https://github.com/voxgig/sekreto @ 42ade41e66683dafdc0527339b9e89ae98f60c16  [tag: sdk-20261216-1154-0]
// License: MIT (c) voxgig - see repository LICENSE. Do not edit: resync from upstream.
/* Copyright (c) 2025 Voxgig Ltd, MIT License */

import { Provider, envkey } from './support'

/** Literal values, keyed like environment variables. The spec uses this
 * to test chain behaviour without touching the outside world, and an app
 * uses it for defaults. */
export function memoryprovider(values: Record<string, string>, prefix?: string): Provider {
  return {
    lookup: (name: string) => values[envkey(name, prefix)],
    describe: () => 'memory' + (prefix ? ':' + prefix : ''),
  }
}
