import {
  fileExampleText, entitySlots, slotMedia, fileCallItems, slotMatchItems, slotArgsItems,
  sessionMatchItems, entityClassName, entityCollection, fileMethods, entitySession,
  fileExampleVarName, fact, optionPath, slotsInSession,
} from '@voxgig/sdkgen'

import type { FileLang, OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { scalaPackage, scalaLit, scalaOptionMap, quickClient, quickOptions } from './utility_scala'

import { LANG, javaMapItems, javaMapOf, scalaAccessor } from './Language_scala'


// The names the file examples declare beside the entity's own variable.
const LOCALS = ['client', 'content', 'err', 'handle', 'head', 'info', 'options', 'token']


// What the create of an upload session calls the size of the whole file.
const FILE_SIZE = /^(?:(?:file|total|content)_)?(?:size|bytes|length)$/


type Item = { name: string, code: string }


// What a file example passes, each with the literal the example writes for it.
function exampleItems(ent: any, items: any[]): Item[] {
  return javaMapItems(items).map((it: any) => ({
    name: it.name,
    code: scalaLit(it.type, fileExampleText(ent, it)),
  }))
}


function mapLiteral(items: Item[]): string {
  return 0 === items.length ? 'new java.util.LinkedHashMap[String, Object]()' :
    javaMapOf(items.map((it) => JSON.stringify(it.name) + ', ' + it.code), 'java.util.')
}


// The options of a call, each with its value's code, where it has any.
function optionsMap(options: [string, string][]): string {
  return 0 === options.length ? '' :
    ', ' + javaMapOf(options.map(([name, code]) => JSON.stringify(name) + ', ' + code), 'java.util.')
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
  const { feature, plugins, links, sessions, parts } = fileMethods(model, target)
  const slots = entitySlots(ent, { links, sessions })
  const accessor = scalaAccessor(ent.name)
  const eVar = fileExampleVarName(accessor, LANG, LOCALS)
  const cls = entityClassName(ent, entityCollection(model))
  const session = entitySession(ent, { parts })
  const sentCls = session && 'complete' in session && null != session.complete?.entity ?
    entityClassName({ name: session.complete.entity }, entityCollection(model)) : cls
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
  const matched = (slot: any, way: 'read' | 'write') =>
    'val ' + eVar + ' = client.' + accessor + '(null).asInstanceOf[' + cls + ']\n' +
    eVar + '.matchArgs(' + mapLiteral(exampleItems(ent, slotMatchItems(ent, slot, way))) + ')\n\n'

  // What the operation that answers with a slot's link takes besides the match.
  const args = (slot: any, way: 'read' | 'write'): [string, string][] => {
    const items = exampleItems(ent, slotArgsItems(ent, slot, way))
    return 0 === items.length ? [] : [['args', mapLiteral(items)]]
  }

  const reader = slots.find((s: any) => shows(s, 'read'))
  const writer = slots.find((s: any) => shows(s, 'write'))

  const read = null == reader ? undefined : imports(false) + opened + matched(reader, 'read') +
    (feature ?
      'val handle = ' + handle(reader.name) + '\n' +
      'val head: Array[Byte] = handle.bytes(java.util.Map.of("range",\n' +
      '  java.util.Map.of("start", 0, "length", 4)' +
      args(reader, 'read').map(([name, code]) => ', ' + JSON.stringify(name) + ', ' + code).join('') + '))\n' +
      'val info: java.util.Map[String, Object] = handle.info()' :
      'val content: Array[Byte] = ' + handle(reader.name) + '.bytes()')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const putOptions: [string, string][] = null == writer ? [] : null == writer.write ? args(writer, 'write') :
    feature && digest ? [['digest', '"sha-256"']] : []
  const write = null == writer ? undefined : imports(false) + opened + matched(writer, 'write') +
    handle(writer.name) + '.put(client.binary.bytes(Array[Byte](1, 2, 3, 4)' +
    (null == writeType || writeType.includes('*') ? '' : ', mediaType = ' + JSON.stringify(writeType)) + ')' +
    optionsMap(putOptions) + ')'

  // An upload in a session goes on by its token where it fails, but never after the
  // bytes of another. A slot with no other write shows it best.
  const opens = slotsInSession(slots)
  const uploads = opens.filter((s: any) => shows(s, 'write'))
  const uploader = uploads.find((s: any) => null == s.write) ?? uploads[0]
  const upload = null == uploader ? undefined : imports(true) + opened + matched(uploader, 'write') +
    (null == uploader.write ? '' : '// Content above ' + uploader.max + ' bytes goes in an upload session.\n') +
    'val content = client.binary.bytes(Array[Byte](1, 2, 3, 4))\n' +
    'val handle = ' + handle(uploader.name) + '\n' +
    'try {\n' +
    '    handle.put(content' + optionsMap(args(uploader, 'write')) + ')\n' +
    '}\n' +
    'catch {\n' +
    '    case err: SdkError =>\n' +
    '        val token = if (null == handle.token()) throw err else handle.token()\n' +
    '        // Bytes of an earlier upload are in the session.\n' +
    '        if ("binary_session_conflict" == err.code) {\n' +
    '            client.binary.abort(token)\n' +
    '            throw err\n' +
    '        }\n' +
    '        handle.put(content, java.util.Map.of("resume", token))\n' +
    '}'

  const resume = null == reader ? undefined : imports(true) + opened + matched(reader, 'read') +
    'val handle = ' + handle(reader.name) + '\n' +
    'try {\n' +
    '    handle.save(' + file + optionsMap([['keepPartial', 'true'], ...args(reader, 'read')]) + ')\n' +
    '}\n' +
    'catch {\n' +
    '    case err: SdkError =>\n' +
    '        val token = if (null == err.resume) throw err else err.resume\n' +
    '        handle.save(' + file + optionsMap([['resume', 'token'], ...args(reader, 'read')]) + ')\n' +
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
    write: null == uploader?.write && uploader === writer ? upload : write,
    far: '`client.binary.link(url)`',
    farOptions: 'A second argument, a map, takes `"method"`, an upload\'s own (`PUT` when absent), ' +
      '`"headers"`, the file\'s media `"type"`, its `"digest"`, which a download verifies, and `"expires"`, ' +
      'the time when the link ends.',
    upload: !sessions?.length ? undefined : {
      resume: '`"resume"`',
      abort: '`client.binary.abort(token)`',
      far: '`"session"`',
      example: upload,
    },
    resumeOption: {
      keep: '`"keepPartial"` set to `true`',
      resume: '`"resume"`',
      error: 'the `SdkError`\'s `resume` field',
    },
    resume,
    session: sessionMethods(cls, session, sentCls),
    sessionExample: sessionExample(ent, eVar, accessor, cls, imports(true) + opened, parts),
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
            ', and `"digest"` (`"sha-256"` or `"sha-512"`)' + (slots.some((s: any) => null != s.link?.write) ?
              ', which an upload by a link refuses.' : '.') : '.') : '') + (0 === opens.length ? '' :
          ' An upload session also takes `"resume"` (a token of `token()`), `"chunk"` (the most bytes of ' +
          'one append) and `"size"` (for a source that does not know its own).'),
      },
      info: {
        name: '`info()`',
        sig: 'info()',
        returns: 'java.util.Map[String, Object]',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, ' +
          '`name`, `size`, `type`, `etag`, `digest` and `range`, each where it said it; ' +
          '`null` before one.' + (0 === opens.length ? '' : ' Where the last answer of an upload session ' +
            'was JSON, `answer` holds it as it came.'),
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
        desc: 0 === opens.length ? 'The resume token of this slot\'s last download kept partial, ' +
          'as plain data, if any; else `null`.' : 'The resume token that this slot kept last, as plain ' +
          'data: of an upload session, while an upload runs and after one that failed' +
          (plugins.includes('resume') ? ', or of a download kept partial' : '') + '; else `null`.',
      },
      link: {
        name: '`link()`',
        sig: 'link(way, opts, ctrl)',
        returns: 'java.util.Map[String, Object]',
        desc: 'The link to read or to write the slot by, as `way` says (`"read"` or `"write"`), for a ' +
          'program that moves the bytes itself: its `url`, `method` and `headers`, and in `expires` an ' +
          'ISO time, where the API states one. A form that takes the file has `fields`, and in `file` the ' +
          'name of the part that holds it. ' +
          (0 === opens.length ? '' : 'Where the link opens an upload session, `session` names its ' +
            'protocol and there is no `method`. ') + 'Where an operation ends the upload, `complete` holds ' +
          'what it takes. No byte moves, and the link is a secret. Option: `"args"`.',
      },
    },
  }
}


