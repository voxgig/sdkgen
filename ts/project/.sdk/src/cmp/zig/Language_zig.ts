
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


// Zig refuses a declaration spelled as a primitive; an i or u followed by
// digits is an integer type.
const PRIMITIVES = new Set([
  'anyerror', 'anyopaque', 'bool', 'c_char', 'c_int', 'c_long', 'c_longdouble',
  'c_longlong', 'c_short', 'c_uint', 'c_ulong', 'c_ulonglong', 'c_ushort',
  'comptime_float', 'comptime_int', 'f16', 'f32', 'f64', 'f80', 'f128', 'false',
  'isize', 'noreturn', 'null', 'true', 'type', 'undefined', 'usize', 'void',
])


function isZigPrimitive(name: string): boolean {
  return PRIMITIVES.has(name) || /^[iu]\d+$/.test(name)
}


// Every name core/sdk.zig declares at its top level or binds inside its
// client struct (fragment/Main.fragment.zig and the accessors MainEntity_zig
// adds): an accessor spelled as one duplicates or shadows it.
const ZIG_SDK_NAMES = new Set<string>([
  'active', 'allow', 'answer', 'at', 'binary', 'body_err', 'carried', 'cfg',
  'config', 'content_length', 'ctl', 'ctrl', 'ctx', 'ctxmod', 'direct', 'e',
  'entopts', 'errmod', 'errors', 'extend', 'extended', 'f', 'failed',
  'feature_order', 'features', 'fetchargs', 'fetchargs_in', 'fetchdef',
  'fetched', 'first', 'fname', 'fname_v', 'gen', 'get_root_ctx', 'get_utility',
  'given', 'graphql', 'h', 'has_accept', 'have', 'headers', 'hit', 'it', 'jf',
  'json_data', 'kv', 'm', 'method', 'mm', 'mode', 'msg', 'n', 'name', 'new',
  'new_with', 'no_body', 'op', 'op_allowed', 'op_denied', 'option', 'options',
  'options_in', 'options_map', 'opts', 'origin_mod', 'params', 'path', 'placed',
  'prepare', 'present', 'query', 'raw_request', 'rawbody', 'rawtext', 'res',
  'ring_mod', 'role', 'rootctx', 's', 'sdk', 'self', 'shown', 'signers', 'snap',
  'spec', 'spec_mod', 'specmap', 'status', 'std', 't', 'test_sdk', 'text',
  'transfer_mod', 'types', 'uh', 'unread', 'url', 'utility_mod', 'variables',
  'vars', 'vs', 'x',
])


function isZigSdkName(name: string): boolean {
  return ZIG_SDK_NAMES.has(name)
}


function snake(name: string): string {
  return String(name).replace(/[^a-zA-Z0-9_]/g, '_').toLowerCase()
}


function zigVarName(name: string): string {
  const s = snake(name)
  return RESERVED.has(s) || isZigPrimitive(s) ? s + '_' : s
}


// A name zig or the client already holds takes a trailing underscore. The
// model's name guard gives that spelling to no other entity, since it folds
// with the name it extends.
function zigAccessor(name: string): string {
  const s = snake(name)
  return RESERVED.has(s) || isZigPrimitive(s) || isZigSdkName(s) ? s + '_' : s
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


const varName: LanguageCall['varName'] = zigVarName


const factory: LanguageCall['factory'] = (x) => `client.${zigAccessor(x.ent.name)}(h.vnull())`


const jo = (pairs: [string, string][]): string => 0 === pairs.length ? 'h.omap()' :
  `h.jo(&.{${pairs.map(([k, v]) => `.{ ${jsonString(k)}, ${v} }`).join(', ')}})`


const grammar: Grammar = {
  str: (s) => `h.vstr(${jsonString(s)})`, int: 'h.vnum(1)', float: 'h.vnum(1)', bool: 'h.vbool(true)',
  nul: 'h.vnull()', arr: 'h.olist()', obj: 'h.omap()',
  map: jo,
  none: () => 'h.vnull()',
}


const LANG: Language = {
  name: 'zig',

  string: {
    dollar: '\\x24',
    literal,
  },

  value: {
    str: (s) => `h.vstr(${literal(s)})`,
    num: (n) => `h.${Number.isInteger(n) ? 'vnum' : 'vfloat'}(${n})`,
    truth: (b) => `h.vbool(${b})`,
    nul: grammar.nul,
    list: (items) => 0 === items.length ? grammar.arr :
      `h.ja(&.{${1 === items.length ? items[0] : ' ' + items.join(', ') + ' '}})`,
    map: jo,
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
  isZigPrimitive,
  isZigSdkName,
  zigAccessor,
  zigVarName,
}
