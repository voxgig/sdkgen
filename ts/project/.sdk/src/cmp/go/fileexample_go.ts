import {
  fileExampleText, entitySlots, slotMedia, fileCallItems, slotMatchItems, sessionMatchItems, litString,
  entityClassName, entityCollection, fileMethods, entitySession, fileExampleVarName, camelify,
  fact, optionPath, sendsData,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT, getModelPath } from '@voxgig/apidef'

import { exampleLiteral, goObject, quickOptions } from './utility_go'

import { LANG, goModule, goAccessor } from './Language_go'


// The names the file examples declare or call, which the entity's variable must not take.
const LOCALS = ['any', 'byte', 'client', 'content', 'context', 'created', 'entity', 'err', 'errors',
  'failed', 'fmt', 'handle', 'head', 'info', 'len', 'nil', 'panic', 'resumed', 'sdk', 'source', 'string',
  'token', 'true']


type Item = { name: string, code: string, value: any }


// A literal exampleLiteral writes, as data.
function goValue(code: string): any {
  if ('nil' === code) return null
  if ('[]any{}' === code) return []
  if ('map[string]any{}' === code) return {}
  return JSON.parse(code)
}


const FILE = 'client.Binary.Bytes([]byte{1, 2, 3, 4}, map[string]any{"name": "example.bin"})'


// What a file example passes, each with the literal the example writes for it.
function exampleItems(ent: any, items: any[]): Item[] {
  return items.map((it: any) => {
    if (null != it.file) {
      return { name: it.name, code: 'list' === it.file ? '[]any{' + FILE + '}' : FILE, value: undefined }
    }
    const code = exampleLiteral(it.type, fileExampleText(ent, it))
    return { name: it.name, code, value: goValue(code) }
  })
}


function mapLiteral(items: Item[]): string {
  return 'map[string]any{' + items.map((it) => litString(LANG, it.name) + ': ' + it.code).join(', ') + '}'
}


