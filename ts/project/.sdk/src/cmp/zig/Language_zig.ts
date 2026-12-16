
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'


const hex = (c: string, width: number) => c.codePointAt(0)!.toString(16).padStart(width, '0')


function literal(s: string): string {
  return '"' + String(s).replace(/[\\"\x00-\x1f\x7f]/g, (c: string) =>
    '\\' === c || '"' === c ? '\\' + c
      : '\n' === c ? '\\n' : '\r' === c ? '\\r' : '\t' === c ? '\\t'
        : '\\u{' + hex(c, 1) + '}') + '"'
}


const RESERVED = new Set([
  'addrspace', 'align', 'allowzero', 'and', 'anyframe', 'anytype', 'asm',
  'async', 'await', 'break', 'callconv', 'catch', 'comptime', 'const',
  'continue', 'defer', 'else', 'enum', 'errdefer', 'error', 'export',
  'extern', 'fn', 'for', 'if', 'inline', 'noalias', 'nosuspend', 'noinline',
  'opaque', 'or', 'orelse', 'packed', 'pub', 'resume', 'return',
  'linksection', 'struct', 'suspend', 'switch', 'test', 'threadlocal', 'try',
  'union', 'unreachable', 'usingnamespace', 'var', 'volatile', 'while',
])


function snake(name: string): string {
  return String(name).replace(/[^a-zA-Z0-9_]/g, '_').toLowerCase()
}


function suffixed(name: string, reserved: Set<string>): string {
  return reserved.has(name) ? name + '_' : name
}


const jsonString = (s: string) => JSON.stringify(s)


// A zig package name is an identifier zig holds to ZIG_NAME_MAX; a longer one
// keeps its head and gains a hash of the whole.
const ZIG_NAME_MAX = 32


function zigName(raw: string): string {
  const snake = raw.toLowerCase().replace(/[^a-z0-9_]/g, '_')
  const name = /^[0-9]/.test(snake) ? '_' + snake : snake
  return name.length <= ZIG_NAME_MAX ? name :
    name.slice(0, ZIG_NAME_MAX - 9) + '_' + crc32(name).toString(16).padStart(8, '0')
}


// CRC-32 (IEEE 802.3, reflected), the one zig's std.hash.Crc32 computes.
function crc32(text: string): number {
  let crc = 0xffffffff
  for (let i = 0; i < text.length; i++) {
    crc ^= text.charCodeAt(i) & 0xff
    for (let b = 0; b < 8; b++) {
      crc = (crc >>> 1) ^ (0xedb88320 & -(crc & 1))
    }
  }
  return (crc ^ 0xffffffff) >>> 0
}


const varName: LanguageCall['varName'] = (name) => suffixed(snake(name), RESERVED)


const factory: LanguageCall['factory'] = (x) => `client.${varName(x.ent.name)}(h.vnull())`


const grammar: Grammar = {
  str: (s) => `h.vstr(${jsonString(s)})`, int: 'h.vnum(1)', float: 'h.vnum(1)', bool: 'h.vbool(true)',
  nul: 'h.vnull()', arr: 'h.olist()', obj: 'h.omap()',
  map: (pairs) => `h.jo(&.{${pairs.map(([k, v]) => `.{ ${jsonString(k)}, ${v} }`).join(', ')}})`,
  none: () => 'h.vnull()',
}


const LANG: Language = {
  name: 'zig',

  string: {
    dollar: '\\x24',
    literal,
  },

  words: 'snake',

  call: { varName, factory, grammar },

  fence: 'zig',

  package: {
    name: (x) => zigName(`${x.slug}_sdk`),
    install: (_name, x) => `install from the git tag: ${x.tagsUrl}`,
  },

  sdk: {
    testClient: () => 'sdk.test_sdk(h.vnull(), h.vnull())',
  },
}


export {
  LANG,
}
