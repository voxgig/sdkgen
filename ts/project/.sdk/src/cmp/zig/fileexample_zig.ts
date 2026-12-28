import {
  entityIdField, entitySlots, slotMedia, matchExampleItems, requestExampleItems, canonScalarKey,
  entityClassName, entityCollection, fileMethods, entitySession, fileExampleVarName,
  fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { quickOptions, zigOptions } from './utility_zig'

import { LANG, zigAccessor } from './Language_zig'


// The names the file examples declare beside the entity's own variable, with
// the imports and captures zig forbids a local to shadow.
const LOCALS = [
  'again', 'b', 'c', 'client', 'content', 'created', 'e', 'failed', 'h', 'handle', 'head', 'i',
  'info', 'init', 'resumed', 'sdk', 'source', 'std', 't', 'token',
]


type Item = { name: string, code: string }


// A value as the zig examples write it, a voxgig struct Value.
function zigLit(type: any, placeholder: string): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'h.vnull()'
  if ('INTEGER' === k || 'NUMBER' === k) return 'h.vnum(1)'
  if ('BOOLEAN' === k) return 'h.vbool(true)'
  if ('ARRAY' === k) return 'h.olist()'
  if ('OBJECT' === k) return 'h.omap()'
  return 'h.vstr(' + JSON.stringify(placeholder) + ')'
}


// The record a file example addresses: what a slot's read is matched by, its
// write is sent with, or a call takes. A handle sends no header and no cookie
// from it.
function fileIdentity(ent: any, op: string, way: 'read' | 'write' | 'call'): Item[] {
  const idF = entityIdField(ent)
  const items = ('read' === way ? matchExampleItems(ent, op, idF) :
    requestExampleItems(ent, op).filter((it: any) => !it.optional || it.name === idF))
    .filter((it: any) => 'call' === way || null == it.wire)
  return items
    .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    .map((it: any) => ({
      name: it.name,
      code: zigLit(it.type, it.name === idF ? ent.name + '_id' : it.name),
    }))
}


function mapLiteral(items: Item[]): string {
  return 'h.jo(&.{' + items.map((it) => '.{ ' + JSON.stringify(it.name) + ', ' + it.code + ' }')
    .join(', ') + '})'
}


const PANIC = '.err => |e| std.debug.panic("{s}", .{e.msg}),\n'

