
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'


function literal(s: string): string {
  let out = ''
  for (const c of s) {
    const code = c.charCodeAt(0)
    if ('\\' === c) out += '\\\\'
    else if ('"' === c) out += '\\"'
    else if ('\n' === c) out += '\\n'
    else if ('\r' === c) out += '\\r'
    else if ('\t' === c) out += '\\t'
    else if (code < 0x20) out += '\\' + String(code).padStart(3, '0')
    else out += c
  }
  return '"' + out + '"'
}


const RESERVED = new Set([
  'and', 'as', 'assert', 'asr', 'begin', 'class', 'constraint', 'do', 'done',
  'downto', 'else', 'end', 'exception', 'external', 'false', 'for', 'fun',
  'function', 'functor', 'if', 'in', 'include', 'inherit', 'initializer',
  'land', 'lazy', 'let', 'lor', 'lsl', 'lsr', 'lxor', 'match', 'method', 'mod',
  'module', 'mutable', 'new', 'nonrec', 'object', 'of', 'open', 'or', 'private',
  'rec', 'sig', 'struct', 'then', 'to', 'true', 'try', 'type', 'val', 'virtual',
  'when', 'while', 'with',
])


function snake(name: string): string {
  return String(name).replace(/[^a-zA-Z0-9_]/g, '_').toLowerCase()
}


function suffixed(name: string, reserved: Set<string>): string {
  return reserved.has(name) ? name + '_' : name
}


function ocamlVarName(name: string): string {
  const s = snake(name)
  return suffixed('' === s || !/^[a-z_]/.test(s) ? '_' + s : s, RESERVED)
}


const varName: LanguageCall['varName'] = ocamlVarName


// The client's own members, which the accessor of an entity must not meet.
const SDK_MEMBERS = new Set<string>([
  'direct', 'entity', 'graphql', 'make', 'make0', 'prepare', 'test',
  'test_with',
])


function ocamlAccessor(name: string): string {
  const accessor = ocamlVarName(name)
  return SDK_MEMBERS.has(accessor) ? accessor + '_' : accessor
}


const factory: LanguageCall['factory'] = (x) => `(Sdk_client.${ocamlAccessor(x.ent.name)} client Noval)`


const jo = (pairs: [string, string][]): string => 0 === pairs.length ? '(empty_map ())' :
  `(jo [${pairs.map(([k, v]) => `(${literal(k)}, ${v})`).join('; ')}])`


const grammar: Grammar = {
  str: (s) => `(Str ${literal(s)})`, int: '(Num 1.)', float: '(Num 1.)', bool: '(Bool true)',
  nul: 'Null', arr: '(empty_list ())', obj: '(empty_map ())',
  map: jo,
  none: (op) => 'list' === op ? '(empty_map ())' : 'Noval',
}


const LANG: Language = {
  name: 'ocaml',

  string: {
    dollar: '\\x24',
    literal,
  },

  value: {
    str: grammar.str,
    num: (n) => `(Num ${n < 0 ? '(' : ''}${n}${Number.isInteger(n) ? '.' : ''}${n < 0 ? ')' : ''})`,
    truth: (b) => `(Bool ${b})`,
    nul: grammar.nul,
    list: (items) => 0 === items.length ? grammar.arr : `(ja [${items.join('; ')}])`,
    map: jo,
  },

  words: 'snake',

  call: { varName, factory, grammar },

  fence: 'ocaml',

  package: {
    name: (x) => `${x.origin.replace(/-sdk$/, '')}-${x.base}`.toLowerCase().replace(/[^a-z0-9-]/g, '-'),
    install: (name) => `opam install ${name}`,
  },

  sdk: {
    testClient: () => 'Sdk_client.test ()',
  },
}


export {
  ocamlAccessor,
  LANG,
}
