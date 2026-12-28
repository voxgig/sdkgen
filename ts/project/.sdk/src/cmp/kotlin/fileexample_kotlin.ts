import {
  canonScalarKey, entityIdField, entitySlots, slotMedia, matchExampleItems, requestExampleItems,
  entityClassName, entityCollection, fileMethods, entitySession, fileExampleVarName,
  fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { kotlinOptions, kotlinPackage, kotlinString, kotlinVarName, quickOptions } from './utility_kotlin'

import { LANG } from './Language_kotlin'


// The names the file examples declare beside the entity's own variable.
const LOCALS = ['client', 'content', 'err', 'handle', 'head', 'info', 'token']


type Item = { name: string, code: string }


function kotlinLit(type: any, placeholder: string): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'null'
  if ('INTEGER' === k) return '1L'
  if ('NUMBER' === k) return '1.0'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return 'listOf<Any?>()'
  if ('OBJECT' === k) return 'mapOf<String, Any?>()'
  return kotlinString(placeholder)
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
      code: kotlinLit(it.type, it.name === idF ? ent.name + '_id' : it.name),
    }))
}


function mapLiteral(items: Item[]): string {
  return 'mutableMapOf<String, Any?>(' +
    items.map((it) => kotlinString(it.name) + ' to ' + it.code).join(', ') + ')'
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const slots = entitySlots(ent)
  const accessor = kotlinVarName(ent.name)
  const eVar = fileExampleVarName(accessor, LANG, LOCALS)
  const cls = entityClassName(ent, entityCollection(model))
  const pkg = kotlinPackage(model)
  const SDK = model.const.Name + 'SDK'
  const handle = (slot: string) => eVar + '.binary(' + ('' === slot ? '' : kotlinString(slot)) + ')'
  const digest = plugins.includes('digest')
  const file = kotlinString(ent.name + '.bin')

  const imports = (error: boolean) =>
    'import ' + pkg + '.core.' + SDK + '\n' +
    (error ? 'import ' + pkg + '.core.SdkError\n' : '') +
    'import ' + pkg + '.entity.' + cls + '\n\n'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = feature ? [['feature.binary.active', 'true']] : []
  const options = quickOptions(model, target, showKey, showSecret, own, feature ? ['binary'] : [])
  const opened = 'val client = ' + SDK + '(' + (0 === options.length ? 'null' :
    kotlinOptions(options, 'mapOf(', own.length < options.length)) + ')\n'
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const entity = 'val ' + eVar + ' = client.' + accessor + '(null) as ' + cls + '\n'

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const matched = null == reader ? '' :
    eVar + '.match(' + mapLiteral(fileIdentity(ent, String(reader.read), 'read')) + ')\n\n'

  const read = null == reader ? undefined : imports(false) + opened + entity + matched +
    (feature ?
      'val handle = ' + handle(reader.name) + '\n' +
      'val head: ByteArray = handle.bytes(mapOf("range" to mapOf("start" to 0, "length" to 4)))\n' +
      'val info: Map<String, Any?>? = handle.info()' :
      'val content: ByteArray = ' + handle(reader.name) + '.bytes()')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : imports(false) + opened + entity +
    eVar + '.data(' + mapLiteral(fileIdentity(ent, String(writer.write), 'write')) + ')\n\n' +
    handle(writer.name) + '.put(client.binary.bytes(byteArrayOf(1, 2, 3, 4)' +
    (null == writeType ? '' : ', type = ' + kotlinString(writeType)) + ')' +
    (feature && digest ? ', mapOf("digest" to "sha-256")' : '') + ')'

  const resume = null == reader ? undefined : imports(true) + opened + entity + matched +
    'val handle = ' + handle(reader.name) + '\n' +
    'try {\n' +
    '    handle.save(' + file + ', mapOf("keepPartial" to true))\n' +
    '}\n' +
    'catch (err: SdkError) {\n' +
    '    val token = err.resume ?: throw err\n' +
    '    handle.save(' + file + ', mapOf("resume" to token))\n' +
    '}'

  return {
    fence: 'kotlin',
    data: '`data()`',
    handle,
    control: 'The options, `opts`, and the control, `ctrl`, are each a `Map<String, Any?>` ' +
      'or `null`, and both default to `null`. The control takes the caller\'s `"signal"`, a ' +
      '`Future` whose completion cancels the call' + (feature ?
        '; and a `"progress"` `(Map<String, Any?>) -> Unit`, called with `slot`, ' +
        '`direction`, `count`, `total`, `attempt` and `restarted` at most every 100 ms and ' +
        'once at the end.' : '.'),
    read,
    write,
    resumeOption: {
      keep: '`"keepPartial"` set to `true`',
      resume: '`"resume"`',
      error: 'the `SdkError`\'s `resume` property',
    },
    resume,
    session: sessionMethods(cls),
    sessionExample: sessionExample(ent, eVar, accessor, cls, imports(true), opened),
    methods: {
      bytes: {
        name: '`bytes()`',
        sig: 'bytes(opts, ctrl)',
        returns: 'ByteArray',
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
        returns: 'Map<String, Any?>?',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, ' +
          '`name`, `size`, `type`, `etag`, `digest` and `range`, each where it said it; ' +
          '`null` before one.',
      },
      stream: {
        name: '`stream()`',
        sig: 'stream(opts, ctrl)',
        returns: 'InputStream',
        desc: 'The content as it arrives, one chunk in memory, as a `BinaryReadStream` with an ' +
          '`info` property and `cancel()`. The operation completes at the headers; the last ' +
          'read verifies the length and the digest. Options as `bytes()`.',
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
          'or a `(ByteArray) -> Unit` given each chunk, and returns the entity.',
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
        returns: 'Map<String, Any?>?',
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
      returns: 'Map<String, Any?>',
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
    'val content = client.binary.bytes(byteArrayOf(1, 2, 3, 4))\n' +
    'val ' + eVar + ' = client.' + accessor + '(null).create(' + mapLiteral(items) + ', null) as ' +
    cls + '\n\n' +
    'try {\n' +
    '    ' + eVar + '.send(content)\n' +
    '}\n' +
    'catch (err: SdkError) {\n' +
    '    val token = ' + eVar + '.token()\n' +
    '    (client.' + accessor + '(null) as ' + cls + ').resume(token).send(content)\n' +
    '}'
}


export {
  fileLang,
}
