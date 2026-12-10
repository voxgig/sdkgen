import { KIT } from '@voxgig/apidef'

import { fact } from './facts'
import { pathKeys } from './option'
import type { OptionRecord } from './option'


type OptionKind = 'string' | 'map' | 'list'

type ClientOption = {
  name: string
  kind: OptionKind
  desc: string
}


// The options a caller sets, in the order a table lists them, by path. Each is
// listed only where an active option record is set at or under it.
const DOCUMENTED: [string, OptionKind, string][] = [
  ['apikey', 'string', 'API key for authentication.'],
  ['secret', 'string', 'API secret for authentication.'],
  ['base', 'string', 'Base URL of the API server.'],
  ['prefix', 'string', 'URL path prefix prepended to all requests.'],
  ['suffix', 'string', 'URL path suffix appended to all requests.'],
  ['headers', 'map', 'Headers sent with every request.'],
  ['params', 'map', 'Defaults for the path and query parameters an operation declares, keyed by the model\'s name or the API\'s: used where the call and the entity give none, and for the placeholders of a direct request\'s path. A parameter no operation declares is never sent.'],
  ['feature', 'map', 'Feature activation flags.'],
  ['extend', 'list', 'Additional feature instances to load.'],
  ['system', 'map', 'System overrides, such as a custom fetch function.'],
  ['tls', 'map', 'Trust for the transport\'s TLS: `fingerprint`, the server certificate\'s SHA-256, bare or colon-paired, or `ca`, a PEM trusted as the authority. Verification stays on.'],
]


// The rows of a client options table: the server variables first where the
// URL is a template, the credential where the auth fact names it, then the rest.
// Kept as 4.66.0 gave them, for components that read `kind`; the bundled
// components read optionDocs, which follows the records.
function clientOptions(model: any): ClientOption[] {
  const kit = model.main[KIT]
  const auth = fact(kit, 'auth')
  const declared = new Set<string>((Object.values(fact(kit, 'option')) as OptionRecord[])
    .filter((rec) => rec.active && null == rec.feature)
    .map((rec) => pathKeys(rec)[0]))
  const svars = fact(kit, 'server')
  const required = svars.filter((v: any) => v.required)

  const rows: ClientOption[] = 0 === svars.length ? [] : [{
    name: 'server', kind: 'map',
    desc: (0 === required.length ? '' : '**Required.** ') +
      'Values for the server-URL variables: ' +
      [...required.map((v: any) => '`' + v.name + '`'),
        ...svars.filter((v: any) => !v.required)
          .map((v: any) => '`' + v.name + '` (default `' + v.dflt + '`)')].join(', ') +
      '. The API base URL is a template over them.',
  }]

  for (const [name, kind, desc] of DOCUMENTED) {
    if (declared.has(name) && ('apikey' !== name || auth.apikey) &&
      ('secret' !== name || auth.secret)) {
      rows.push({ name, kind, desc })
    }
  }

  return rows
}


export type {
  ClientOption,
  OptionKind,
}

export {
  clientOptions,
}
