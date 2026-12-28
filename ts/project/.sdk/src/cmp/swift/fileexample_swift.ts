import {
  canonScalarKey, entityIdField, entitySlots, slotMedia, fileCallItems, slotMatchItems, sessionMatchItems,
  entityClassName, entityCollection, fileMethods, entitySession, fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { quickClient, quickOptions, swiftClient, swiftString, swiftVarName } from './utility_swift'

import { LANG, swiftAccessor } from './Language_swift'


type Item = { name: string, code: string }


function swiftLit(type: any, placeholder: string): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return '.null'
  if ('INTEGER' === k) return '.int(1)'
  if ('NUMBER' === k) return '.double(1.0)'
  if ('BOOLEAN' === k) return '.bool(true)'
  if ('ARRAY' === k) return '.list([])'
  if ('OBJECT' === k) return '.map(VMap())'
  return '.string(' + swiftString(placeholder) + ')'
}


// What a file example passes, each with the literal the example writes for it.
function exampleItems(ent: any, items: any[]): Item[] {
  const idF = entityIdField(ent)
  return items.map((it: any) => ({
    name: it.name,
    code: swiftLit(it.type, it.name === idF ? ent.name + '_id' : it.name),
  }))
}


function mapLiteral(items: Item[]): string {
  return 'VMap([' + items.map((it) => '(' + swiftString(it.name) + ', ' + it.code + ')').join(', ') + '])'
}