const CHECK = 'if err != nil {\n    panic(err)\n}\n'


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const Name = model.const.Name
  const slots = entitySlots(ent)
  const camel = camelify(ent.name)
  const eVar = fileExampleVarName(camel.charAt(0).toLowerCase() + camel.slice(1), LANG, LOCALS)
  const cls = entityClassName(ent, entityCollection(model))
  const handle = (slot: string) => eVar + '.Binary(' + ('' === slot ? '' : litString(LANG, slot)) + ')'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'true']]
  const options = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = feature ? 'client, err := sdk.New' + Name + 'SDK(' +
    goObject(options, '', '    ', 1) + ')\n' + CHECK : ''
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const matched = (slot: any, way: 'read' | 'write') =>
    eVar + ' := client.' + goAccessor(ent.Name) + '(nil).(*entity.' + cls + ')\n' +
    eVar + '.Match(' + mapLiteral(exampleItems(ent, slotMatchItems(ent, slot, way))) + ')\n\n'
  const gomodule = goModule(model, target.name)
  // An example's own standard packages, then the SDK's: go refuses one it does not use.
  const imports = (...std: string[]) => 'import (\n' +
    [...[...std, ...(feature && showKey ? ['os'] : [])].sort().map((name) => JSON.stringify(name)),
      ...(feature ? [`sdk "${gomodule}"`] : []),
      `"${gomodule}/entity"`].map((spec) => '    ' + spec + '\n').join('') + ')\n\n'
  const digest = plugins.includes('digest')
  const base = Name + 'EntityBase'

  const reader = slots.find((s: any) => null != s.read && !sendsData(s))
  const maker = slots.find(sendsData)
  const writer = slots.find((s: any) => null != s.write)

  const whole = (slot: string) =>
    'content, err := ' + handle(slot) + '.Bytes(context.Background(), nil, nil)\n' + CHECK +
    'fmt.Println(len(content))'

  const read = null == reader ? undefined : imports('context', 'fmt') + opened + matched(reader, 'read') +
    (feature ?
      'handle := ' + handle(reader.name) + '\n' +
      'head, err := handle.Bytes(context.Background(), map[string]any{\n' +
      '    "range": map[string]any{"start": 0, "length": 4},\n' +
      '}, nil)\n' + CHECK +
      'info, err := handle.Info()\n' + CHECK +
      'fmt.Println(len(head), info)' :
      whole(reader.name))

  const made = null == maker ? undefined : imports('context', 'fmt') + opened + matched(maker, 'read') +
    whole(maker.name)

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : imports('context') + opened + matched(writer, 'write') +
    'source := client.Binary.Bytes([]byte{1, 2, 3, 4}, ' +
    (null == writeType ? 'nil' : 'map[string]any{"type": ' + litString(LANG, writeType) + '}') + ')\n' +
    'if _, err := ' + handle(writer.name) + '.Put(context.Background(), source, ' +
    (feature && digest ? 'map[string]any{"digest": "sha-256"}' : 'nil') + ', nil); err != nil {\n' +
    '    panic(err)\n' +
    '}'

  const file = litString(LANG, ent.name + '.bin')
  const resume = null == reader ? undefined : imports('context', 'errors') + opened + matched(reader, 'read') +
    'handle := ' + handle(reader.name) + '\n' +
    'if _, err := handle.Save(context.Background(), ' + file +
    ', map[string]any{"keepPartial": true}, nil); err != nil {\n' +
    '    var failed *sdk.' + Name + 'Error\n' +
    '    if !errors.As(err, &failed) || nil == failed.Resume {\n' +
    '        panic(err)\n' +
    '    }\n' +
    '    if _, err := handle.Save(context.Background(), ' + file +
    ', map[string]any{"resume": failed.Resume}, nil); err != nil {\n' +
    '        panic(err)\n' +
    '    }\n' +
    '}'

  const returns = '(' + base + ', error)'
  const ctx = 'gctx context.Context, '

  return {
    fence: 'go',
    data: '`Data()`',
    handle,
    control: 'The `context.Context`, `gctx`, is the call\'s cancellation (`nil` for none)' + (feature ?
      '; the control, `ctrl`, takes a `"progress"` `func(map[string]any)`, called with ' +
      '`{ "slot", "direction", "count", "total", "attempt", "restarted" }` at most every 100 ms ' +
      'and once at the end.' : '.'),
    read,
    made,
    write,
    resumeOption: {
      keep: '`"keepPartial": true`',
      resume: '`"resume"`',
      error: 'the `Resume` field of the `*' + Name + 'Error`',
    },
    resume,
    session: sessionMethods(cls),
    sessionExample: sessionExample(model, ent, eVar, cls, imports('context') + opened),
    methods: {
      bytes: {
        name: '`Bytes()`',
        sig: 'Bytes(' + ctx + 'opts, ctrl map[string]any)',
        returns: '([]byte, error)',
        desc: feature && (null != reader || null == maker) ?
          'The content, whole or one `"range"` (`{ "start", "length" }` or `{ "last" }`)' + within +
          '. Options: `"range"`, `"acceptWhole"`, `"ifMatch"`.' :
          'The whole content' + within + '.' + (feature ? ' Option: `"ifMatch"`.' : ''),
      },
      put: {
        name: '`Put()`',
        sig: 'Put(' + ctx + 'source any, opts, ctrl map[string]any)',
        returns,
        desc: 'Sends a source as the content, and returns the entity.' + (feature ?
          ' Options: `"ifMatch"`, `"ifNoneMatch"`' + (digest ?
            ', and `"digest"` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`Info()`',
        sig: 'Info()',
        returns: '(map[string]any, error)',
        desc: 'What the server said of this slot\'s last completed transfer: `"status"`, ' +
          '`"name"`, `"size"`, `"type"`, `"etag"`, `"digest"` and `"range"`, each where it said it.',
      },
      stream: {
        name: '`Stream()`',
        sig: 'Stream(' + ctx + 'opts, ctrl map[string]any)',
        returns: '(core.BinaryReader, error)',
        desc: 'The content as it arrives, one chunk in memory: an `io.ReadCloser` with `Info()`, ' +
          'whose `Close()` cancels the download. The operation completes at the headers; the last ' +
          'read verifies the length and the digest. Options as `Bytes()`.',
      },
      open: {
        name: '`Open()`',
        sig: 'Open(' + ctx + 'opts, ctrl map[string]any)',
        returns: '(core.BinaryReader, error)',
        desc: 'The same reader as `Stream()`.',
      },
      pipe: {
        name: '`Pipe()`',
        sig: 'Pipe(' + ctx + 'sink any, opts, ctrl map[string]any)',
        returns,
        desc: 'Copies the content into an `io.Writer`, which stays the caller\'s to close, or a ' +
          '`func([]byte) error` given each chunk.',
      },
      save: {
        name: '`Save()`',
        sig: 'Save(' + ctx + 'path string, opts, ctrl map[string]any)',
        returns,
        desc: 'Writes the content to a temporary file beside `path`, moved into place when ' +
          'whole. An existing file is kept unless `"overwrite": true`.',
      },
      saveInto: {
        name: '`SaveInto()`',
        sig: 'SaveInto(' + ctx + 'dir string, opts, ctrl map[string]any)',
        returns,
        desc: 'As `Save()`, into `dir` under the server\'s file name made safe, else the ' +
          '`"name"` option.',
      },
      token: {
        name: '`Token()`',
        sig: 'Token()',
        returns: '(map[string]any, error)',
        desc: 'The resume token of this slot\'s last download kept partial, as plain data, ' +
          'if any.',
      },
    },
  }
}


function sessionMethods(cls: string): FileLang['session'] {
  return {
    send: {
      name: '`Send()`',
      sig: 'Send(gctx context.Context, source any, opts, ctrl map[string]any)',
      returns: '(*' + cls + ', error)',
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and returns the entity. The context and the control ' +
        'are the handle\'s: the cancellation, and `"progress"`.',
    },
    token: {
      name: '`Token()`',
      sig: 'Token()',
      returns: '(map[string]any, error)',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
    },
    resume: {
      name: '`Resume()`',
      sig: 'Resume(token any)',
      returns: '(*' + cls + ', error)',
      desc: 'A new instance of the entity, ready to `Send()` from the token\'s offset. A token ' +
        'for another entity or dialect, or a malformed one, fails with `binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(model: any, ent: any, eVar: string, cls: string,
  opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const items = exampleItems(ent, fileCallItems(ent, 'create'))
    .map((it) => 'size' === it.name ? { ...it, code: '4', value: 4 } : it)
  const held = exampleItems(ent, sessionMatchItems(ent))
  return opened +
    'content := client.Binary.Bytes([]byte{1, 2, 3, 4}, nil)\n' +
    'created, err := client.' + goAccessor(ent.Name) + '(nil).Create(' + mapLiteral(items) + ', nil)\n' + CHECK +
    eVar + ' := created.(*entity.' + cls + ')\n' +
    (0 === held.length ? '' : eVar + '.Match(' + mapLiteral(held) + ')\n') + '\n' +
    'if _, err := ' + eVar + '.Send(context.Background(), content, nil, nil); err != nil {\n' +
    '    token, err := ' + eVar + '.Token()\n' +
    '    if err != nil {\n' +
    '        panic(err)\n' +
    '    }\n' +
    '    resumed, err := client.' + goAccessor(ent.Name) + '(nil).(*entity.' + cls + ').Resume(token)\n' +
    '    if err != nil {\n' +
    '        panic(err)\n' +
    '    }\n' +
    '    if _, err := resumed.Send(context.Background(), content, nil, nil); err != nil {\n' +
    '        panic(err)\n' +
    '    }\n' +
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


// A value as a Go literal of the types the seed holds.
function goLiteral(value: any): string {
  if (null == value) return 'nil'
  if (Array.isArray(value)) return '[]any{' + value.map(goLiteral).join(', ') + '}'
  if ('object' === typeof value) {
    return 'map[string]any{' + Object.keys(value)
      .map((k) => JSON.stringify(k) + ': ' + goLiteral(value[k])).join(', ') + '}'
  }
  return JSON.stringify(value)
}


export {
  fileLang,
  fileSeed,
  goLiteral,
}
