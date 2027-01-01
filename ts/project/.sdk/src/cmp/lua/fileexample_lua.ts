import {
  fileExampleText, entitySlots, slotMedia, fileCallItems, slotMatchItems, slotArgsItems, sessionMatchItems,
  litString, canonScalarKey, fileExampleVarName, entityClassName, entityCollection, entityDataIdField,
  fileMethods, entitySession, fact, optionPath, slotsInSession,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT, getModelPath } from '@voxgig/apidef'

import { LANG, luaKey } from './Language_lua'
import { luaObject, quickOptions } from './utility_lua'


// The names the file examples declare or call beside the entity's own variable.
const LOCALS = ['assert', 'client', 'content', 'err', 'error', 'handle', 'head', 'info', 'print',
  'resumed', 'sdk', 'source', 'token']

// What the create of an upload session calls the size of the whole file.
const FILE_SIZE = /^(?:(?:file|total|content)_)?(?:size|bytes|length)$/


type Item = { name: string, code: string, value: any }


// A field's example value, as the operation examples write it, and as data.
function luaValue(type: any, placeholder: string): { code: string, value: any } {
  const k = canonScalarKey(type)
  if ('NULL' === k) return { code: 'nil', value: null }
  if ('INTEGER' === k || 'NUMBER' === k) return { code: '1', value: 1 }
  if ('BOOLEAN' === k) return { code: 'true', value: true }
  if ('ARRAY' === k || 'OBJECT' === k) return { code: '{}', value: {} }
  return { code: litString(LANG, placeholder), value: placeholder }
}


// What a file example passes, each with its value.
function exampleItems(ent: any, items: any[]): Item[] {
  return items.map((it: any) => ({
    name: it.name,
    ...luaValue(it.type, fileExampleText(ent, it)),
  }))
}


function tableLiteral(items: Item[]): string {
  return 0 === items.length ? '{}' :
    '{ ' + items.map((it) => luaKey(it.name) + ' = ' + it.code).join(', ') + ' }'
}


