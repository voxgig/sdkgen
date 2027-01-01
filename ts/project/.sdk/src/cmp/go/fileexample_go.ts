import {
  fileExampleText, entitySlots, slotMedia, fileCallItems, slotMatchItems, slotArgsItems, sessionMatchItems,
  litString, entityClassName, entityCollection, fileMethods, entitySession, fileExampleVarName, camelify,
  fact, optionPath, slotsInSession,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT, getModelPath } from '@voxgig/apidef'

import { exampleLiteral, goEntries, goObject, quickOptions } from './utility_go'

import { LANG, goModule, goAccessor } from './Language_go'


// The names the file examples declare or call, which the entity's variable must not take.
const LOCALS = ['any', 'byte', 'client', 'content', 'context', 'created', 'ended', 'entity', 'err', 'errors',
  'failed', 'fmt', 'handle', 'head', 'info', 'len', 'nil', 'panic', 'resumed', 'sdk', 'source', 'string',
  'token', 'true']

// What the create of an upload session calls the size of the whole file.
const FILE_SIZE = /^(?:(?:file|total|content)_)?(?:size|bytes|length)$/


type Item = { name: string, code: string, value: any }


function varName(name: string, ...taken: string[]): string {
  const camel = camelify(name)
  return fileExampleVarName(camel.charAt(0).toLowerCase() + camel.slice(1), LANG, [...LOCALS, ...taken])
}


// A literal exampleLiteral writes, as data.
function goValue(code: string): any {
  if ('nil' === code) return null
  if ('[]any{}' === code) return []
  if ('map[string]any{}' === code) return {}
  return JSON.parse(code)
}


// What a file example passes, each with the literal the example writes for it.
function exampleItems(ent: any, items: any[]): Item[] {
  return items.map((it: any) => {
    const code = exampleLiteral(it.type, fileExampleText(ent, it))
    return { name: it.name, code, value: goValue(code) }
  })
}


function mapLiteral(items: Item[]): string {
  return 'map[string]any{' + items.map((it) => litString(LANG, it.name) + ': ' + it.code).join(', ') + '}'
}


function optionsLiteral(options: [string, string][]): string {
  return 0 === options.length ? 'nil' :
    'map[string]any{' + options.map(([name, code]) => name + ': ' + code).join(', ') + '}'
}


