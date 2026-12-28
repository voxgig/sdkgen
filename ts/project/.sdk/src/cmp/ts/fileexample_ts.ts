
import {
  each, entityIdField, entityMatchItems, entitySlots, slotMedia, matchExampleItems,
  requestExampleItems, fileExampleVarName, entityClassName, entityCollection, fileMethods,
  entitySession, fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT, getModelPath } from '@voxgig/apidef'

import { exampleValue, quickOptions } from './utility_ts'

import { LANG, jsKey, jsObject } from './Language_ts'


// The names the file examples declare beside the entity's own variable.
const LOCALS = ['client', 'content', 'err', 'handle', 'head', 'info', 'token']


type Item = { name: string, code: string, value: any }


// The record a file example addresses: what a slot's read is matched by, its
// write is sent with, or a call takes, each with the literal the example
// writes for it. A handle sends no header and no cookie from it.
function fileIdentity(ent: any, op: string, way: 'read' | 'write' | 'call'): Item[] {
  const idF = entityIdField(ent)
  const items = ('read' === way ? matchExampleItems(ent, op, idF) :
    requestExampleItems(ent, op).filter((it: any) => !it.optional || it.name === idF))
    .filter((it: any) => 'call' === way || null == it.wire)
  return items
    .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    .map((it: any) => {
      const code = exampleValue(ent, ent.op && ent.op[op], it.name, placeholder(ent, it.name))
      const value = /^'.*'$/.test(code) ? code.slice(1, -1) : JSON.parse(code)
      return { name: it.name, code, value }
    })
}


function placeholder(ent: any, name: string): string {
  return name === entityIdField(ent) ? ent.name + '_id' : name
}


// How a write's example addresses its record: by data() where the record declares every member
// as the route types it, else by match(), whose type holds the route's parameters too.
function writeAddress(ent: any, op: string): string {
  const items = fileIdentity(ent, op, 'write')
  const fields = each(ent.fields || {}).filter((f: any) => false !== f.a).map((f: any) => f.n)
  if (items.every((it) => fields.includes(it.name) &&
    it.code === exampleValue(ent, undefined, it.name, placeholder(ent, it.name)))) {
    return '.data(' + objectLiteral(items) + ')'
  }
  const held = entityMatchItems(ent).map((it) => it.name)
  return '.match(' + objectLiteral(items.filter((it) => held.includes(it.name))) + ')'
}