function optionsTable(options: string[]): string {
  return '{ ' + options.join(', ') + ' }'
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins, links, sessions, parts } = fileMethods(model, target)
  const slots = entitySlots(ent, { links, sessions })
  const eVar = fileExampleVarName(ent.name, LANG, LOCALS)
  const cls = entityClassName(ent, entityCollection(model))
  const session = entitySession(ent, { parts })
  const sentCls = session && 'complete' in session && null != session.complete?.entity ?
    entityClassName({ name: session.complete.entity }, entityCollection(model)) : cls
  const handle = (slot: string) => eVar + ':binary(' + ('' === slot ? '' : litString(LANG, slot)) + ')'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'true']]
  const options = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = feature ? 'local client = sdk.new(' +
    luaObject(options, own.length < options.length ? '' : undefined) + ')\n' : ''
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const digest = plugins.includes('digest')
  const matched = (slot: any, way: 'read' | 'write') =>
    'local ' + eVar + ' = client:' + ent.Name + '()\n' +
    eVar + ':match_set(' + tableLiteral(exampleItems(ent, slotMatchItems(ent, slot, way))) + ')\n\n'
  // What the operation that answers with a slot's link takes besides the match.
  const args = (slot: any, way: 'read' | 'write') => {
    const items = exampleItems(ent, slotArgsItems(ent, slot, way))
    return 0 === items.length ? [] : ['args = ' + tableLiteral(items)]
  }

  const reader = slots.find((s: any) => shows(s, 'read'))
  const writer = slots.find((s: any) => shows(s, 'write'))

  const read = null == reader ? undefined : opened + matched(reader, 'read') +
    (feature ?
      'local handle = ' + handle(reader.name) + '\n' +
      'local head = assert(handle:bytes(' +
      optionsTable(['range = { start = 0, length = 4 }', ...args(reader, 'read')]) + '))\n' +
      'local info = handle:info()' :
      'local content = assert(' + handle(reader.name) + ':bytes())')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const putOptions = null == writer ? [] : null == writer.write ? args(writer, 'write') :
    feature && digest ? ['digest = "sha-256"'] : []
  const write = null == writer ? undefined : opened + matched(writer, 'write') +
    'local source = client.binary.bytes("\\1\\2\\3\\4"' +
    (null == writeType || writeType.includes('*') ? '' : ', { type = ' + litString(LANG, writeType) + ' }') + ')\n' +
    'assert(' + handle(writer.name) + ':put(source' +
    (0 === putOptions.length ? '' : ', ' + optionsTable(putOptions)) + '))'

  // An upload in a session goes on by its token where it fails, but never after the
  // bytes of another. A slot with no other write shows it best.
  const opens = slotsInSession(slots)
  const uploads = opens.filter((s: any) => shows(s, 'write'))
  const uploader = uploads.find((s: any) => null == s.write) ?? uploads[0]
  const given = null == uploader ? [] : args(uploader, 'write')
  const upload = null == uploader ? undefined : opened + matched(uploader, 'write') +
    (null == uploader.write ? '' : '-- Content above ' + uploader.max + ' bytes goes in an upload session.\n') +
    'local content = client.binary.bytes("\\1\\2\\3\\4")\n' +
    'local handle = ' + handle(uploader.name) + '\n' +
    'local _, err = handle:put(content' + (0 === given.length ? '' : ', ' + optionsTable(given)) + ')\n' +
    'if err ~= nil then\n' +
    '  local token = handle:token()\n' +
    '  if token == nil then\n' +
    '    error(err)\n' +
    '  end\n' +
    '  -- Bytes of an earlier upload are in the session.\n' +
    '  if err.code == "binary_session_conflict" then\n' +
    '    assert(client.binary.abort(token))\n' +
    '    error(err)\n' +
    '  end\n' +
    '  assert(handle:put(content, { resume = token }))\n' +
    'end'

  const file = litString(LANG, ent.name + '.bin')
  const resume = null == reader ? undefined : opened + matched(reader, 'read') +
    'local handle = ' + handle(reader.name) + '\n' +
    'local _, err = handle:save(' + file + ', ' +
    optionsTable(['keepPartial = true', ...args(reader, 'read')]) + ')\n' +
    'if err ~= nil then\n' +
    '  if err.resume == nil then\n' +
    '    error(err)\n' +
    '  end\n' +
    '  assert(handle:save(' + file + ', ' +
    optionsTable(['resume = err.resume', ...args(reader, 'read')]) + '))\n' +
    'end'

  const returns = cls + ', err'

  return {
    fence: 'lua',
    data: '`data_get()`',
    handle,
    control: 'The control, `ctrl`, takes the caller\'s `signal`: a function answering `true` ' +
      'once the call is cancelled' + (feature ?
        '; and a `progress` function, called with `{ slot, direction, count, total, attempt, ' +
        'restarted }` at most every 100 ms and once at the end.' : '.'),
    read,
    write: null == uploader?.write && uploader === writer ? upload : write,
    far: '`client.binary.link(url)`',
    farOptions: 'A second argument takes `method`, an upload\'s own (`PUT` when absent), `headers`, ' +
      'the file\'s media `type`, its `digest`, which a download verifies, and `expires`, the time ' +
      'when the link ends.',
    upload: !sessions?.length ? undefined : {
      resume: '`resume`',
      abort: '`client.binary.abort(token)`',
      far: '`session`',
      example: upload,
    },
    resumeOption: { keep: '`keepPartial = true`', resume: '`resume`', error: '`err.resume`' },
    resume,
    session: sessionMethods(cls, session, sentCls),
    sessionExample: sessionExample(model, ent, eVar, opened, parts),
    methods: {
      bytes: {
        name: '`bytes()`',
        sig: 'bytes(opts?, ctrl?)',
        returns: 'string, err',
        desc: feature ?
          'The content as a string of bytes, whole or one `range` (`{ start, length }` or ' +
          '`{ last }`)' + within + '. Options: `range`, `acceptWhole`, `ifMatch`.' :
          'The whole content as a string of bytes' + within + '.',
      },
      put: {
        name: '`put()`',
        sig: 'put(source, opts?, ctrl?)',
        returns,
        desc: 'Sends a source as the content, and returns the entity.' + (feature ?
          ' Options: `ifMatch`, `ifNoneMatch`' + (digest ?
            ', and `digest` (`"sha-256"` or `"sha-512"`)' + (slots.some((s: any) => null != s.link?.write) ?
              ', which an upload by a link refuses.' : '.') : '.') : '') + (0 === opens.length ? '' :
          ' An upload session also takes `resume` (a token of `token()`), `chunk` (the most bytes of ' +
          'one append) and `size` (for a source that does not know its own).'),
      },
      info: {
        name: '`info()`',
        sig: 'info()',
        returns: 'table | nil',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, ' +
          '`name`, `size`, `type`, `etag`, `digest` and `range`, each where it said it.' +
          (0 === opens.length ? '' : ' Where the last answer of an upload session was JSON, `answer` ' +
            'holds it as it came.'),
      },
      stream: {
        name: '`stream()`',
        sig: 'stream(opts?, ctrl?)',
        returns: 'table, err',
        desc: 'The content as it arrives, one chunk in memory: a reader whose `read()` answers ' +
          'the next chunk and `nil` at the end, with `info()` and `cancel()`. The operation ' +
          'completes at the headers; the last read verifies the length and the digest. ' +
          'Options as `bytes()`.',
      },
      open: {
        name: '`open()`',
        sig: 'open(opts?, ctrl?)',
        returns: 'table, err',
        desc: 'The same reader as `stream()`.',
      },
      pipe: {
        name: '`pipe()`',
        sig: 'pipe(sink, opts?, ctrl?)',
        returns,
        desc: 'Copies the content into a file handle, which stays the caller\'s to close, or a ' +
          'function given each chunk.',
      },
      save: {
        name: '`save()`',
        sig: 'save(path, opts?, ctrl?)',
        returns,
        desc: 'Writes the content to a partial file beside `path`, renamed into place when ' +
          'whole. An existing file is kept unless `overwrite = true`.',
      },
      saveInto: {
        name: '`saveInto()`',
        sig: 'saveInto(dir, opts?, ctrl?)',
        returns,
        desc: 'As `save()`, into `dir` under the server\'s file name made safe, else the ' +
          '`name` option.',
      },
      token: {
        name: '`token()`',
        sig: 'token()',
        returns: 'table | nil',
        desc: 0 === opens.length ? 'The resume token of this slot\'s last download kept partial, ' +
          'as plain data, if any.' : 'The resume token that this slot kept last, as plain data: of an ' +
          'upload session, while an upload runs and after one that failed' +
          (plugins.includes('resume') ? ', or of a download kept partial.' : '.'),
      },
      link: {
        name: '`link()`',
        sig: 'link(way, opts?, ctrl?)',
        returns: 'table, err',
        desc: 'The link to read or to write the slot by, as `way` says (`"read"` or `"write"`), for a ' +
          'program that moves the bytes itself: its `url`, `method` and `headers`, and in ' +
          '`expires` an ISO time, where the API states one. A form that takes the file has ' +
          '`fields`, and in `file` the name of the part that holds it. ' +
          (0 === opens.length ? '' : 'Where the link opens an upload session, `session` names its ' +
            'protocol and there is no `method`. ') + 'Where an operation ends the upload, ' +
          '`complete` holds what it takes. No byte moves, and the link is a secret. Option: `args`.',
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
      sig: 'send(source, opts?, ctrl?)',
      returns: sentCls + ', err',
      desc: (!inParts ? 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and returns the entity.' :
        'Sends a source in parts, ' + (null == complete ? 'and returns the entity.' :
          'completes the upload, and returns ' + (null == complete.entity ?
            'the entity, which then holds what the completion answered.' :
            'the `' + complete.accessor + '` that the completion answered.'))) +
        ' The control takes the handle\'s `signal` and `progress`' +
        (inParts ? ', which is told the number of the `part` in flight as well.' : '.'),
    },
    token: {
      name: '`token()`',
      sig: 'token()',
      returns: 'table, err',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and ' + (inParts ? 'what the upload needs of the parts sent.' :
        'the session URL where the server gave one.') + ' It is a capability, registered as a secret.',
    },
    resume: {
      name: '`resume()`',
      sig: 'resume(token)',
      returns: cls + ', err',
      desc: 'A new instance of the entity, ready to `send()` from the token\'s offset. A token ' +
        'for another entity or dialect, or a malformed one, fails with `binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token. One in
// parts shows the key of its answer, which can be a record of another entity.
function sessionExample(model: any, ent: any, eVar: string, opened: string, parts: any): string | undefined {
  const session = entitySession(ent, { parts })
  if (null == session || null == ent.op?.create) {
    return undefined
  }
  const items = exampleItems(ent, fileCallItems(ent, 'create'))
    .map((it) => '1' === it.code && FILE_SIZE.test(it.name) ? { ...it, code: '4', value: 4 } : it)
  const held = exampleItems(ent, sessionMatchItems(ent, { parts }))
  const inParts = 'part' in session
  const answers = inParts ? session.complete?.entity : undefined
  const idField = inParts ? entityDataIdField(null == answers ? ent : entityCollection(model)[answers]) : null
  const shown = null != idField
  const key = null == idField ? '' : luaKey(idField)
  const done = fileExampleVarName(answers ?? 'done', LANG, [...LOCALS, eVar])
  return opened +
    'local content = client.binary.bytes("\\1\\2\\3\\4")\n' +
    'local ' + eVar + ' = assert(client:' + ent.Name + '():create(' + tableLiteral(items) + '))\n' +
    (0 === held.length ? '' : eVar + ':match_set(' + tableLiteral(held) + ')\n') + '\n' +
    'local ' + (shown ? done : '_') + ', err = ' + eVar + ':send(content)\n' +
    'if err ~= nil then\n' +
    '  local token = assert(' + eVar + ':token())\n' +
    '  local resumed = assert(client:' + ent.Name + '():resume(token))\n' +
    '  ' + (shown ? done + ' = ' : '') + 'assert(resumed:send(content))\n' +
    'end' + (shown ? '\nprint(' + done + ':data_get()' + (key.startsWith('[') ? key : '.' + key) + ')' : '')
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


// A value as a one-line Lua literal of the types the seed holds.
function luaLiteral(value: any): string {
  if (null == value) return 'nil'
  if (Array.isArray(value)) return '{ ' + value.map(luaLiteral).join(', ') + ' }'
  if ('object' === typeof value) {
    return '{ ' + Object.keys(value)
      .map((k) => '[' + JSON.stringify(k) + '] = ' + luaLiteral(value[k])).join(', ') + ' }'
  }
  return JSON.stringify(value)
}


export {
  fileLang,
  fileSeed,
  luaLiteral,
}
