import {
  entityIdField, entitySlots, slotMedia, matchExampleItems, requestExampleItems, litString,
  canonScalarKey, fileExampleVarName, entityClassName, entityCollection, fileMethods, entitySession,
  fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT, getModelPath } from '@voxgig/apidef'

import { LANG, luaKey } from './Language_lua'
import { luaObject, quickOptions } from './utility_lua'


// The names the file examples declare or call beside the entity's own variable.
const LOCALS = ['assert', 'client', 'content', 'err', 'error', 'handle', 'head', 'info', 'resumed',
  'sdk', 'source', 'token']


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
      ...luaValue(it.type, it.name === idF ? ent.name + '_id' : it.name),
    }))
}


function tableLiteral(items: Item[]): string {
  return 0 === items.length ? '{}' :
    '{ ' + items.map((it) => luaKey(it.name) + ' = ' + it.code).join(', ') + ' }'
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const slots = entitySlots(ent)
  const eVar = fileExampleVarName(ent.name, LANG, LOCALS)
  const cls = entityClassName(ent, entityCollection(model))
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
  const instance = 'local ' + eVar + ' = client:' + ent.Name + '()\n'
  const digest = plugins.includes('digest')

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)
  const matched = null == reader ? '' : opened + instance +
    eVar + ':match_set(' + tableLiteral(fileIdentity(ent, String(reader.read), 'read')) + ')\n\n'

  const read = null == reader ? undefined : matched +
    (feature ?
      'local handle = ' + handle(reader.name) + '\n' +
      'local head = assert(handle:bytes({ range = { start = 0, length = 4 } }))\n' +
      'local info = handle:info()' :
      'local content = assert(' + handle(reader.name) + ':bytes())')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : opened + instance +
    eVar + ':data_set(' + tableLiteral(fileIdentity(ent, String(writer.write), 'write')) + ')\n\n' +
    'local source = client.binary.bytes("\\1\\2\\3\\4"' +
    (null == writeType ? '' : ', { type = ' + litString(LANG, writeType) + ' }') + ')\n' +
    'assert(' + handle(writer.name) + ':put(source' +
    (feature && digest ? ', { digest = "sha-256" }' : '') + '))'

  const file = litString(LANG, ent.name + '.bin')
  const resume = null == reader ? undefined : matched +
    'local handle = ' + handle(reader.name) + '\n' +
    'local _, err = handle:save(' + file + ', { keepPartial = true })\n' +
    'if err ~= nil then\n' +
    '  if err.resume == nil then\n' +
    '    error(err)\n' +
    '  end\n' +
    '  assert(handle:save(' + file + ', { resume = err.resume }))\n' +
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
    write,
    resumeOption: { keep: '`keepPartial = true`', resume: '`resume`', error: '`err.resume`' },
    resume,
    session: sessionMethods(cls),
    sessionExample: sessionExample(ent, eVar, opened),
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
            ', and `digest` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`info()`',
        sig: 'info()',
        returns: 'table | nil',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, ' +
          '`name`, `size`, `type`, `etag`, `digest` and `range`, each where it said it.',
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
        desc: 'The resume token of this slot\'s last download kept partial, as plain data, ' +
          'if any.',
      },
    },
  }
}


function sessionMethods(cls: string): FileLang['session'] {
  return {
    send: {
      name: '`send()`',
      sig: 'send(source, opts?, ctrl?)',
      returns: cls + ', err',
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and returns the entity. The control takes the ' +
        'handle\'s `signal` and `progress`.',
    },
    token: {
      name: '`token()`',
      sig: 'token()',
      returns: 'table, err',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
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


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(ent: any, eVar: string, opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const items = fileIdentity(ent, 'create', 'call')
    .map((it) => 'size' === it.name ? { ...it, code: '#content', value: 4 } : it)
  return opened +
    'local content = "\\1\\2\\3\\4"\n' +
    'local ' + eVar + ' = assert(client:' + ent.Name + '():create(' + tableLiteral(items) + '))\n\n' +
    'local _, err = ' + eVar + ':send(client.binary.bytes(content))\n' +
    'if err ~= nil then\n' +
    '  local token = assert(' + eVar + ':token())\n' +
    '  local resumed = assert(client:' + ent.Name + '():resume(token))\n' +
    '  assert(resumed:send(client.binary.bytes(content)))\n' +
    'end'
}


// The attempts one save makes, the first included.
function attempts(model: any): number {
  const n = getModelPath(model, `main.${KIT}.feature.binary.config.options.attempts`, { required: false })
  return Number.isSafeInteger(n) && 0 < n ? n : 5
}


// What the examples read, for the test that runs them: each entity with a
// slot gets a record under every value they pass, whichever of them is its
// id, and each slot it reads holds content of the declared media type. Where
// a download resumes, the mock cuts the first save's every attempt short, so
// its example has a token to resume from.
function fileSeed(model: any, entities: any[], target: any): {
  entity: Record<string, any>, binary: Record<string, any>, net?: Record<string, any>
} {
  const entity: Record<string, any> = {}
  const binary: Record<string, any> = {}
  const { plugins } = fileMethods(model, target)
  const resumes = plugins.includes('fs') && plugins.includes('resume')
  const content = resumes ? 'Example file content, long enough to break and resume a download.' :
    'Example file content.'
  for (const ent of entities) {
    const slots = entitySlots(ent)
    if (0 === slots.length) {
      continue
    }
    const record: Record<string, any> = {}
    const held: Record<string, any> = {}
    for (const s of slots) {
      if (null != s.write) {
        fileIdentity(ent, s.write, 'write').forEach((it) => { record[it.name] = it.value })
      }
      if (null != s.read) {
        fileIdentity(ent, s.read, 'read').forEach((it) => { record[it.name] = it.value })
        held['' === s.name ? '$body' : s.name] = {
          data: content,
          type: slotMedia(ent, s).read || 'application/octet-stream',
        }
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
