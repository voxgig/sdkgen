import {
  entityIdField, entitySlots, slotMedia, matchExampleItems, requestExampleItems,
  entityClassName, entityCollection, fileMethods, entitySession, fileExampleVarName,
  fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { javaLit, javaOptionMap, javaPackage, javaVarName, quickClient, quickOptions } from './utility_java'

import { LANG, javaMapItems, javaMapOf } from './Language_java'


// The names the file examples declare beside the entity's own variable.
const LOCALS = ['client', 'content', 'err', 'handle', 'head', 'info', 'options', 'token']


type Item = { name: string, code: string }


// The record a file example addresses: what a slot's read is matched by, its
// write is sent with, or a call takes. A handle sends no header and no cookie
// from it.
function fileIdentity(ent: any, op: string, way: 'read' | 'write' | 'call'): Item[] {
  const idF = entityIdField(ent)
  const items = ('read' === way ? matchExampleItems(ent, op, idF) :
    requestExampleItems(ent, op).filter((it: any) => !it.optional || it.name === idF))
    .filter((it: any) => 'call' === way || null == it.wire)
  return javaMapItems(items)
    .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    .map((it: any) => ({
      name: it.name,
      code: javaLit(it.type, it.name === idF ? ent.name + '_id' : it.name),
    }))
}


function mapLiteral(items: Item[]): string {
  return 0 === items.length ? 'Map.of()' :
    javaMapOf(items.map((it) => JSON.stringify(it.name) + ', ' + it.code))
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const slots = entitySlots(ent)
  const accessor = javaVarName(ent.name)
  const eVar = fileExampleVarName(accessor, LANG, LOCALS)
  const cls = entityClassName(ent, entityCollection(model))
  const pkg = javaPackage(model)
  const SDK = model.const.Name + 'SDK'
  const handle = (slot: string) => eVar + '.binary(' + ('' === slot ? '' : JSON.stringify(slot)) + ')'
  const digest = plugins.includes('digest')

  const imports = (error: boolean) => 'import java.util.Map;\n' +
    'import ' + pkg + '.core.' + SDK + ';\n' +
    (error ? 'import ' + pkg + '.core.SdkError;\n' : '') +
    'import ' + pkg + '.entity.' + cls + ';\n\n'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = feature ? [['feature.binary.active', 'true']] : []
  const options = quickOptions(model, target, showKey, showSecret, own, feature ? ['binary'] : [])
  const opened = own.length < options.length ? quickClient(model, options, [eVar, ...LOCALS]) :
    SDK + ' client = new ' + SDK + '(' + (0 === options.length ? '' : javaOptionMap(options)) + ');\n'
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const entity = cls + ' ' + eVar + ' = (' + cls + ') client.' + accessor + '(null);\n'

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const read = null == reader ? undefined : imports(false) + opened + entity +
    eVar + '.match(' + mapLiteral(fileIdentity(ent, String(reader.read), 'read')) + ');\n\n' +
    (feature ?
      'var handle = ' + handle(reader.name) + ';\n' +
      'byte[] head = handle.bytes(Map.of("range", Map.of("start", 0, "length", 4)));\n' +
      'Map<String, Object> info = handle.info();' :
      'byte[] content = ' + handle(reader.name) + '.bytes();')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : imports(false) + opened + entity +
    eVar + '.data(' + mapLiteral(fileIdentity(ent, String(writer.write), 'write')) + ');\n\n' +
    handle(writer.name) + '.put(client.binary.bytes(new byte[] { 1, 2, 3, 4 }' +
    (null == writeType ? '' : ', null, ' + JSON.stringify(writeType)) + ')' +
    (feature && digest ? ', Map.of("digest", "sha-256")' : '') + ');'

  const resume = null == reader ? undefined : imports(true) + opened + entity +
    eVar + '.match(' + mapLiteral(fileIdentity(ent, String(reader.read), 'read')) + ');\n\n' +
    'var handle = ' + handle(reader.name) + ';\n' +
    'try {\n' +
    '    handle.save(' + JSON.stringify(ent.name + '.bin') + ', Map.of("keepPartial", true));\n' +
    '}\n' +
    'catch (SdkError err) {\n' +
    '    if (err.resume == null) {\n' +
    '        throw err;\n' +
    '    }\n' +
    '    handle.save(' + JSON.stringify(ent.name + '.bin') + ', Map.of("resume", err.resume));\n' +
    '}'

  return {
    fence: 'java',
    data: '`data()`',
    handle,
    control: 'The options, `opts`, and the control, `ctrl`, are each a `Map<String, Object>` ' +
      'or `null`, and every method has an overload without them. The control takes the ' +
      'caller\'s `"signal"`, a `Future` whose completion cancels the call' + (feature ?
        '; and a `"progress"` `Consumer<Map<String, Object>>`, called with `slot`, ' +
        '`direction`, `count`, `total`, `attempt` and `restarted` at most every 100 ms and ' +
        'once at the end.' : '.'),
    read,
    write,
    resumeOption: {
      keep: '`"keepPartial"` set to `true`',
      resume: '`"resume"`',
      error: 'the `SdkError`\'s `resume` field',
    },
    resume,
    session: sessionMethods(cls),
    sessionExample: sessionExample(ent, eVar, accessor, cls, imports(true), opened),
    methods: {
      bytes: {
        name: '`bytes()`',
        sig: 'bytes(opts, ctrl)',
        returns: 'byte[]',
        desc: feature ?
          'The content, whole or one `"range"` (`{ "start", "length" }` or `{ "last" }`)' +
          within + '. Options: `"range"`, `"acceptWhole"`, `"ifMatch"`.' :
          'The whole content' + within + '.',
      },
      put: {
        name: '`put()`',
        sig: 'put(source, opts, ctrl)',
        returns: 'SdkEntity',
        desc: 'Sends a source as the content, and returns the entity.' + (feature ?
          ' Options: `"ifMatch"`, `"ifNoneMatch"`' + (digest ?
            ', and `"digest"` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`info()`',
        sig: 'info()',
        returns: 'Map<String, Object>',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, ' +
          '`name`, `size`, `type`, `etag`, `digest` and `range`, each where it said it; ' +
          '`null` before one.',
      },
      stream: {
        name: '`stream()`',
        sig: 'stream(opts, ctrl)',
        returns: 'InputStream',
        desc: 'The content as it arrives, one chunk in memory, with `info()` and `cancel()`. ' +
          'The operation completes at the headers; the last read verifies the length and ' +
          'the digest. Options as `bytes()`.',
      },
      open: {
        name: '`open()`',
        sig: 'open(opts, ctrl)',
        returns: 'InputStream',
        desc: 'The same reader as `stream()`.',
      },
      pipe: {
        name: '`pipe()`',
        sig: 'pipe(sink, opts, ctrl)',
        returns: 'SdkEntity',
        desc: 'Copies the content into an `OutputStream`, which stays the caller\'s to close, ' +
          'or a `Consumer<byte[]>` given each chunk, and returns the entity.',
      },
      save: {
        name: '`save()`',
        sig: 'save(path, opts, ctrl)',
        returns: 'SdkEntity',
        desc: 'Writes the content to a temporary file beside `path`, a `String` or a `Path`, ' +
          'moved into place when whole. An existing file is kept unless `"overwrite"` is ' +
          '`true`.',
      },
      saveInto: {
        name: '`saveInto()`',
        sig: 'saveInto(dir, opts, ctrl)',
        returns: 'SdkEntity',
        desc: 'As `save()`, into `dir` under the server\'s file name made safe, else the ' +
          '`"name"` option.',
      },
      token: {
        name: '`token()`',
        sig: 'token()',
        returns: 'Map<String, Object>',
        desc: 'The resume token of this slot\'s last download kept partial, as plain data, ' +
          'if any; else `null`.',
      },
    },
  }
}


function sessionMethods(cls: string): FileLang['session'] {
  return {
    send: {
      name: '`send()`',
      sig: 'send(source, opts, ctrl)',
      returns: cls,
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        '`"chunk"` option\'s bytes, else the feature\'s `session.chunk`, and returns the ' +
        'entity. The control takes the handle\'s `"signal"` and `"progress"`.',
    },
    token: {
      name: '`token()`',
      sig: 'token()',
      returns: 'Map<String, Object>',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
    },
    resume: {
      name: '`resume()`',
      sig: 'resume(token)',
      returns: cls,
      desc: 'A new instance of the entity, ready to `send()` from the token\'s offset. A ' +
        'token for another entity or dialect, or a malformed one, fails with ' +
        '`binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(ent: any, eVar: string, accessor: string, cls: string, imports: string,
  opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const items = fileIdentity(ent, 'create', 'call').map((it) => 'size' === it.name ?
    { ...it, code: /L$/.test(it.code) ? '4L' : /\.0$/.test(it.code) ? '4.0' : '4' } : it)
  return imports + opened +
    'var content = client.binary.bytes(new byte[] { 1, 2, 3, 4 });\n' +
    cls + ' ' + eVar + ' = (' + cls + ') client.' + accessor + '(null).create(' +
    mapLiteral(items) + ', null);\n\n' +
    'try {\n' +
    '    ' + eVar + '.send(content);\n' +
    '}\n' +
    'catch (SdkError err) {\n' +
    '    Map<String, Object> token = ' + eVar + '.token();\n' +
    '    ((' + cls + ') client.' + accessor + '(null)).resume(token).send(content);\n' +
    '}'
}


export {
  fileLang,
}
