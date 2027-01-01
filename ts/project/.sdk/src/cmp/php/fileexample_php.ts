import {
  fileExampleText, entitySlots, slotMedia, fileCallItems, slotMatchItems, slotArgsItems, sessionMatchItems,
  litString, canonScalarKey, fileExampleVarName, entityClassName, entityCollection, fileMethods, entitySession,
  fact, optionPath, slotsInSession,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT, getModelPath } from '@voxgig/apidef'

import { phpOptionArray, quickOptions } from './utility_php'
import { LANG, phpEntityAccessor } from './Language_php'


// The names the file examples declare beside the entity's own variable.
const LOCALS = ['client', 'content', 'err', 'handle', 'head', 'info', 'token']

// What the create of an upload session calls the size of the whole file.
const FILE_SIZE = /^(?:(?:file|total|content)_)?(?:size|bytes|length)$/


type Item = { name: string, code: string, value: any }


// A field's example value, as the operation examples write it, and as data.
function phpValue(type: any, placeholder: string): { code: string, value: any } {
  const k = canonScalarKey(type)
  if ('NULL' === k) return { code: 'null', value: null }
  if ('INTEGER' === k || 'NUMBER' === k) return { code: '1', value: 1 }
  if ('BOOLEAN' === k) return { code: 'true', value: true }
  if ('ARRAY' === k) return { code: '[]', value: [] }
  if ('OBJECT' === k) return { code: '[]', value: {} }
  return { code: litString(LANG, placeholder), value: placeholder }
}


// What a file example passes, each with its value.
function exampleItems(ent: any, items: any[]): Item[] {
  return items.map((it: any) => ({
    name: it.name,
    ...phpValue(it.type, fileExampleText(ent, it)),
  }))
}