const CHECK = 'if err != nil {\n    panic(err)\n}\n'


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins, links, sessions, parts } = fileMethods(model, target)
  const Name = model.const.Name
  const slots = entitySlots(ent, { links, sessions })
  const eVar = varName(ent.name)
  const cls = entityClassName(ent, entityCollection(model))
  const session = entitySession(ent, { parts })
  const sentCls = session && 'complete' in session && null != session.complete?.entity ?
    entityClassName({ name: session.complete.entity }, entityCollection(model)) : cls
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
  // What the operation that answers with a slot's link takes besides the match.
  const args = (slot: any, way: 'read' | 'write'): [string, string][] => {
    const items = exampleItems(ent, slotArgsItems(ent, slot, way))
    return 0 === items.length ? [] : [['"args"', mapLiteral(items)]]
  }

  const reader = slots.find((s: any) => shows(s, 'read'))
  const writer = slots.find((s: any) => shows(s, 'write'))

  const read = null == reader ? undefined : imports('context', 'fmt') + opened + matched(reader, 'read') +
    (feature ?
      'handle := ' + handle(reader.name) + '\n' +
      'head, err := handle.Bytes(context.Background(), map[string]any{\n' +
      goEntries([['"range"', 'map[string]any{"start": 0, "length": 4}'], ...args(reader, 'read')], '    ') +
      '}, nil)\n' + CHECK +
      'info, err := handle.Info()\n' + CHECK +
      'fmt.Println(len(head), info)' :
      'content, err := ' + handle(reader.name) + '.Bytes(context.Background(), nil, nil)\n' + CHECK +
      'fmt.Println(len(content))')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const putOptions: [string, string][] = null == writer ? [] : null == writer.write ? args(writer, 'write') :
    feature && digest ? [['"digest"', '"sha-256"']] : []
  const write = null == writer ? undefined : imports('context') + opened + matched(writer, 'write') +
    'source := client.Binary.Bytes([]byte{1, 2, 3, 4}, ' +
    (null == writeType || writeType.includes('*') ? 'nil' :
      'map[string]any{"type": ' + litString(LANG, writeType) + '}') + ')\n' +
    'if _, err := ' + handle(writer.name) + '.Put(context.Background(), source, ' +
    optionsLiteral(putOptions) + ', nil); err != nil {\n' +
    '    panic(err)\n' +
    '}'

  // An upload in a session goes on by its token where it fails, but never after the
  // bytes of another. A slot with no other write shows it best.
  const opens = slotsInSession(slots)
  const uploads = opens.filter((s: any) => shows(s, 'write'))
  const uploader = uploads.find((s: any) => null == s.write) ?? uploads[0]
  const given = null == uploader ? [] : args(uploader, 'write')
  const upload = null == uploader ? undefined : imports('context', 'errors') + opened + matched(uploader, 'write') +
    (null == uploader.write ? '' : '// Content above ' + uploader.max + ' bytes goes in an upload session.\n') +
    'content := client.Binary.Bytes([]byte{1, 2, 3, 4}, nil)\n' +
    'handle := ' + handle(uploader.name) + '\n' +
    'if _, err := handle.Put(context.Background(), content, ' + optionsLiteral(given) + ', nil); err != nil {\n' +
    '    token, _ := handle.Token()\n' +
    '    if nil == token {\n' +
    '        panic(err)\n' +
    '    }\n' +
    '    // Bytes of an earlier upload are in the session.\n' +
    '    var failed *sdk.' + Name + 'Error\n' +
    '    if errors.As(err, &failed) && "binary_session_conflict" == failed.Code {\n' +
    '        if ended := client.Binary.Abort(context.Background(), token, nil); ended != nil {\n' +
    '            panic(ended)\n' +
    '        }\n' +
    '        panic(err)\n' +
    '    }\n' +
    '    if _, err := handle.Put(context.Background(), content, map[string]any{"resume": token}, nil); err != nil {\n' +
    '        panic(err)\n' +
    '    }\n' +
    '}'

  const file = litString(LANG, ent.name + '.bin')
  const resume = null == reader ? undefined : imports('context', 'errors') + opened + matched(reader, 'read') +
    'handle := ' + handle(reader.name) + '\n' +
    'if _, err := handle.Save(context.Background(), ' + file + ', ' +
    optionsLiteral([['"keepPartial"', 'true'], ...args(reader, 'read')]) + ', nil); err != nil {\n' +
    '    var failed *sdk.' + Name + 'Error\n' +
    '    if !errors.As(err, &failed) || nil == failed.Resume {\n' +
    '        panic(err)\n' +
    '    }\n' +
    '    if _, err := handle.Save(context.Background(), ' + file + ', ' +
    optionsLiteral([['"resume"', 'failed.Resume'], ...args(reader, 'read')]) + ', nil); err != nil {\n' +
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
    write: null == uploader?.write && uploader === writer ? upload : write,
    far: '`client.Binary.Link(url, nil)`',
    farOptions: 'In place of the `nil` it takes `"method"`, an upload\'s own (`PUT` when absent), `"headers"`, ' +
      'the file\'s media `"type"`, its `"digest"`, which a download verifies, and `"expires"`, the time ' +
      'when the link ends.',
    upload: !sessions?.length ? undefined : {
      resume: '`"resume"`',
      abort: '`client.Binary.Abort(gctx, token, nil)`',
      far: '`"session"`',
      example: upload,
    },
    resumeOption: {
      keep: '`"keepPartial": true`',
      resume: '`"resume"`',
      error: 'the `Resume` field of the `*' + Name + 'Error`',
    },
    resume,
    session: sessionMethods(cls, session, sentCls),
    sessionExample: sessionExample(ent, eVar, cls,
      imports('context', ...('parts' === session?.dialect ? ['fmt'] : [])) + opened, parts),
    methods: {
      bytes: {
        name: '`Bytes()`',
        sig: 'Bytes(' + ctx + 'opts, ctrl map[string]any)',
        returns: '([]byte, error)',
        desc: feature ?
          'The content, whole or one `"range"` (`{ "start", "length" }` or `{ "last" }`)' + within +
          '. Options: `"range"`, `"acceptWhole"`, `"ifMatch"`.' :
          'The whole content' + within + '.',
      },
      put: {
        name: '`Put()`',
        sig: 'Put(' + ctx + 'source any, opts, ctrl map[string]any)',
        returns,
        desc: 'Sends a source as the content, and returns the entity.' + (feature ?
          ' Options: `"ifMatch"`, `"ifNoneMatch"`' + (digest ?
            ', and `"digest"` (`"sha-256"` or `"sha-512"`)' + (slots.some((s: any) => null != s.link?.write) ?
              ', which an upload by a link refuses.' : '.') : '.') : '') + (0 === opens.length ? '' :
          ' An upload session also takes `"resume"` (a token of `Token()`), `"chunk"` (the most bytes of ' +
          'one append) and `"size"` (for a source that does not know its own).'),
      },
      info: {
        name: '`Info()`',
        sig: 'Info()',
        returns: '(map[string]any, error)',
        desc: 'What the server said of this slot\'s last completed transfer: `"status"`, ' +
          '`"name"`, `"size"`, `"type"`, `"etag"`, `"digest"` and `"range"`, each where it said it.' +
          (0 === opens.length ? '' : ' Where the last answer of an upload session was JSON, `"answer"` ' +
            'holds it as it came.'),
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
        desc: 0 === opens.length ? 'The resume token of this slot\'s last download kept partial, ' +
          'as plain data, if any.' : 'The resume token that this slot kept last, as plain data: of an ' +
          'upload session, while an upload runs and after one that failed' +
          (plugins.includes('resume') ? ', or of a download kept partial.' : '.'),
      },
      link: {
        name: '`Link()`',
        sig: 'Link(' + ctx + 'way string, opts, ctrl map[string]any)',
        returns: '(map[string]any, error)',
        desc: 'The link to read or to write the slot by, as `way` says (`"read"` or `"write"`), for a ' +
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
      name: '`Send()`',
      sig: 'Send(gctx context.Context, source any, opts, ctrl map[string]any)',
      returns: '(*' + sentCls + ', error)',
      desc: (!inParts ? 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and returns the entity.' :
        'Sends a source in parts, ' + (null == complete ? 'and returns the entity.' :
          'completes the upload, and returns ' + (null == complete.entity ?
            'the entity, which then holds what the completion answered.' :
            'the `' + complete.accessor + '` that the completion answered.'))) +
        ' The context and the control are the handle\'s: the cancellation, and `"progress"`' +
        (inParts ? ', which is told the number of the `"part"` in flight as well.' : '.'),
    },
    token: {
      name: '`Token()`',
      sig: 'Token()',
      returns: '(map[string]any, error)',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and ' + (inParts ? 'what the upload needs of the parts sent.' :
        'the session URL where the server gave one.') + ' It is a capability, registered as a secret.',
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


// A session opened by its create, sent, and on failure resumed from its token. One in
// parts shows its answer, which can be a record of another entity.
function sessionExample(ent: any, eVar: string, cls: string, opened: string,
  parts: any): string | undefined {
  const session = entitySession(ent, { parts })
  if (null == session || null == ent.op?.create) {
    return undefined
  }
  const items = exampleItems(ent, fileCallItems(ent, 'create'))
    .map((it) => '1' === it.code && FILE_SIZE.test(it.name) ? { ...it, code: '4', value: 4 } : it)
  const held = exampleItems(ent, sessionMatchItems(ent, { parts }))
  const inParts = 'part' in session
  const done = varName(inParts ? session.complete?.entity ?? 'done' : 'done', eVar)
  const sends = (on: string) => on + '.Send(context.Background(), content, nil, nil)'
  return opened +
    'content := client.Binary.Bytes([]byte{1, 2, 3, 4}, nil)\n' +
    'created, err := client.' + goAccessor(ent.Name) + '(nil).Create(' + mapLiteral(items) + ', nil)\n' + CHECK +
    eVar + ' := created.(*entity.' + cls + ')\n' +
    (0 === held.length ? '' : eVar + '.Match(' + mapLiteral(held) + ')\n') + '\n' +
    (inParts ? done + ', err := ' + sends(eVar) + '\nif err != nil {\n' :
      'if _, err := ' + sends(eVar) + '; err != nil {\n') +
    '    token, err := ' + eVar + '.Token()\n' +
    '    if err != nil {\n' +
    '        panic(err)\n' +
    '    }\n' +
    '    resumed, err := client.' + goAccessor(ent.Name) + '(nil).(*entity.' + cls + ').Resume(token)\n' +
    '    if err != nil {\n' +
    '        panic(err)\n' +
    '    }\n' +
    '    if ' + (inParts ? done + ', err = ' : '_, err := ') + sends('resumed') + '; err != nil {\n' +
    '        panic(err)\n' +
    '    }\n' +
    '}' + (inParts ? '\nfmt.Println(' + done + '.Data())' : '')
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
