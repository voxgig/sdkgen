
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'

import { camelify, entityName, names } from '@voxgig/sdkgen'


// A single-quoted perl string, so a `$` or `@` in it is never interpolated.
function literal(s: string): string {
  return "'" + s.replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'"
}


// The project's Name as the Root names its classes and modules.
function projectName(slug: string): string {
  const named: any = {}
  names(named, String(slug))
  return named.Name
}


const varName: LanguageCall['varName'] = (name) => camelify(name).toLowerCase()


const factory: LanguageCall['factory'] = (x) => `$client->${entityName(x.ent)}`


const grammar: Grammar = {
  str: literal, int: '1', float: '1', bool: '1', nul: 'undef', arr: '[]', obj: '{}',
  map: (pairs) => `{ ${pairs.map(([k, v]) => `${literal(k)} => ${v}`).join(', ')} }`,
  none: () => '',
}


const LANG: Language = {
  name: 'perl',

  string: {
    dollar: '\\x{24}',
    literal,
  },

  words: 'snake',

  call: { varName, factory, grammar },

  fence: 'perl',

  package: {
    name: (x) => projectName(x.slug) + 'SDK',
    install: (name) => `cpanm ${name}`,
    registries: { cpan: 'CPAN' },
  },

  sdk: {
    testClient: (Name) => Name + 'SDK->test()',
  },
}


export {
  LANG,
}