// The entity's files as this target's reference and README show them. The
// accessor answers the entity base class, so a block casts to reach binary().
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const slots = entitySlots(ent)
  const eVar = swiftVarName(ent.name)
  const cls = entityClassName(ent, entityCollection(model))
  const Name = model.const.Name
  const handle = (slot: string) => eVar + '.binary(' + ('' === slot ? '' : swiftString(slot)) + ')'
  const digest = plugins.includes('digest')
  const file = swiftString(ent.name + '.bin')

  const imports = 'import Foundation\nimport ' + Name + 'Sdk\n\n'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = feature ? [['feature.binary.active', '.bool(true)']] : []
  const options = quickOptions(model, target, showKey, showSecret, own, feature ? ['binary'] : [])
  const taken = ['client', eVar, 'handle', 'range', 'head', 'info', 'content', 'token']
  const opened = own.length < options.length ? quickClient(model, options, taken) + '\n' :
    swiftClient(Name, options, taken)
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const matched = (slot: any, way: 'read' | 'write') =>
    'let ' + eVar + ' = client.' + swiftAccessor(ent.Name) + '() as! ' + cls + '\n' +
    eVar + '.matchv(.map(' + mapLiteral(exampleItems(ent, slotMatchItems(ent, slot, way))) + '))\n\n'

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const read = null == reader ? undefined : imports + opened + matched(reader, 'read') +
    (feature ?
      'let handle = ' + handle(reader.name) + '\n' +
      'let range = VMap([("start", .int(0)), ("length", .int(4))])\n' +
      'let head: Data = try handle.bytes(VMap([("range", .map(range))]))\n' +
      'let info: VMap? = try handle.info()' :
      'let content: Data = try ' + handle(reader.name) + '.bytes()')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : imports + opened + matched(writer, 'write') +
    'try ' + handle(writer.name) + '.put(BinarySource.bytes(Data([1, 2, 3, 4])' +
    (null == writeType ? '' : ', type: ' + swiftString(writeType)) + ')' +
    (feature && digest ? ', VMap([("digest", .string("sha-256"))])' : '') + ')'

  const resume = null == reader ? undefined : imports + opened + matched(reader, 'read') +
    'let handle = ' + handle(reader.name) + '\n' +
    'do {\n' +
    '    try handle.save(' + file + ', VMap([("keepPartial", .bool(true))]))\n' +
    '} catch let err as ' + Name + 'Error {\n' +
    '    guard let token = err.resume else { throw err }\n' +
    '    try handle.save(' + file + ', VMap([("resume", .map(token))]))\n' +
    '}'

  return {
    fence: 'swift',
    data: '`data()`',
    handle,
    control: 'The options, `opts`, and the control, `ctrl`, are each a `VMap` or `nil`, and ' +
      'both default to `nil`. The control takes the caller\'s `"signal"`, a `() -> Bool` as a ' +
      '`.nat` value that answers `true` once the call is to stop' + (feature ?
        '; and a `"progress"` `(VMap) -> Void` as a `.nat` value, called with `slot`, ' +
        '`direction`, `count`, `total`, `attempt` and `restarted` at most every 100 ms and ' +
        'once at the end.' : '.'),
    read,
    write,
    resumeOption: {
      keep: '`"keepPartial"` set to `.bool(true)`',
      resume: '`"resume"`',
      error: 'the `' + Name + 'Error`\'s `resume` property',
    },
    resume,
    session: sessionMethods(cls),
    sessionExample: sessionExample(ent, eVar, cls, imports, opened),
    methods: {
      bytes: {
        name: '`bytes()`',
        sig: 'bytes(opts, ctrl) throws',
        returns: 'Data',
        desc: feature ?
          'The content, whole or one `"range"` (`{ "start", "length" }` or `{ "last" }`)' +
          within + '. Options: `"range"`, `"acceptWhole"`, `"ifMatch"`.' :
          'The whole content' + within + '.',
      },
      put: {
        name: '`put()`',
        sig: 'put(source, opts, ctrl) throws',
        returns: cls,
        desc: 'Sends a source as the content, and returns the entity.' + (feature ?
          ' Options: `"ifMatch"`, `"ifNoneMatch"`' + (digest ?
            ', and `"digest"` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`info()`',
        sig: 'info() throws',
        returns: 'VMap?',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, ' +
          '`name`, `size`, `type`, `etag`, `digest` and `range`, each where it said it; ' +
          '`nil` before one.',
      },
      stream: {
        name: '`stream()`',
        sig: 'stream(opts, ctrl) throws',
        returns: 'BinaryReadStream',
        desc: 'The content as it arrives, one chunk in memory: `read()` answers the next ' +
          '`Data`, `nil` at the end, beside an `info` property and `cancel()`. The operation ' +
          'completes at the headers; the last read verifies the length and the digest. ' +
          'Options as `bytes()`.',
      },
      open: {
        name: '`open()`',
        sig: 'open(opts, ctrl) throws',
        returns: 'BinaryReadStream',
        desc: 'The same reader as `stream()`.',
      },
      pipe: {
        name: '`pipe()`',
        sig: 'pipe(sink, opts, ctrl) throws',
        returns: cls,
        desc: 'Copies the content into an open `OutputStream`, which stays the caller\'s to ' +
          'close, or a `(Data) -> Void` given each chunk, and returns the entity.',
      },
      save: {
        name: '`save()`',
        sig: 'save(path, opts, ctrl) throws',
        returns: cls,
        desc: 'Writes the content to a temporary file beside `path`, moved into place when ' +
          'whole. An existing file is kept unless `"overwrite"` is `.bool(true)`.',
      },
      saveInto: {
        name: '`saveInto()`',
        sig: 'saveInto(dir, opts, ctrl) throws',
        returns: cls,
        desc: 'As `save()`, into `dir` under the server\'s file name made safe, else the ' +
          '`"name"` option.',
      },
      token: {
        name: '`token()`',
        sig: 'token() throws',
        returns: 'VMap?',
        desc: 'The resume token of this slot\'s last download kept partial, as plain data, ' +
          'if any; else `nil`.',
      },
    },
  }
}


function sessionMethods(cls: string): FileLang['session'] {
  return {
    send: {
      name: '`send()`',
      sig: 'send(source, opts, ctrl) throws',
      returns: cls,
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        '`"chunk"` option\'s bytes, else the feature\'s `session.chunk`, and returns the ' +
        'entity. The control takes the handle\'s `"signal"` and `"progress"`.',
    },
    token: {
      name: '`token()`',
      sig: 'token() throws',
      returns: 'VMap',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
    },
    resume: {
      name: '`resume()`',
      sig: 'resume(token) throws',
      returns: cls,
      desc: 'A new instance of the entity, ready to `send()` from the token\'s offset. A ' +
        'token for another entity or dialect, or a malformed one, fails with ' +
        '`binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(ent: any, eVar: string, cls: string, imports: string,
  opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const items = exampleItems(ent, fileCallItems(ent, 'create')).map((it) => 'size' === it.name ?
    { ...it, code: /^\.double\(/.test(it.code) ? '.double(4.0)' : '.int(4)' } : it)
  const held = exampleItems(ent, sessionMatchItems(ent))
  return imports + opened +
    'let content = BinarySource.bytes(Data([1, 2, 3, 4]))\n' +
    'let ' + eVar + ' = client.' + swiftAccessor(ent.Name) + '() as! ' + cls + '\n' +
    '_ = try ' + eVar + '.create(' + mapLiteral(items) + ', nil)\n' +
    (0 === held.length ? '' : eVar + '.matchv(.map(' + mapLiteral(held) + '))\n') + '\n' +
    'do {\n' +
    '    try ' + eVar + '.send(content)\n' +
    '} catch {\n' +
    '    let token = try ' + eVar + '.token()\n' +
    '    try ' + eVar + '.resume(token).send(content)\n' +
    '}'
}


export {
  fileLang,
}