function objectLiteral(items: Item[]): string {
  return 0 === items.length ? '{}' :
    '{ ' + items.map((it) => jsKey(it.name) + ': ' + it.code).join(', ') + ' }'
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const slots = entitySlots(ent)
  const eVar = fileExampleVarName(ent.name, LANG, LOCALS)
  const cls = entityClassName(ent, entityCollection(model))
  const handle = (slot: string) => eVar + '.binary(' + ('' === slot ? '' : '\'' + slot + '\'') + ')'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'true']]
  const options = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = feature ? 'const client = new ' + model.Name + 'SDK(' +
    jsObject(options, own.length < options.length ? '' : undefined) + ')\n' : ''
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const digest = plugins.includes('digest')

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const read = null == reader ? undefined : opened +
    'const ' + eVar + ' = client.' + ent.Name + '()\n' +
    eVar + '.match(' + objectLiteral(fileIdentity(ent, String(reader.read), 'read')) + ')\n\n' +
    (feature ?
      'const handle = ' + handle(reader.name) + '\n' +
      'const head = await handle.bytes({ range: { start: 0, length: 4 } })\n' +
      'const info = handle.info()' :
      'const content = await ' + handle(reader.name) + '.bytes()')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : opened +
    'const ' + eVar + ' = client.' + ent.Name + '()\n' +
    eVar + writeAddress(ent, String(writer.write)) + '\n\n' +
    'await ' + handle(writer.name) + '.put(client.binary.bytes(new Uint8Array([1, 2, 3, 4])' +
    (null == writeType ? '' : ', { type: \'' + writeType + '\' }') + ')' +
    (feature && digest ? ', { digest: \'sha-256\' }' : '') + ')'

  const resume = null == reader ? undefined : opened +
    'const ' + eVar + ' = client.' + ent.Name + '()\n' +
    eVar + '.match(' + objectLiteral(fileIdentity(ent, String(reader.read), 'read')) + ')\n\n' +
    'const handle = ' + handle(reader.name) + '\n' +
    'try {\n' +
    '  await handle.save(\'' + ent.name + '.bin\', { keepPartial: true })\n' +
    '}\n' +
    'catch (err: any) {\n' +
    '  if (null == err.resume) throw err\n' +
    '  await handle.save(\'' + ent.name + '.bin\', { resume: err.resume })\n' +
    '}'

  const returns = 'Promise<' + cls + '>'

  return {
    fence: 'ts',
    data: '`data()`',
    handle,
    control: 'The control, `ctrl`, takes the caller\'s `signal`' + (feature ?
      ', and a `progress` callback called with `{ slot, direction, count, total, attempt, ' +
      'restarted }` at most every 100 ms and once at the end.' : '.'),
    read,
    write,
    resumeOption: { keep: '`keepPartial: true`', resume: '`resume`', error: '`err.resume`' },
    resume,
    session: sessionMethods(cls),
    sessionExample: sessionExample(ent, eVar, opened),
    methods: {
      bytes: {
        name: '`bytes()`',
        sig: 'bytes(opts?: object, ctrl?: object)',
        returns: 'Promise<Uint8Array>',
        desc: feature ?
          'The content, whole or one `range` (`{ start, length }` or `{ last }`)' + within +
          '. Options: `range`, `acceptWhole`, `ifMatch`.' :
          'The whole content' + within + '.',
      },
      put: {
        name: '`put()`',
        sig: 'put(source: any, opts?: object, ctrl?: object)',
        returns,
        desc: 'Sends a source as the content, and resolves to the entity.' + (feature ?
          ' Options: `ifMatch`, `ifNoneMatch`' + (digest ?
            ', and `digest` (`\'sha-256\'` or `\'sha-512\'`).' : '.') : ''),
      },
      info: {
        name: '`info()`',
        sig: 'info()',
        returns: 'object | undefined',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, ' +
          '`name`, `size`, `type`, `etag`, `digest` and `range`, each where it said it.',
      },
      stream: {
        name: '`stream()`',
        sig: 'stream(opts?: object, ctrl?: object)',
        returns: 'Promise<AsyncIterable<Uint8Array>>',
        desc: 'The content as it arrives, one chunk in memory, for `for await`, with ' +
          '`info` and `cancel()`. The operation completes at the headers; the last read ' +
          'verifies the length and the digest. Options as `bytes()`.',
      },
      open: {
        name: '`open()`',
        sig: 'open(opts?: object, ctrl?: object)',
        returns: 'Promise<AsyncIterable<Uint8Array>>',
        desc: 'The same reader as `stream()`.',
      },
      pipe: {
        name: '`pipe()`',
        sig: 'pipe(sink: any, opts?: object, ctrl?: object)',
        returns,
        desc: 'Copies the content into a `WritableStream` or a function called per chunk.',
      },
      save: {
        name: '`save()`',
        sig: 'save(path: string, opts?: object, ctrl?: object)',
        returns,
        desc: 'Writes the content to a temporary file beside `path`, moved into place when ' +
          'whole. An existing file is kept unless `overwrite: true`.',
      },
      saveInto: {
        name: '`saveInto()`',
        sig: 'saveInto(dir: string, opts?: object, ctrl?: object)',
        returns,
        desc: 'As `save()`, into `dir` under the server\'s file name made safe, else the ' +
          '`name` option.',
      },
      token: {
        name: '`token()`',
        sig: 'token()',
        returns: 'object | undefined',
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
      sig: 'send(source: any, opts?: object, ctrl?: object)',
      returns: 'Promise<' + cls + '>',
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and resolves to the entity. The control takes the ' +
        'handle\'s `signal` and `progress`.',
    },
    token: {
      name: '`token()`',
      sig: 'token()',
      returns: 'object',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
    },
    resume: {
      name: '`resume()`',
      sig: 'resume(token: object)',
      returns: cls,
      desc: 'A new instance of the entity, ready to `send()` from the token\'s offset. A ' +
        'token for another entity or dialect, or a malformed one, fails with ' +
        '`binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(ent: any, eVar: string, opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const items = fileIdentity(ent, 'create', 'call')
    .map((it) => 'size' === it.name ? { ...it, code: '4', value: 4 } : it)
  return opened +
    'const content = client.binary.bytes(new Uint8Array([1, 2, 3, 4]))\n' +
    'const ' + eVar + ' = await client.' + ent.Name + '().create(' + objectLiteral(items) + ')\n\n' +
    'try {\n' +
    '  await ' + eVar + '.send(content)\n' +
    '}\n' +
    'catch (err: any) {\n' +
    '  const token = ' + eVar + '.token()\n' +
    '  await client.' + ent.Name + '().resume(token).send(content)\n' +
    '}'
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


export {
  fileLang,
  fileSeed,
}
