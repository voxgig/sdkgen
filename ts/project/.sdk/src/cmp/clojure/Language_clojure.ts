
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'


function literal(s: string): string {
  return '"' + s.replace(/\\/g, '\\\\').replace(/"/g, '\\"')
    .replace(/\n/g, '\\n').replace(/\t/g, '\\t').replace(/\r/g, '\\r') + '"'
}


const varName: LanguageCall['varName'] = (name) => name


const factory: LanguageCall['factory'] = (x) => `(api/${x.ent.name} client nil)`


const grammar: Grammar = {
  str: literal, int: '1', float: '1', bool: 'true', nul: 'nil', arr: '(vs/jt)', obj: '(vs/jm)',
  map: (pairs) => `(vs/jm ${pairs.map(([k, v]) => `${literal(k)} ${v}`).join(' ')})`,
  none: () => 'nil',
}


const LANG: Language = {
  name: 'clojure',

  string: {
    dollar: '\\u0024',
    literal,
  },

  words: 'kebab',

  call: { varName, factory, grammar },

  fence: 'clojure',

  package: {
    name: (x) => `org.clojars.${x.origin}/${x.base}`,
    registries: { clojars: 'Clojars' },
  },

  sdk: {
    testClient: () => '(api/test-sdk nil nil)',
  },
}


export {
  LANG,
}
