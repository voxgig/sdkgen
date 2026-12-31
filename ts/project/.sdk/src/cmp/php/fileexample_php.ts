import {
  fileExampleText, entitySlots, slotMedia, fileCallItems, slotMatchItems, sessionMatchItems, litString,
  canonScalarKey, fileExampleVarName, entityClassName, entityCollection, fileMethods, entitySession,
  fact, optionPath, sendsData,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT, getModelPath } from '@voxgig/apidef'

import { phpOptionArray, quickOptions } from './utility_php'
import { LANG, phpEntityAccessor } from './Language_php'


// The names the file examples declare beside the entity's own variable.
const LOCALS = ['client', 'content', 'err', 'handle', 'head', 'info', 'token']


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


const FOUR_BYTES = '"\\x01\\x02\\x03\\x04"'

const FILE = '$client->binary()->bytes(' + FOUR_BYTES + ', ["name" => "example.bin"])'


// What a file example passes, each with its value.
function exampleItems(ent: any, items: any[]): Item[] {
  return items.map((it: any) => ({
    name: it.name,
    ...(null == it.file ? phpValue(it.type, fileExampleText(ent, it)) :
      { code: 'list' === it.file ? '[' + FILE + ']' : FILE, value: undefined }),
  }))
}


function arrayLiteral(items: Item[]): string {
  return '[' + items.map((it) => litString(LANG, it.name) + ' => ' + it.code).join(', ') + ']'
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const slots = entitySlots(ent)
  const eVar = '$' + fileExampleVarName(ent.name, LANG, LOCALS)
  const accessor = '$client->' + phpEntityAccessor(ent.Name) + '()'
  const cls = entityClassName(ent, entityCollection(model), true)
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

  const reader = slots.find((s: any) => null != s.read && !sendsData(s))
  const maker = slots.find(sendsData)
  const writer = slots.find((s: any) => null != s.write)

  const read = null == reader ? undefined : opened + matched(reader, 'read') +
    (feature ?
      '$handle = ' + handle(reader.name) + ';\n' +
      '$head = $handle->bytes(["range" => ["start" => 0, "length" => 4]]);\n' +
      '$info = $handle->info();' :
      '$content = ' + handle(reader.name) + '->bytes();')

  const made = null == maker ? undefined : opened + matched(maker, 'read') +
    '$content = ' + handle(maker.name) + '->bytes();'

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : opened + matched(writer, 'write') +
    handle(writer.name) + '->put($client->binary()->bytes(' + FOUR_BYTES +
    (null == writeType ? '' : ', ["type" => ' + litString(LANG, writeType) + ']') + ')' +
    (feature && digest ? ', ["digest" => "sha-256"]' : '') + ');'

  const file = litString(LANG, ent.name + '.bin')
  const resume = null == reader ? undefined : opened + matched(reader, 'read') +
    '$handle = ' + handle(reader.name) + ';\n' +
    'try {\n' +
    '    $handle->save(' + file + ', ["keepPartial" => true]);\n' +
    '} catch (' + err + ' $err) {\n' +
    '    if (null === $err->resume) {\n' +
    '        throw $err;\n' +
    '    }\n' +
    '    $handle->save(' + file + ', ["resume" => $err->resume]);\n' +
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
    made,
    write,
    resumeOption: { keep: '`"keepPartial" => true`', resume: '`"resume"`', error: '`$err->resume`' },
    resume,
    session: sessionMethods(cls),
    sessionExample: sessionExample(model, ent, eVar, accessor, opened),
    methods: {
      bytes: {
        name: '`bytes()`',
        sig: 'bytes(?array $opts = null, ?array $ctrl = null)',
        returns: 'string',
        desc: feature && (null != reader || null == maker) ?
          'The content as a binary `string`, whole or one `"range"` (`["start", "length"]` or ' +
          '`["last"]`)' + within + '. Options: `"range"`, `"acceptWhole"`, `"ifMatch"`.' :
          'The whole content as a binary `string`' + within + '.' + (feature ? ' Option: `"ifMatch"`.' : ''),
      },
      put: {
        name: '`put()`',
        sig: 'put(mixed $source, ?array $opts = null, ?array $ctrl = null)',
        returns: cls,
        desc: 'Sends a source as the content, and returns the entity.' + (feature ?
          ' Options: `"ifMatch"`, `"ifNoneMatch"`' + (digest ?
            ', and `"digest"` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`info()`',
        sig: 'info()',
        returns: '?array',
        desc: 'What the server said of this slot\'s last completed transfer: `"status"`, ' +
          '`"name"`, `"size"`, `"type"`, `"etag"`, `"digest"` and `"range"`, each where it said it.',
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
      sig: 'send(mixed $source, ?array $opts = null, ?array $ctrl = null)',
      returns: cls,
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and returns the entity. The control takes the ' +
        'handle\'s `"signal"` and `"progress"`.',
    },
    token: {
      name: '`token()`',
      sig: 'token()',
      returns: 'array',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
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


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(model: any, ent: any, eVar: string, accessor: string,
  opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const items = exampleItems(ent, fileCallItems(ent, 'create'))
    .map((it) => 'size' === it.name ? { ...it, code: '4', value: 4 } : it)
  const held = exampleItems(ent, sessionMatchItems(ent))
  return opened +
    '$content = $client->binary()->bytes("\\x01\\x02\\x03\\x04");\n' +
    eVar + ' = ' + accessor + '->create(' + arrayLiteral(items) + ');\n' +
    (0 === held.length ? '' : eVar + '->match_set(' + arrayLiteral(held) + ');\n') + '\n' +
    'try {\n' +
    '    ' + eVar + '->send($content);\n' +
    '} catch (' + model.const.Name + 'Error $err) {\n' +
    '    $token = ' + eVar + '->token();\n' +
    '    ' + accessor + '->resume($token)->send($content);\n' +
    '}'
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
