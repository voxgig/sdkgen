
import type { Language } from '@voxgig/sdkgen'


// `self` is not reserved in Lua.
const RESERVED = new Set<string>([
  'and', 'break', 'do', 'else', 'elseif', 'end', 'false', 'for', 'function',
  'goto', 'if', 'in', 'local', 'nil', 'not', 'or', 'repeat', 'return',
  'then', 'true', 'until', 'while',
])


const LUA_IDENT = /^[A-Za-z_][A-Za-z0-9_]*$/


function luaKey(name: string): string {
  return LUA_IDENT.test(name) && !RESERVED.has(name) ? name : `[${luaString(name)}]`
}


function luaString(s: string): string {
  return `"${String(s).replace(/[\\"]/g, '\\$&').replace(/\n/g, '\\n').replace(/\r/g, '\\r')}"`
}


const LANG: Language = {
  name: 'lua',

  type: {
    canon: {
      STRING: 'string',
      INTEGER: 'number',
      NUMBER: 'number',
      BOOLEAN: 'boolean',
      NULL: 'nil',
      ARRAY: 'table',
      OBJECT: 'table',
      ANY: 'any',
      BINARY: 'string|table',
    },
    any: 'any',
    union: '|',
  },

  string: {
    dollar: '\\u{24}',
    literal: luaString,
  },

  value: {
    nul: 'nil',
    // An empty table reads as a map, but for one marked as an array.
    list: (items) => 0 === items.length ? 'setmetatable({}, { __jsontype = "array" })' :
      `{ ${items.join(', ')} }`,
    map: (pairs) => 0 === pairs.length ? '{}' :
      `{ ${pairs.map(([k, v]) => `${luaKey(k)} = ${v}`).join(', ')} }`,
  },

  reserved: RESERVED,
  globals: ['print'],
  words: 'snake',

  example: {
    nul: 'nil',
    array: '{}',
    pair: (name, value) => `${luaKey(name)} = ${value}`,
    factory: (Name) => `client:${Name}()`,
    sep: ':',
    bind: (call) => `local ${call.resultVar}, err = ${call.expr}`,
  },

  fence: 'lua',
  rank: 60,

  package: {
    install: (name) => `luarocks install ${name}`,
    registries: { luarocks: 'LuaRocks' },
  },

  sdk: {
    testClient: () => 'sdk.test()',
  },

  commands: {
    install: 'luarocks make --only-deps',
    viaMake: true,
  },
}


export {
  LANG,
  luaKey,
  luaString,
}
