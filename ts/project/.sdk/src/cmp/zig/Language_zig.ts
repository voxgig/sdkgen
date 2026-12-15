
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
}


export {
  LANG,
}
