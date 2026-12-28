import {
  entityIdField, entitySlots, slotMedia, matchExampleItems, requestExampleItems,
  entityClassName, entityCollection, fileMethods, entitySession, fileExampleVarName,
  fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang, OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { scalaVarName, scalaPackage, scalaLit, scalaOptionMap, quickClient, quickOptions } from './utility_scala'

import { LANG, javaMapItems, javaMapOf } from './Language_scala'


// The names the file examples declare beside the entity's own variable.
const LOCALS = ['client', 'content', 'err', 'handle', 'head', 'info', 'options', 'token']


type Item = { name: string, code: string }


// The record a file example addresses: what a slot's read is matched by, its
// write is sent with, or a call takes. A handle sends no header and no cookie
// from it.
function fileIdentity(ent: any, op: string, way: 'read' | 'write' | 'call'): Item[] {
  const idF = entityIdField(ent)
  const items = javaMapItems(('read' === way ? matchExampleItems(ent, op, idF) :
    requestExampleItems(ent, op).filter((it: any) => !it.optional || it.name === idF))
    .filter((it: any) => 'call' === way || null == it.wire))
  return items
    .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    .map((it: any) => ({
      name: it.name,
      code: scalaLit(it.type, it.name === idF ? ent.name + '_id' : it.name),
    }))
}


function mapLiteral(items: Item[]): string {
  return 0 === items.length ? 'new java.util.LinkedHashMap[String, Object]()' :
    javaMapOf(items.map((it) => JSON.stringify(it.name) + ', ' + it.code), 'java.util.')
}


// A lone map at the top breaks after its key, as the example has always shown it.
function openedMap(pairs: OptionPairs): string {
  const [key, value] = pairs[0]
  return 1 === pairs.length && Array.isArray(value) ?
    'java.util.Map.of(' + JSON.stringify(key) + ',\n  ' + scalaOptionMap(value) + ')' :
    scalaOptionMap(pairs)
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const slots = entitySlots(ent)
  const accessor = scalaVarName(ent.name)
  const eVar = fileExampleVarName(accessor, LANG, LOCALS)
  const cls = entityClassName(ent, entityCollection(model))
  const pkg = scalaPackage(model)
  const SDK = model.const.Name + 'SDK'
  const handle = (slot: string) => eVar + '.binary(' + ('' === slot ? '' : JSON.stringify(slot)) + ')'
  const digest = plugins.includes('digest')
  const file = JSON.stringify(ent.name + '.bin')

  const imports = (error: boolean) =>
    'import ' + pkg + '.core.' + SDK + '\n' +
    (error ? 'import ' + pkg + '.core.SdkError\n' : '') +
    'import ' + pkg + '.entity.' + cls + '\n\n'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  // A map of objects takes a boxed true, and one its values type takes either.
  const given = (on: string) => quickOptions(model, target, showKey, showSecret,
    feature ? [['feature.binary.active', on]] : [], feature ? ['binary'] : [])
  const options = given('java.lang.Boolean.TRUE')
  const opened = (feature ? 1 : 0) < options.length ? quickClient(model, options, [eVar, ...LOCALS]) + '\n' :
    'val client = new ' + SDK + '(' + (0 === options.length ? 'null' : openedMap(given('true'))) + ')\n'
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const entity = 'val ' + eVar + ' = client.' + accessor + '(null).asInstanceOf[' + cls + ']\n'

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const matched = null == reader ? '' :
    eVar + '.matchArgs(' + mapLiteral(fileIdentity(ent, String(reader.read), 'read')) + ')\n\n'

  const read = null == reader ? undefined : imports(false) + opened + entity + matched +
    (feature ?
      'val handle = ' + handle(reader.name) + '\n' +
      'val head: Array[Byte] = handle.bytes(java.util.Map.of("range",\n' +
      '  java.util.Map.of("start", 0, "length", 4)))\n' +
      'val info: java.util.Map[String, Object] = handle.info()' :
      'val content: Array[Byte] = ' + handle(reader.name) + '.bytes()')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : imports(false) + opened + entity +
    eVar + '.data(' + mapLiteral(fileIdentity(ent, String(writer.write), 'write')) + ')\n\n' +
    handle(writer.name) + '.put(client.binary.bytes(Array[Byte](1, 2, 3, 4)' +
    (null == writeType ? '' : ', mediaType = ' + JSON.stringify(writeType)) + ')' +
    (feature && digest ? ', java.util.Map.of("digest", "sha-256")' : '') + ')'

  const resume = null == reader ? undefined : imports(true) + opened + entity + matched +
    'val handle = ' + handle(reader.name) + '\n' +
    'try {\n' +
    '    handle.save(' + file + ', java.util.Map.of("keepPartial", true))\n' +
    '}\n' +
    'catch {\n' +
    '    case err: SdkError =>\n' +
    '        val token = if (null == err.resume) throw err else err.resume\n' +
    '        handle.save(' + file + ', java.util.Map.of("resume", token))\n' +
    '}'

  return {
    fence: 'scala',
    data: '`data()`',
    handle,
    control: 'The options, `opts`, and the control, `ctrl`, are each a ' +
      '`java.util.Map[String, Object]` or `null`, and both default to `null`. The control ' +
      'takes the caller\'s `"signal"`, a `java.util.concurrent.Future` whose completion ' +
      'cancels the call' + (feature ?
        '; and a `"progress"` function, a `java.util.Map[String, Object] => Any` or a ' +
        '`Consumer`, called with `slot`, `direction`, `count`, `total`, `attempt` and ' +
        '`restarted` at most every 100 ms and once at the end.' : '.'),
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
        returns: 'Array[Byte]',
        desc: feature ?
          'The content, whole or one `"range"` (`{ "start", "length" }` or `{ "last" }`)' +
          within + '. Options: `"range"`, `"acceptWhole"`, `"ifMatch"`.' :
          'The whole content' + within + '.',
      },
      put: {
        name: '`put()`',
        sig: 'put(source, opts, ctrl)',
        returns: cls,
        desc: 'Sends a source as the content, and returns the entity.' + (feature ?
          ' Options: `"ifMatch"`, `"ifNoneMatch"`' + (digest ?
            ', and `"digest"` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`info()`',
        sig: 'info()',
        returns: 'java.util.Map[String, Object]',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, ' +
          '`name`, `size`, `type`, `etag`, `digest` and `range`, each where it said it; ' +
          '`null` before one.',
      },
      stream: {
        name: '`stream()`',
        sig: 'stream(opts, ctrl)',
        returns: 'java.io.InputStream',
        desc: 'The content as it arrives, one chunk in memory, as a `BinaryReadStream` with an ' +
          '`info` member and `cancel()`. The operation completes at the headers; the last ' +
          'read verifies the length and the digest. Options as `bytes()`.',
      },
      open: {
        name: '`open()`',
        sig: 'open(opts, ctrl)',
        returns: 'java.io.InputStream',
        desc: 'The same reader as `stream()`.',
      },
      pipe: {
        name: '`pipe()`',
        sig: 'pipe(sink, opts, ctrl)',
        returns: cls,
        desc: 'Copies the content into an `OutputStream`, closed once the content is whole, ' +
          'or into an `Array[Byte] => Any` or a `Consumer` given each chunk, and returns the ' +
          'entity.',
      },
      save: {
        name: '`save()`',
        sig: 'save(path, opts, ctrl)',
        returns: cls,
        desc: 'Writes the content to a temporary file beside `path`, a `String`, moved into ' +
          'place when whole. An existing file is kept unless `"overwrite"` is `true`.',
      },
      saveInto: {
        name: '`saveInto()`',
        sig: 'saveInto(dir, opts, ctrl)',
        returns: cls,
        desc: 'As `save()`, into `dir` under the server\'s file name made safe, else the ' +
          '`"name"` option.',
      },
      token: {
        name: '`token()`',
        sig: 'token()',
        returns: 'java.util.Map[String, Object]',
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
      returns: 'java.util.Map[String, Object]',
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
    'val content = client.binary.bytes(Array[Byte](1, 2, 3, 4))\n' +
    'val ' + eVar + ' = client.' + accessor + '(null).create(' + mapLiteral(items) + ', null)\n' +
    '  .asInstanceOf[' + cls + ']\n\n' +
    'try {\n' +
    '    ' + eVar + '.send(content)\n' +
    '}\n' +
    'catch {\n' +
    '    case err: SdkError =>\n' +
    '        val token = ' + eVar + '.token()\n' +
    '        client.' + accessor + '(null).asInstanceOf[' + cls + '].resume(token).send(content)\n' +
    '}'
}


export {
  fileLang,
}
