
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'


function literal(s: string): string {
  return '"' + s.replace(/\\/g, '\\\\').replace(/"/g, '\\"')
    .replace(/\n/g, '\\n').replace(/\t/g, '\\t').replace(/\r/g, '\\r') + '"'
}


const varName: LanguageCall['varName'] = (name) => name


// The namespace's own functions, and the words the reader takes for a value, which the accessor of an entity must not meet.
const API_NAMES = new Set<string>([
  'binary-bytes', 'binary-path', 'binary-stream', 'direct', 'false', 'graphql',
  'make-sdk', 'nil', 'options', 'prepare', 'test-sdk', 'true',
])


function clojureAccessor(name: string): string {
  return API_NAMES.has(name) ? name + '_' : name
}


const factory: LanguageCall['factory'] = (x) => `(api/${clojureAccessor(x.ent.name)} client nil)`


const jm = (pairs: [string, string][]): string =>
  `(${['vs/jm', ...pairs.map(([k, v]) => `${literal(k)} ${v}`)].join(' ')})`


const grammar: Grammar = {
  str: literal, int: '1', float: '1', bool: 'true', nul: 'nil', arr: '(vs/jt)', obj: '(vs/jm)',
  map: jm,
  none: () => 'nil',
}


const LANG: Language = {
  name: 'clojure',

  string: {
    dollar: '\\u0024',
    literal,
  },

  value: {
    nul: grammar.nul,
    list: (items) => `(${['vs/jt', ...items].join(' ')})`,
    map: jm,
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


// A class-file string constant holds under 64 KB of modified UTF-8. Pieces
// this size keep a method of one append per piece small at any model size.
const JVM_CHUNK_BYTES = 20000

// Counted as modified UTF-8, which writes NUL in a two-byte form and each half
// of a surrogate pair in three; a pair is never cut.
function jvmStringChunks(text: string, maxBytes: number = JVM_CHUNK_BYTES): string[] {
  const chunks: string[] = []
  let start = 0
  let bytes = 0
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i)
    bytes += 0 < code && code < 0x80 ? 1 : code < 0x800 ? 2 : 3
    if (maxBytes <= bytes && !(0xd800 <= code && code <= 0xdbff)) {
      chunks.push(text.slice(start, i + 1))
      start = i + 1
      bytes = 0
    }
  }
  if (start < text.length) {
    chunks.push(text.slice(start))
  }
  return 0 === chunks.length ? [''] : chunks
}


export {
  clojureAccessor,
  JVM_CHUNK_BYTES,
  LANG,
  jvmStringChunks,
}
