// VENDORED: @voxgig/sekreto 0.3.1 (typescript/src/index.ts)
// Source: https://github.com/voxgig/sekreto @ 82e890eeebd9c3f6f8bbe9926cf350d7be310f6f  [tag: sdk-20261130-1801-0]
// License: MIT (c) voxgig - see repository LICENSE. Do not edit: resync from upstream.
// @voxgig/sekreto - one interface for secrets, wherever they live.

export {
  Sekreto,
  SekretoError,
  awsparam,
  envkey,
  flatname,
  parsedotenv,
  redact,
  sekreto,
  validname,
  vaultref,
} from './Sekreto'

export type { Name, SekretoOptions } from './Sekreto'

export { envprovider } from './provider/env'
export { memoryprovider } from './provider/memory'
export { dotenvprovider } from './provider/dotenv'
export { fileprovider } from './provider/file'
export { BUILTINS, KINDS } from './provider/builtin'

// How a provider kind becomes a plugin definition - the one call a
// custom kind needs.
export { providerplugin, PROVIDER_EXPORT, ERROR_CODE } from './provider/support'

// A pure validator, no platform dependency - kept on the core surface
// because callers validate an address before configuring a provider.
export { checkaddr, safeaddr } from './provider/addr'

export type { Provider, ProviderSpec, Refuse } from './provider/support'
export type { Definition } from '../plugin'
