
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'


// Octal for a control character, since a hex escape runs on through every
// hex digit after it; `?` so no trigraph forms.
function literal(s: string): string {
  return '"' + String(s).replace(/[\\"?\x00-\x1f\x7f]/g, (c: string) =>
    '\\' === c || '"' === c || '?' === c ? '\\' + c
      : '\\' + c.charCodeAt(0).toString(8).padStart(3, '0')) + '"'
}


const RESERVED = new Set([
  'auto', 'break', 'case', 'char', 'const', 'continue', 'default', 'do',
  'double', 'else', 'enum', 'extern', 'float', 'for', 'goto', 'if', 'inline',
  'int', 'long', 'register', 'restrict', 'return', 'short', 'signed', 'sizeof',
  'static', 'struct', 'switch', 'typedef', 'union', 'unsigned', 'void',
  'volatile', 'while', 'bool', 'true', 'false',
])


function snake(name: string): string {
  return String(name).replace(/[^a-zA-Z0-9_]/g, '_').toLowerCase()
}


function suffixed(name: string, reserved: Set<string>): string {
  return reserved.has(name) ? name + '_' : name
}


function cVarName(name: string): string {
  const s = snake(name)
  return suffixed(/^[0-9]/.test(s) ? '_' + s : s, RESERVED)
}


const varName: LanguageCall['varName'] = cVarName


const factory: LanguageCall['factory'] = (x) => String(x.model.name).toLowerCase().replace(/[^a-z0-9]/g, '') + '_' +
  cVarName(x.ent.name) + '(client, NULL)'


const grammar: Grammar = {
  str: (s) => `v_str(${literal(s)})`, int: 'v_num(1)', float: 'v_num(1)',
  bool: 'v_bool(true)', nul: 'v_null()', arr: 'v_list()', obj: 'v_map()',
  map: (pairs) => `cmap(${pairs.length}, ${pairs.map(([k, v]) => `${literal(k)}, ${v}`).join(', ')})`,
  none: () => 'NULL',
}


const LANG: Language = {
  name: 'c',

  type: {
    canon: {
      STRING: 'char*',
      INTEGER: 'int64_t',
      NUMBER: 'double',
      BOOLEAN: 'bool',
      NULL: 'voxgig_value*',
      ARRAY: 'voxgig_value*',
      OBJECT: 'voxgig_value*',
      ANY: 'voxgig_value*',
    },
    any: 'voxgig_value*',
  },

  string: {
    dollar: '\\044',
    literal,
  },

  words: 'snake',

  call: { varName, factory, grammar },

  fence: 'c',

  package: {
    install: (_name, x) => `install from the git tag: ${x.tagsUrl}`,
  },

  sdk: {
    testClient: () => 'test_sdk(NULL, NULL)',
  },
}


export {
  LANG,
}