function arrayLiteral(items: Item[]): string {
  return '[' + items.map((it) => litString(LANG, it.name) + ' => ' + it.code).join(', ') + ']'
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins, links, sessions, parts } = fileMethods(model, target)
  const slots = entitySlots(ent, { links, sessions })
  const eVar = '$' + fileExampleVarName(ent.name, LANG, LOCALS)
  const accessor = '$client->' + phpEntityAccessor(ent.Name) + '()'
  const cls = entityClassName(ent, entityCollection(model), true)
  const session = entitySession(ent, { parts })
  const sentCls = session && 'complete' in session && null != session.complete?.entity ?
    entityClassName({ name: session.complete.entity, Name: session.complete.accessor },
      entityCollection(model), true) : cls
  const err = model.const.Name + 'Error'
  const handle = (slot: string) => eVar + '->binary(' + ('' === slot ? '' : litString(LANG, slot)) + ')'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'true']]
  const options = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = feature ? '$client = new ' + model.const.Name + 'SDK(' + (0 === options.length ? '' :
    phpOptionArray(options, own.length < options.length ? '' : undefined)) + ');\n' : ''
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const digest = plugins.includes('digest')
  const matched = (slot: any, way: 'read' | 'write') =>
    eVar + ' = ' + accessor + ';\n' +
    eVar + '->match_set(' + arrayLiteral(exampleItems(ent, slotMatchItems(ent, slot, way))) + ');\n\n'
  // What the operation that answers with a slot's link takes besides the match.
  const args = (slot: any, way: 'read' | 'write') => {
    const items = exampleItems(ent, slotArgsItems(ent, slot, way))
    return 0 === items.length ? [] : ['"args" => ' + arrayLiteral(items)]
  }

  const reader = slots.find((s: any) => shows(s, 'read'))
  const writer = slots.find((s: any) => shows(s, 'write'))

  const read = null == reader ? undefined : opened + matched(reader, 'read') +
    (feature ?
      '$handle = ' + handle(reader.name) + ';\n' +
      '$head = $handle->bytes([' +
      ['"range" => ["start" => 0, "length" => 4]', ...args(reader, 'read')].join(', ') + ']);\n' +
      '$info = $handle->info();' :
      '$content = ' + handle(reader.name) + '->bytes();')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const putOptions = null == writer ? [] : null == writer.write ? args(writer, 'write') :
    feature && digest ? ['"digest" => "sha-256"'] : []
  const write = null == writer ? undefined : opened + matched(writer, 'write') +
    handle(writer.name) + '->put($client->binary()->bytes("\\x01\\x02\\x03\\x04"' +
    (null == writeType || writeType.includes('*') ? '' : ', ["type" => ' + litString(LANG, writeType) + ']') + ')' +
    (0 === putOptions.length ? '' : ', [' + putOptions.join(', ') + ']') + ');'

  // An upload in a session goes on by its token where it fails, but never after the
  // bytes of another. A slot with no other write shows it best.
  const opens = slotsInSession(slots)
  const uploads = opens.filter((s: any) => shows(s, 'write'))
  const uploader = uploads.find((s: any) => null == s.write) ?? uploads[0]
  const given = null == uploader ? [] : args(uploader, 'write')
  const upload = null == uploader ? undefined : opened + matched(uploader, 'write') +
    (null == uploader.write ? '' : '// Content above ' + uploader.max + ' bytes goes in an upload session.\n') +
    '$content = $client->binary()->bytes("\\x01\\x02\\x03\\x04");\n' +
    '$handle = ' + handle(uploader.name) + ';\n' +
    'try {\n' +
    '    $handle->put($content' + (0 === given.length ? '' : ', [' + given.join(', ') + ']') + ');\n' +
    '} catch (' + err + ' $err) {\n' +
    '    $token = $handle->token();\n' +
    '    if (null === $token) {\n' +
    '        throw $err;\n' +
    '    }\n' +
    '    // Bytes of an earlier upload are in the session.\n' +
    '    if ("binary_session_conflict" === $err->sdk_code) {\n' +
    '        $client->binary()->abort($token);\n' +
    '        throw $err;\n' +
    '    }\n' +
    '    $handle->put($content, ["resume" => $token]);\n' +
    '}'

  const save = (option: string) => '$handle->save(' + litString(LANG, ent.name + '.bin') + ', [' +
    [option, ...(null == reader ? [] : args(reader, 'read'))].join(', ') + ']);'
  const resume = null == reader ? undefined : opened + matched(reader, 'read') +
    '$handle = ' + handle(reader.name) + ';\n' +
    'try {\n' +
    '    ' + save('"keepPartial" => true') + '\n' +
    '} catch (' + err + ' $err) {\n' +
    '    if (null === $err->resume) {\n' +
    '        throw $err;\n' +
    '    }\n' +
    '    ' + save('"resume" => $err->resume') + '\n' +
    '}'

  return {
    fence: 'php',
    data: '`data_get()`',
    handle,
    control: 'The control, `$ctrl`, takes the caller\'s `"signal"`: a callable answering true ' +
      'once the call is cancelled' + (feature ?
        '; and a `"progress"` callable, called with an array of `"slot"`, `"direction"`, ' +
        '`"count"`, `"total"`, `"attempt"` and `"restarted"` at most every 100 ms and once at the end.' :
        '.'),
    read,
    write: null == uploader?.write && uploader === writer ? upload : write,
    far: '`$client->binary()->link($url)`',
    farOptions: 'A second argument takes `"method"`, an upload\'s own (`PUT` when absent), `"headers"`, ' +
      'the file\'s media `"type"`, its `"digest"`, which a download verifies, and `"expires"`, the time ' +
      'when the link ends.',
    upload: !sessions?.length ? undefined : {
      resume: '`"resume"`',
      abort: '`$client->binary()->abort($token)`',
      far: '`"session"`',
      example: upload,
    },
    resumeOption: { keep: '`"keepPartial" => true`', resume: '`"resume"`', error: '`$err->resume`' },
    resume,
    session: sessionMethods(cls, session, sentCls),
    sessionExample: sessionExample(model, ent, eVar, accessor, opened, parts),
    methods: {
      bytes: {
        name: '`bytes()`',
        sig: 'bytes(?array $opts = null, ?array $ctrl = null)',
        returns: 'string',
        desc: feature ?
          'The content as a binary `string`, whole or one `"range"` (`["start", "length"]` or ' +
          '`["last"]`)' + within + '. Options: `"range"`, `"acceptWhole"`, `"ifMatch"`.' :
          'The whole content as a binary `string`' + within + '.',
      },
      put: {
        name: '`put()`',
        sig: 'put(mixed $source, ?array $opts = null, ?array $ctrl = null)',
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
        returns: '?array',
        desc: 'What the server said of this slot\'s last completed transfer: `"status"`, ' +
          '`"name"`, `"size"`, `"type"`, `"etag"`, `"digest"` and `"range"`, each where it said it.' +
          (0 === opens.length ? '' : ' Where the last answer of an upload session was JSON, `"answer"` ' +
            'holds it as it came.'),
      },
      stream: {
        name: '`stream()`',
        sig: 'stream(?array $opts = null, ?array $ctrl = null)',
        returns: 'IteratorAggregate',
        desc: 'The content as it arrives, one chunk in memory, for `foreach`, with `info()` and ' +
          '`cancel()`. The operation completes at the headers; the last read verifies the length ' +
          'and the digest. Options as `bytes()`.',
      },
      open: {
        name: '`open()`',
        sig: 'open(?array $opts = null, ?array $ctrl = null)',
        returns: 'IteratorAggregate',
        desc: 'The same reader as `stream()`.',
      },
      pipe: {
        name: '`pipe()`',
        sig: 'pipe(mixed $sink, ?array $opts = null, ?array $ctrl = null)',
        returns: cls,
        desc: 'Copies the content into a stream resource, which stays the caller\'s to close, or ' +
          'a callable given each chunk.',
      },
      save: {
        name: '`save()`',
        sig: 'save(mixed $path, ?array $opts = null, ?array $ctrl = null)',
        returns: cls,
        desc: 'Writes the content to a temporary file beside `$path`, moved into place when ' +
          'whole. An existing file is kept unless `"overwrite" => true`.',
      },
      saveInto: {
        name: '`saveInto()`',
        sig: 'saveInto(mixed $dir, ?array $opts = null, ?array $ctrl = null)',
        returns: cls,
        desc: 'As `save()`, into `$dir` under the server\'s file name made safe, else the ' +
          '`"name"` option.',
      },
      token: {
        name: '`token()`',
        sig: 'token()',
        returns: '?array',
        desc: 0 === opens.length ? 'The resume token of this slot\'s last download kept partial, ' +
          'as plain data, if any.' : 'The resume token that this slot kept last, as plain data: of an ' +
          'upload session, while an upload runs and after one that failed' +
          (plugins.includes('resume') ? ', or of a download kept partial.' : '.'),
      },
      link: {
        name: '`link()`',
        sig: 'link(string $way, ?array $opts = null, ?array $ctrl = null)',
        returns: 'array',
        desc: 'The link to read or to write the slot by, as `$way` says (`"read"` or `"write"`), for a ' +
          'program that moves the bytes itself: its `"url"`, `"method"` and `"headers"`, and in ' +
          '`"expires"` an ISO time, where the API states one. A form that takes the file has ' +
          '`"fields"`, and in `"file"` the name of the part that holds it. ' +
          (0 === opens.length ? '' : 'Where the link opens an upload session, `"session"` names its ' +
            'protocol and there is no `"method"`. ') + 'Where an operation ends the upload, ' +
          '`"complete"` holds what it takes. No byte moves, and the link is a secret. Option: `"args"`.',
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
      sig: 'send(mixed $source, ?array $opts = null, ?array $ctrl = null)',
      returns: sentCls,
      desc: (!inParts ? 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and returns the entity.' :
        'Sends a source in parts, ' + (null == complete ? 'and returns the entity.' :
          'completes the upload, and returns ' + (null == complete.entity ?
            'the entity, which then holds what the completion answered.' :
            'the `' + complete.accessor + '` that the completion answered.'))) +
        ' The control takes the handle\'s `"signal"` and `"progress"`' +
        (inParts ? ', which is told the number of the `"part"` in flight as well.' : '.'),
    },
    token: {
      name: '`token()`',
      sig: 'token()',
      returns: 'array',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and ' + (inParts ? 'what the upload needs of the parts sent.' :
        'the session URL where the server gave one.') + ' It is a capability, registered as a secret.',
    },
    resume: {
      name: '`resume()`',
      sig: 'resume(mixed $token)',
      returns: cls,
      desc: 'A new instance of the entity, ready to `send()` from the token\'s offset. A token ' +
        'for another entity or dialect, or a malformed one, fails with `binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token. One in
// parts shows its answer, which can be a record of another entity.
function sessionExample(model: any, ent: any, eVar: string, accessor: string,
  opened: string, parts: any): string | undefined {
  const session = entitySession(ent, { parts })
  if (null == session || null == ent.op?.create) {
    return undefined
  }
  const items = exampleItems(ent, fileCallItems(ent, 'create'))
    .map((it) => '1' === it.code && FILE_SIZE.test(it.name) ? { ...it, code: '4', value: 4 } : it)
  const held = exampleItems(ent, sessionMatchItems(ent, { parts }))
  const inParts = 'part' in session
  const answers = inParts ? session.complete?.entity : undefined
  const done = '$' + fileExampleVarName(answers ?? 'done', LANG, [...LOCALS, eVar.slice(1)])
  const takes = inParts ? done + ' = ' : ''
  return opened +
    '$content = $client->binary()->bytes("\\x01\\x02\\x03\\x04");\n' +
    eVar + ' = ' + accessor + '->create(' + arrayLiteral(items) + ');\n' +
    (0 === held.length ? '' : eVar + '->match_set(' + arrayLiteral(held) + ');\n') + '\n' +
    'try {\n' +
    '    ' + takes + eVar + '->send($content);\n' +
    '} catch (' + model.const.Name + 'Error $err) {\n' +
    '    $token = ' + eVar + '->token();\n' +
    '    ' + takes + accessor + '->resume($token)->send($content);\n' +
    '}' + (inParts ? '\nprint_r(' + done + '->data_get());' : '')
}


// The attempts one save makes, the first included.
function attempts(model: any): number {
  const n = getModelPath(model, `main.${KIT}.feature.binary.config.options.attempts`, { required: false })
  return Number.isSafeInteger(n) && 0 < n ? n : 5
}


// What the examples read, for the test that runs them: each entity with a
// slot gets a record under every value they pass, whichever of them is its
// id, and each slot holds content of the media type it answers. Where
// a download resumes, the mock cuts the first save's every attempt short, so
// its example has a token to resume from.
function fileSeed(model: any, entities: any[], target: any): {
  entity: Record<string, any>, binary: Record<string, any>, net?: Record<string, any>
} {
  const entity: Record<string, any> = {}
  const binary: Record<string, any> = {}
  const { plugins, links, sessions } = fileMethods(model, target)
  const resumes = plugins.includes('fs') && plugins.includes('resume')
  const content = resumes ? 'Example file content, long enough to break and resume a download.' :
    'Example file content.'
  for (const ent of entities) {
    const slots = entitySlots(ent, { links, sessions })
    if (0 === slots.length) {
      continue
    }
    const record: Record<string, any> = {}
    const held: Record<string, any> = {}
    for (const s of slots) {
      if (shows(s, 'write')) {
        exampleItems(ent, slotMatchItems(ent, s, 'write')).forEach((it) => { record[it.name] = it.value })
      }
      if (shows(s, 'read')) {
        exampleItems(ent, slotMatchItems(ent, s, 'read')).forEach((it) => { record[it.name] = it.value })
      }
      held['' === s.name ? '$body' : s.name] = {
        data: content,
        type: slotMedia(ent, s).read || 'application/octet-stream',
      }
    }
    // A slot whose route names no record reads the entity's first by key:
    // `example_id` is seeded for that one.
    const ids = ['example_id', ...Object.values(record).filter((v) => 'object' !== typeof v).map(String)]
    entity[ent.name] = Object.fromEntries(ids.map((id) => [id, { ...record, id }]))
    if (0 < Object.keys(held).length) {
      binary[ent.name] = Object.fromEntries(ids.map((id) => [id, held]))
    }
  }
  return resumes && 0 < Object.keys(binary).length ?
    { entity, binary, net: { body: { cut: { after: 8, times: attempts(model) } } } } : { entity, binary }
}


export {
  fileLang,
  fileSeed,
}
