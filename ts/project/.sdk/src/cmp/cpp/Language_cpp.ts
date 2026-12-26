
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'


// Octal for a control character, since a hex escape runs on through every
// hex digit after it; `?` so no trigraph forms.
function literal(s: string): string {
  return '"' + String(s).replace(/[\\"?\x00-\x1f\x7f]/g, (c: string) =>
    '\\' === c || '"' === c || '?' === c ? '\\' + c
      : '\\' + c.charCodeAt(0).toString(8).padStart(3, '0')) + '"'
}


const RESERVED = new Set([
  'alignas', 'alignof', 'and', 'and_eq', 'asm', 'auto', 'bitand', 'bitor',
  'bool', 'break', 'case', 'catch', 'char', 'char16_t', 'char32_t', 'class',
  'compl', 'const', 'constexpr', 'const_cast', 'continue', 'decltype',
  'default', 'delete', 'do', 'double', 'dynamic_cast', 'else', 'enum',
  'explicit', 'export', 'extern', 'false', 'float', 'for', 'friend', 'goto',
  'if', 'inline', 'int', 'long', 'mutable', 'namespace', 'new', 'noexcept',
  'not', 'not_eq', 'nullptr', 'operator', 'or', 'or_eq', 'private',
  'protected', 'public', 'register', 'reinterpret_cast', 'return', 'short',
  'signed', 'sizeof', 'static', 'static_assert', 'static_cast', 'struct',
  'switch', 'template', 'this', 'thread_local', 'throw', 'true', 'try',
  'typedef', 'typeid', 'typename', 'union', 'unsigned', 'using', 'virtual',
  'void', 'volatile', 'wchar_t', 'while', 'xor', 'xor_eq',
])


function snake(name: string): string {
  return String(name).replace(/[^a-zA-Z0-9_]/g, '_').toLowerCase()
}


function suffixed(name: string, reserved: Set<string>): string {
  return reserved.has(name) ? name + '_' : name
}


const varName: LanguageCall['varName'] = (name) => suffixed(snake(name), RESERVED)


const factory: LanguageCall['factory'] = (x) => `client->${varName(x.ent.name)}()`


const vmap = (pairs: [string, string][]): string => 0 === pairs.length ? 'vmap()' :
  `vmap({${pairs.map(([k, v]) => `{${literal(k)}, ${v}}`).join(', ')}})`


const grammar: Grammar = {
  str: (s) => `Value(${literal(s)})`, int: 'Value(1)', float: 'Value(1)',
  bool: 'Value(true)', nul: 'Value(nullptr)', arr: 'vlist()', obj: 'vmap()',
  map: vmap,
  none: () => 'Value::undef()',
}


const LANG: Language = {
  name: 'cpp',

  type: {
    canon: {
      STRING: 'std::string',
      INTEGER: 'int64_t',
      NUMBER: 'double',
      BOOLEAN: 'bool',
      NULL: 'Value',
      ARRAY: 'std::vector<Value>',
      OBJECT: 'std::map<std::string, Value>',
      ANY: 'Value',
    },
    any: 'Value',
  },

  string: {
    dollar: '\\044',
    literal,
  },

  value: {
    str: grammar.str,
    num: (n) => `Value(${n})`,
    truth: (b) => `Value(${b})`,
    nul: grammar.nul,
    list: (items) => 0 === items.length ? grammar.arr : `vlist({${items.join(', ')}})`,
    map: vmap,
  },

  words: 'snake',

  call: { varName, factory, grammar },

  fence: 'cpp',

  sdk: {
    testClient: (Name) => Name + 'SDK::testSDK()',
  },
}


export {
  LANG,
}