// Whether an example can move a slot's bytes: not where only a record that an operation
// answered with before holds the link.
function shows(slot: any, way: 'read' | 'write'): boolean {
  const link = slot.link?.[way]
  return null != slot[way] || (null != link && ('' !== link.action || 'load' === link.op))
}


function sessionMethods(cls: string, session: any, sentCls: string): FileLang['session'] {
  const inParts = 'parts' === session?.dialect
  const { complete } = session ?? {}
  return {
    send: {
      name: '`send()`',
      sig: 'send(source, opts, ctrl)',
      returns: sentCls,
      desc: (!inParts ? 'Sends a source from the offset the server holds, in appends of at most the ' +
        '`"chunk"` option\'s bytes, else the feature\'s `session.chunk`, and returns the entity.' :
        'Sends a source in parts, ' + (null == complete ? 'and returns the entity.' :
          'completes the upload, and returns ' + (null == complete.entity ?
            'the entity, which then holds what the completion answered.' :
            'the `' + sentCls + '` that the completion answered.'))) +
        ' The control takes the handle\'s `"signal"` and `"progress"`' +
        (inParts ? ', which is told the number of the `"part"` in flight as well.' : '.'),
    },
    token: {
      name: '`token()`',
      sig: 'token()',
      returns: 'java.util.Map[String, Object]',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and ' + (inParts ? 'what the upload needs of the parts sent.' :
        'the session URL where the server gave one.') + ' It is a capability, registered as a secret.',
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


// A session opened by its create, sent, and on failure resumed from its token. One in
// parts shows its answer, which can be a record of another entity.
function sessionExample(ent: any, eVar: string, accessor: string, cls: string, opened: string,
  parts: any): string | undefined {
  const session = entitySession(ent, { parts })
  if (null == session || null == ent.op?.create) {
    return undefined
  }
  const items = exampleItems(ent, fileCallItems(ent, 'create')).map((it) =>
    /^1(?:L|\.0)?$/.test(it.code) && FILE_SIZE.test(it.name) ? { ...it, code: it.code.replace('1', '4') } : it)
  const held = exampleItems(ent, sessionMatchItems(ent, { parts }))
  const inParts = 'part' in session
  const answers = inParts ? session.complete?.entity : undefined
  const done = fileExampleVarName(null == answers ? 'done' : scalaAccessor(answers), LANG, [...LOCALS, eVar])
  return opened +
    'val content = client.binary.bytes(Array[Byte](1, 2, 3, 4))\n' +
    'val ' + eVar + ' = client.' + accessor + '(null).create(' + mapLiteral(items) + ', null)\n' +
    '  .asInstanceOf[' + cls + ']\n' +
    (0 === held.length ? '' : eVar + '.matchArgs(' + mapLiteral(held) + ')\n') + '\n' +
    (inParts ? 'val ' + done + ' = ' : '') + 'try {\n' +
    '    ' + eVar + '.send(content)\n' +
    '}\n' +
    'catch {\n' +
    '    case err: SdkError =>\n' +
    '        val token = ' + eVar + '.token()\n' +
    '        client.' + accessor + '(null).asInstanceOf[' + cls + '].resume(token).send(content)\n' +
    '}' + (inParts ? '\nprintln(' + done + '.data())' : '')
}


export {
  fileLang,
}