const NOTHING = 'h.vnull()'


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const Name = model.const.Name
  const slots = entitySlots(ent)
  const acc = zigAccessor(ent.name)
  const eVar = fileExampleVarName(ent.name, LANG, LOCALS)
  const cls = entityClassName(ent, entityCollection(model))
  const err = '*' + Name + 'Error'
  const handle = (slot: string) => eVar + '.binary(' + JSON.stringify(slot) + ')'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'h.vbool(true)']]
  const options = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = feature ?
    (showKey ? '// init is the std.process.Init that main receives.\n' : '') +
    'const client = switch (sdk.' + Name + 'SDK.new(' + zigOptions(options, '', true) + ')) {\n' +
    '    .ok => |c| c,\n' +
    '    ' + PANIC +
    '};\n' : ''
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const instance = 'const ' + eVar + ' = client.' + acc + '(h.vnull());\n'
  const digest = plugins.includes('digest')

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const matched = null == reader ? '' : opened + instance +
    '_ = ' + eVar + '.asEntity().matchv(' + mapLiteral(fileIdentity(ent, String(reader.read), 'read')) + ');\n\n'

  const read = null == reader ? undefined : matched +
    (feature ?
      'const handle = ' + handle(reader.name) + ';\n' +
      'const head = switch (handle.bytes(h.jo(&.{\n' +
      '    .{ "range", h.jo(&.{ .{ "start", h.vnum(0) }, .{ "length", h.vnum(4) } }) },\n' +
      '}), .{})) {\n' +
      '    .ok => |b| b,\n' +
      '    ' + PANIC +
      '};\n' +
      'const info = switch (handle.info()) {\n' +
      '    .ok => |i| i,\n' +
      '    ' + PANIC +
      '};\n' +
      'std.debug.print("{d} bytes, status {d}\\n", .{ head.len, if (info) |i| i.status else 0 });' :
      'const content = switch (' + handle(reader.name) + '.bytes(' + NOTHING + ', .{})) {\n' +
      '    .ok => |b| b,\n' +
      '    ' + PANIC +
      '};\n' +
      'std.debug.print("{d} bytes\\n", .{content.len});')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : opened + instance +
    '_ = ' + eVar + '.asEntity().data(' + mapLiteral(fileIdentity(ent, String(writer.write), 'write')) + ');\n\n' +
    'const source = sdk.BinarySource.bytes(&.{ 1, 2, 3, 4 }, null, ' +
    (null == writeType ? 'null' : JSON.stringify(writeType)) + ');\n' +
    'switch (' + handle(writer.name) + '.put(source, ' +
    (feature && digest ? 'h.jo(&.{.{ "digest", h.vstr("sha-256") }})' : NOTHING) + ', .{})) {\n' +
    '    .ok => {},\n' +
    '    ' + PANIC +
    '}'

  const file = JSON.stringify(ent.name + '.bin')
  const resume = null == reader ? undefined : matched +
    'const handle = ' + handle(reader.name) + ';\n' +
    'switch (handle.save(' + file + ', h.jo(&.{.{ "keepPartial", h.vbool(true) }}), .{})) {\n' +
    '    .ok => {},\n' +
    '    .err => |failed| {\n' +
    '        const token = failed.@"resume" orelse std.debug.panic("{s}", .{failed.msg});\n' +
    '        switch (handle.save_resume(' + file + ', &token, ' + NOTHING + ', .{})) {\n' +
    '            .ok => {},\n' +
    '            ' + PANIC +
    '        }\n' +
    '    },\n' +
    '}'

  const entResult = 'EntResult'
  const opts = 'opts: Value, ctrl: control.BinaryCtrl'

  return {
    fence: 'zig',
    data: '`asEntity().data(null)`',
    handle,
    control: 'The control, `ctrl`, is a `control.BinaryCtrl` (`.{}` for none): `.ctrl` is the ' +
      'operation\'s control map, whose `"signal"` is the call\'s cancellation' + (feature ?
        '; `.progress`, a `control.ProgressFn`, is called with a `control.Progress` (`slot`, ' +
        '`direction`, `count`, `total`, `attempt`, `restarted`) at most every 100 ms and once at ' +
        'the end; and `.cancel`, a `*std.atomic.Value(bool)`, cancels the transfer once set.' : '.'),
    read,
    write,
    resumeOption: {
      keep: '`.{ "keepPartial", h.vbool(true) }` in its options',
      call: '`save_resume(path, &token, opts, ctrl)`',
      error: 'the `@"resume"` field of the `' + err + '`',
    },
    resume,
    session: sessionMethods(cls, err),
    sessionExample: sessionExample(ent, eVar, acc, opened),
    methods: {
      bytes: {
        name: '`bytes()`',
        sig: 'bytes(' + opts + ')',
        returns: 'union { ok: []const u8, err: ' + err + ' }',
        desc: feature ?
          'The content, whole or one `"range"` (`{ "start", "length" }` or `{ "last" }`)' + within +
          '. Options: `"range"`, `"acceptWhole"`, `"ifMatch"`.' :
          'The whole content' + within + '.',
      },
      put: {
        name: '`put()`',
        sig: 'put(source: BinarySource, ' + opts + ')',
        returns: entResult,
        desc: 'Sends a source as the content, and resolves to the entity.' + (feature ?
          ' Options: `"ifMatch"`, `"ifNoneMatch"`' + (digest ?
            ', and `"digest"` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`info()`',
        sig: 'info()',
        returns: 'union { ok: ?control.TransferInfo, err: ' + err + ' }',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, `name`, ' +
          '`size`, `ty`, `etag`, `digest` and `range`, each where it said it.',
      },
      stream: {
        name: '`stream()`',
        sig: 'stream(' + opts + ')',
        returns: 'union { ok: *binary.BinaryReadStream, err: ' + err + ' }',
        desc: 'The content as it arrives, one chunk in memory: a reader with `read(buf)`, ' +
          '`info()` and `cancel()`. The operation completes at the headers; the last read ' +
          'verifies the length and the digest. Options as `bytes()`.',
      },
      open: {
        name: '`open()`',
        sig: 'open(' + opts + ')',
        returns: 'union { ok: *binary.BinaryReadStream, err: ' + err + ' }',
        desc: 'The same reader as `stream()`.',
      },
      pipe: {
        name: '`pipe()`',
        sig: 'pipe(sink: binary.Sink, ' + opts + ')',
        returns: entResult,
        desc: 'Hands each chunk to the sink\'s `write`, whose error fails the download, and ' +
          'resolves to the entity.',
      },
      save: {
        name: '`save()`',
        sig: 'save(path: []const u8, ' + opts + ')',
        returns: entResult,
        desc: 'Writes the content to a temporary file beside `path`, moved into place when ' +
          'whole. An existing file is kept unless `"overwrite"` is true.',
      },
      saveInto: {
        name: '`save_into()`',
        sig: 'save_into(dir: []const u8, ' + opts + ')',
        returns: entResult,
        desc: 'As `save()`, into `dir` under the server\'s file name made safe, else the ' +
          '`"name"` option.',
      },
      token: {
        name: '`token()`',
        sig: 'token(a: std.mem.Allocator)',
        returns: 'union { ok: ?control.ResumeToken, err: ' + err + ' }',
        desc: 'The resume token of this slot\'s last download kept partial, as plain data, ' +
          'if any: a copy owned by `a`, freed with `deinit`.',
      },
    },
  }
}


function sessionMethods(cls: string, err: string): FileLang['session'] {
  return {
    send: {
      name: '`send()`',
      sig: 'send(source: BinarySource, opts: Value, ctrl: control.BinaryCtrl)',
      returns: 'EntResult',
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and resolves to the entity. The control is the ' +
        'handle\'s: the operation\'s control map, `.progress` and `.cancel`.',
    },
    token: {
      name: '`token()`',
      sig: 'token(a: std.mem.Allocator)',
      returns: 'union { ok: control.SessionToken, err: ' + err + ' }',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one, as a ' +
        'copy owned by `a`, freed with `deinit`. It is a capability, registered as a secret.',
    },
    resume: {
      name: '`resume()`',
      sig: '@"resume"(from: *const control.SessionToken)',
      returns: 'EntResult',
      desc: 'A new `' + cls + '`, ready to `send()` from the token\'s offset. A token for ' +
        'another entity or dialect, or a malformed one, fails with `binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(ent: any, eVar: string, acc: string,
  opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const items = fileIdentity(ent, 'create', 'call')
    .map((it) => 'size' === it.name ? { ...it, code: 'h.vnum(4)' } : it)
  return opened +
    'const content = sdk.BinarySource.bytes(&.{ 1, 2, 3, 4 }, null, null);\n' +
    'const ' + eVar + ' = switch (client.' + acc + '(h.vnull()).create(' + mapLiteral(items) +
    ', h.vnull())) {\n' +
    '    .ok => |created| created,\n' +
    '    ' + PANIC +
    '};\n\n' +
    'switch (' + eVar + '.send(content, ' + NOTHING + ', .{})) {\n' +
    '    .ok => {},\n' +
    '    .err => {\n' +
    '        var token = switch (' + eVar + '.token(std.heap.page_allocator)) {\n' +
    '            .ok => |t| t,\n' +
    '            ' + PANIC +
    '        };\n' +
    '        defer token.deinit(std.heap.page_allocator);\n' +
    '        const resumed = switch (client.' + acc + '(h.vnull()).@"resume"(&token)) {\n' +
    '            .ok => |again| again,\n' +
    '            ' + PANIC +
    '        };\n' +
    '        switch (resumed.send(content, ' + NOTHING + ', .{})) {\n' +
    '            .ok => {},\n' +
    '            ' + PANIC +
    '        }\n' +
    '    },\n' +
    '}'
}


export {
  fileLang,
}
