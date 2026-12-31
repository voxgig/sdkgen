import {
  fileExampleText, entitySlots, slotMedia, fileCallItems, slotMatchItems, sessionMatchItems, litString,
  canonScalarKey, fileExampleVarName, entityClassName, entityCollection, fileMethods, entitySession,
  fact, optionPath, sendsData,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT, getModelPath } from '@voxgig/apidef'

import { pyObject, quickOptions } from './utility_py'

import { LANG, pyAccessor } from './Language_py'


type Item = { name: string, code: string, value: any }


// The names the file examples declare or call, which the entity's variable must not take.
const LOCALS = ['client', 'content', 'err', 'getattr', 'handle', 'head', 'info', 'token']


// A field's example value, as the operation examples write it, and as data.
function pyValue(type: any, placeholder: string): { code: string, value: any } {
  const k = canonScalarKey(type)
  if ('NULL' === k) return { code: 'None', value: null }
  if ('INTEGER' === k || 'NUMBER' === k) return { code: '1', value: 1 }
  if ('BOOLEAN' === k) return { code: 'True', value: true }
  if ('ARRAY' === k) return { code: '[]', value: [] }
  if ('OBJECT' === k) return { code: '{}', value: {} }
  return { code: litString(LANG, placeholder), value: placeholder }
}


const FOUR_BYTES = 'b"\\x01\\x02\\x03\\x04"'

const FILE = 'client.binary.bytes(' + FOUR_BYTES + ', {"name": "example.bin"})'


// What a file example passes, each with its value.
function exampleItems(ent: any, items: any[]): Item[] {
  return items.map((it: any) => ({
    name: it.name,
    ...(null == it.file ? pyValue(it.type, fileExampleText(ent, it)) :
      { code: 'list' === it.file ? '[' + FILE + ']' : FILE, value: undefined }),
  }))
}


