
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'
import { typeNames } from '@voxgig/sdkgen'


const hex = (c: string, width: number) => c.codePointAt(0)!.toString(16).padStart(width, '0')


function literal(s: string): string {
  return '"' + String(s).replace(/[\\"\x00-\x1f\x7f]/g, (c: string) =>
    '\\' === c || '"' === c ? '\\' + c
      : '\n' === c ? '\\n' : '\r' === c ? '\\r' : '\t' === c ? '\\t'
        : '\\u{' + hex(c, 1) + '}') + '"'
}


const RESERVED = new Set([
  'as', 'async', 'await', 'break', 'const', 'continue', 'crate', 'dyn',
  'else', 'enum', 'extern', 'false', 'fn', 'for', 'if', 'impl', 'in',
  'let', 'loop', 'match', 'mod', 'move', 'mut', 'pub', 'ref', 'return',
  'self', 'Self', 'static', 'struct', 'super', 'trait', 'true', 'type',
  'unsafe', 'use', 'where', 'while',
  'abstract', 'become', 'box', 'do', 'final', 'macro', 'override', 'priv',
  'try', 'typeof', 'unsized', 'virtual', 'yield',
])


// The client's own methods and those every rust value has, which an accessor
// must not meet.
const METHOD_RESERVED = new Set([
  'binary', 'binary_ext', 'direct', 'get_root_ctx', 'get_utility', 'graphql',
  'op_allowed', 'op_denied', 'optable', 'options', 'prepare', 'raw_request',
  'set_binary_ext',
  'clone', 'new', 'default', 'drop', 'from', 'into', 'to_string',
  'as_ref', 'as_mut', 'borrow', 'borrow_mut', 'deref', 'deref_mut',
  'eq', 'ne', 'cmp', 'partial_cmp', 'hash', 'fmt', 'next', 'iter',
])


function snake(name: string): string {
  return String(name).replace(/[^a-zA-Z0-9_]/g, '_').toLowerCase()
}


function suffixed(name: string, reserved: Set<string>): string {
  return reserved.has(name) ? name + '_' : name
}


function rustVarName(name: string): string {
  const s = snake(name)
  return suffixed(/^[0-9]/.test(s) ? '_' + s : s, RESERVED)
}


const jsonString = (s: string) => JSON.stringify(s)


const varName: LanguageCall['varName'] = rustVarName


// The module of an entity, beside entity/types.rs.
function rustModuleName(name: string): string {
  return suffixed(rustVarName(name), new Set(['types']))
}


function rustMethodName(name: string): string {
  return suffixed(rustVarName(name), METHOD_RESERVED)
}


const factory: LanguageCall['factory'] = (x) => `client.${rustMethodName(x.ent.name)}(Value::Noval)`


const jo = (pairs: [string, string][]): string => 0 === pairs.length ? 'Value::empty_map()' :
  `jo(vec![${pairs.map(([k, v]) => `(${jsonString(k)}, ${v})`).join(', ')}])`


const grammar: Grammar = {
  str: (s) => `Value::str(${jsonString(s)})`, int: 'Value::Num(1.0)', float: 'Value::Num(1.0)',
  bool: 'Value::Bool(true)', nul: 'Value::Null', arr: 'Value::empty_list()', obj: 'Value::empty_map()',
  map: jo,
  none: () => 'Value::Noval',
}


// What entity/types.rs imports or writes a member's type with; an entity type
// spelled as one would take its place.
const RUST_SDK_TYPES = new Set<string>(['HashMap', 'Option', 'Self', 'String', 'Value', 'Vec'])
function isRustSdkType(Name: string): boolean { return RUST_SDK_TYPES.has(Name) }
// The data type entity/types.rs declares for an entity.
function rustTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'rust', isRustSdkType)[ent?.Name] ??
    (isRustSdkType(ent?.Name) ? ent.Name + 'Type' : ent?.Name)
}


const LANG: Language = {
  name: 'rust',

  type: {
    canon: {
      STRING: 'String',
      INTEGER: 'i64',
      NUMBER: 'f64',
      BOOLEAN: 'bool',
      NULL: 'Value',
      ARRAY: 'Vec<Value>',
      OBJECT: 'std::collections::HashMap<String, Value>',
      ANY: 'Value',
      BINARY: 'Vec<u8>',
    },
    any: 'Value',
  },

  string: {
    dollar: '\\u{24}',
    literal,
  },

  value: {
    str: (s) => `Value::str(${literal(s)})`,
    num: (n) => `Value::Num(${Number.isInteger(n) ? n + '.0' : n})`,
    truth: (b) => `Value::Bool(${b})`,
    nul: grammar.nul,
    list: (items) => 0 === items.length ? grammar.arr : `Value::list(vec![${items.join(', ')}])`,
    map: jo,
  },

  words: 'snake',

  call: { varName, factory, grammar },

  fence: 'rust',

  package: {
    name: (x) => `${x.origin.replace(/-sdk$/, '')}-${x.base}`.toLowerCase().replace(/[^a-z0-9-]/g, '-'),
    install: (name) => `cargo add ${name}`,
  },

  sdk: {
    testClient: () => 'test_sdk(Value::Noval, Value::Noval)',
  },
}


export {
  rustModuleName,
  rustMethodName,
  LANG, isRustSdkType, rustTypeName,
}