function dictLiteral(items: Item[]): string {
  return '{' + items.map((it) => litString(LANG, it.name) + ': ' + it.code).join(', ') + '}'
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const slots = entitySlots(ent)
  const eVar = fileExampleVarName(ent.name, LANG, LOCALS)
  const cls = entityClassName(ent, entityCollection(model))
  const handle = (slot: string) => eVar + '.binary(' + ('' === slot ? '' : litString(LANG, slot)) + ')'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'True']]
  const options = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = feature ? (showKey ? 'import os\n\n' : '') + 'client = ' + model.const.Name + 'SDK(' +
    pyObject(options, own.length < options.length ? '' : undefined) + ')\n' : ''
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const digest = plugins.includes('digest')
  const matched = (slot: any, way: 'read' | 'write') =>
    eVar + ' = client.' + pyAccessor(ent.Name) + '()\n' +
    eVar + '.match_set(' + dictLiteral(exampleItems(ent, slotMatchItems(ent, slot, way))) + ')\n\n'

  const reader = slots.find((s: any) => null != s.read && !sendsData(s))
  const maker = slots.find(sendsData)
  const writer = slots.find((s: any) => null != s.write)

  const read = null == reader ? undefined : opened + matched(reader, 'read') +
    (feature ?
      'handle = ' + handle(reader.name) + '\n' +
      'head = handle.bytes({"range": {"start": 0, "length": 4}})\n' +
      'info = handle.info()' :
      'content = ' + handle(reader.name) + '.bytes()')

  const made = null == maker ? undefined : opened + matched(maker, 'read') +
    'content = ' + handle(maker.name) + '.bytes()'

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : opened + matched(writer, 'write') +
    handle(writer.name) + '.put(client.binary.bytes(' + FOUR_BYTES +
    (null == writeType ? '' : ', {"type": ' + litString(LANG, writeType) + '}') + ')' +
    (feature && digest ? ', {"digest": "sha-256"}' : '') + ')'

  const resume = null == reader ? undefined : opened + matched(reader, 'read') +
    'handle = ' + handle(reader.name) + '\n' +
    'try:\n' +
    '    handle.save(' + litString(LANG, ent.name + '.bin') + ', {"keepPartial": True})\n' +
    'except Exception as err:\n' +
    '    token = getattr(err, "resume", None)\n' +
    '    if token is None:\n' +
    '        raise\n' +
    '    handle.save(' + litString(LANG, ent.name + '.bin') + ', {"resume": token})'

  return {
    fence: 'python',
    data: '`data_get()`',
    handle,
    control: 'The control, `ctrl`, takes the caller\'s `"signal"`: a `threading.Event`, or any ' +
      'object with `is_set()`, set once the call is cancelled' + (feature ?
        '; and a `"progress"` callable, called with `{"slot", "direction", "count", "total", ' +
        '"attempt", "restarted"}` at most every 100 ms and once at the end.' : '.'),
    read,
    made,
    write,
    resumeOption: { keep: '`{"keepPartial": True}`', resume: '`"resume"`', error: '`err.resume`' },
    resume,
    session: sessionMethods(cls),
    sessionExample: sessionExample(ent, eVar, opened),
    methods: {
      bytes: {
        name: '`bytes()`',
        sig: 'bytes(opts=None, ctrl=None)',
        returns: 'bytes',
        desc: feature && (null != reader || null == maker) ?
          'The content, whole or one `"range"` (`{"start", "length"}` or `{"last"}`)' + within +
          '. Options: `"range"`, `"acceptWhole"`, `"ifMatch"`.' :
          'The whole content' + within + '.' + (feature ? ' Option: `"ifMatch"`.' : ''),
      },
      put: {
        name: '`put()`',
        sig: 'put(source, opts=None, ctrl=None)',
        returns: cls,
        desc: 'Sends a source as the content, and returns the entity.' + (feature ?
          ' Options: `"ifMatch"`, `"ifNoneMatch"`' + (digest ?
            ', and `"digest"` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`info()`',
        sig: 'info()',
        returns: 'dict | None',
        desc: 'What the server said of this slot\'s last completed transfer: `"status"`, ' +
          '`"name"`, `"size"`, `"type"`, `"etag"`, `"digest"` and `"range"`, each where it said it.',
      },
      stream: {
        name: '`stream()`',
        sig: 'stream(opts=None, ctrl=None)',
        returns: 'Iterable[bytes]',
        desc: 'The content as it arrives, one chunk in memory, for a `for` loop or `read()`, ' +
          'with `info` and `cancel()`. The operation completes at the headers; the last read ' +
          'verifies the length and the digest. Options as `bytes()`.',
      },
      open: {
        name: '`open()`',
        sig: 'open(opts=None, ctrl=None)',
        returns: 'Iterable[bytes]',
        desc: 'The same reader as `stream()`, to use in a `with` block, which closes it.',
      },
      pipe: {
        name: '`pipe()`',
        sig: 'pipe(sink, opts=None, ctrl=None)',
        returns: cls,
        desc: 'Copies the content into an object with `write()`, which stays the caller\'s to ' +
          'close, or a callable given each chunk.',
      },
      save: {
        name: '`save()`',
        sig: 'save(path, opts=None, ctrl=None)',
        returns: cls,
        desc: 'Writes the content to a temporary file beside `path`, moved into place when ' +
          'whole. An existing file is kept unless `{"overwrite": True}`.',
      },
      saveInto: {
        name: '`save_into()`',
        sig: 'save_into(directory, opts=None, ctrl=None)',
        returns: cls,
        desc: 'As `save()`, into `directory` under the server\'s file name made safe, else the ' +
          '`"name"` option.',
      },
      token: {
        name: '`token()`',
        sig: 'token()',
        returns: 'dict | None',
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
      sig: 'send(source, opts=None, ctrl=None)',
      returns: cls,
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and returns the entity. The control takes the ' +
        'handle\'s `"signal"` and `"progress"`.',
    },
    token: {
      name: '`token()`',
      sig: 'token()',
      returns: 'dict',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
    },
    resume: {
      name: '`resume()`',
      sig: 'resume(token)',
      returns: cls,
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
  const items = exampleItems(ent, fileCallItems(ent, 'create'))
    .map((it) => 'size' === it.name ? { ...it, code: '4', value: 4 } : it)
  const held = exampleItems(ent, sessionMatchItems(ent))
  return opened +
    'content = client.binary.bytes(' + FOUR_BYTES + ')\n' +
    eVar + ' = client.' + pyAccessor(ent.Name) + '().create(' + dictLiteral(items) + ')\n' +
    (0 === held.length ? '' : eVar + '.match_set(' + dictLiteral(held) + ')\n') + '\n' +
    'try:\n' +
    '    ' + eVar + '.send(content)\n' +
    'except Exception:\n' +
    '    token = ' + eVar + '.token()\n' +
    '    client.' + pyAccessor(ent.Name) + '().resume(token).send(content)'
}


// The attempts one save makes, the first included.
function attempts(model: any): number {
  const n = getModelPath(model, `main.${KIT}.feature.binary.config.options.attempts`, { required: false })
  return Number.isSafeInteger(n) && 0 < n ? n : 5
}


// What the examples read, for the test that runs them: each entity with a slot gets a record
// under every value they pass, whichever of them is its id, and each slot holds content of the
// media type it answers. Where a download resumes, the mock cuts the first save's every attempt
// short, so its example has a token to resume from. A file that no load answers does not
// resume, and is shorter than the cut.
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
      const given = (['write', 'read'] as const)
        .flatMap((way) => null == s[way] ? [] : slotMatchItems(ent, s, way))
        .filter((it: any) => null == it.file)
      exampleItems(ent, given).forEach((it) => { record[it.name] = it.value })
      held['' === s.name ? '$body' : s.name] = {
        data: sendsData(s) ? content.slice(0, 7) : content,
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
