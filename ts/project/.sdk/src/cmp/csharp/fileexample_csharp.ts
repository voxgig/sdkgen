import {
  fileExampleText, entitySlots, slotMedia, fileCallItems, slotMatchItems, slotArgsItems, sessionMatchItems,
  entityClassName, entityCollection, fileMethods, entitySession, fileExampleVarName,
  fact, optionPath, slotsInSession,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { csLit, csOptionMap, csStringLiteral, quickOptions } from './utility_csharp'

import { slotConsts } from './Entity_csharp'

import { LANG, csharpAccessor } from './Language_csharp'


// The names the file examples declare beside the entity's own variable.
const LOCALS = ['client', 'content', 'err', 'handle', 'head', 'info', 'token']


// What the create of an upload session calls the size of the whole file.
const FILE_SIZE = /^(?:(?:file|total|content)_)?(?:size|bytes|length)$/


type Item = { name: string, code: string }


// What a file example passes, each with the literal the example writes for it.
function exampleItems(ent: any, items: any[]): Item[] {
  return items.map((it: any) => ({
    name: it.name,
    code: csLit(it.type, fileExampleText(ent, it)),
  }))
}


function mapLiteral(items: Item[]): string {
  return 'new Dictionary<string, object?> {' +
    items.map((it) => ' [' + csStringLiteral(it.name) + '] = ' + it.code).join(',') + ' }'
}


// The options of a call, each with its value's code, where it has any: more than one,
// or one that is a map, goes on lines of its own.
function optionsMap(options: [string, string][], pad = ''): string {
  const one = options.map(([name, code]) => '[' + csStringLiteral(name) + '] = ' + code)
  return 0 === one.length ? '' : 1 === one.length && !one[0].includes('{') ?
    'new Dictionary<string, object?> { ' + one[0] + ' }' :
    'new Dictionary<string, object?>\n' + pad + '{\n' + one.map((it) => pad + '    ' + it + ',\n').join('') + pad + '}'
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
  const Name = model.const.Name
  const consts = slotConsts(slots)
  const handle = (slot: string) => eVar + '.Binary(' +
    ('' === slot ? '' : cls + '.BinarySlot.' + consts[slot]) + ')'
  const digest = plugins.includes('digest')

  const imports = 'using ' + Name + 'Sdk;\nusing ' + Name + 'Sdk.Entity;\n\n'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'true']]
  const passed = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = feature ? 'var client = new ' + Name + 'SDK(' + (0 === passed.length ? '' :
    csOptionMap(passed, 0, (block) => block.every(([, v]) => !Array.isArray(v)))) + ');\n' : ''
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const matched = (slot: any, way: 'read' | 'write') =>
    'var ' + eVar + ' = (' + cls + ')client.' + csharpAccessor(ent.Name) + '();\n' +
    eVar + '.Match(' + mapLiteral(exampleItems(ent, slotMatchItems(ent, slot, way))) + ');\n\n'

  // What the operation that answers with a slot's link takes besides the match.
  const args = (slot: any, way: 'read' | 'write'): [string, string][] => {
    const items = exampleItems(ent, slotArgsItems(ent, slot, way))
    return 0 === items.length ? [] : [['args', mapLiteral(items)]]
  }

  const reader = slots.find((s: any) => shows(s, 'read'))
  const writer = slots.find((s: any) => shows(s, 'write'))

  const read = null == reader ? undefined : imports + opened + matched(reader, 'read') +
    (feature ?
      'var handle = ' + handle(reader.name) + ';\n' +
      'byte[] head = handle.Bytes(' +
      optionsMap([['range', 'new Dictionary<string, object?> { ["start"] = 0, ["length"] = 4 }'],
        ...args(reader, 'read')]) + ');\n' +
      'var info = handle.Info();' :
      'byte[] content = ' + handle(reader.name) + '.Bytes();')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const putOptions: [string, string][] = null == writer ? [] : null == writer.write ? args(writer, 'write') :
    feature && digest ? [['digest', '"sha-256"']] : []
  const write = null == writer ? undefined : imports + opened + matched(writer, 'write') +
    handle(writer.name) + '.Put(BinarySource.Bytes(new byte[] { 1, 2, 3, 4 }' +
    (null == writeType || writeType.includes('*') ? '' : ', null, ' + csStringLiteral(writeType)) + ')' +
    (0 === putOptions.length ? '' : ',\n    ' + optionsMap(putOptions, '    ')) + ');'

  // An upload in a session goes on by its token where it fails, but never after the
  // bytes of another. A slot with no other write shows it best.
  const opens = slotsInSession(slots)
  const uploads = opens.filter((s: any) => shows(s, 'write'))
  const uploader = uploads.find((s: any) => null == s.write) ?? uploads[0]
  const sent = null == uploader ? '' : optionsMap(args(uploader, 'write'), '    ')
  const upload = null == uploader ? undefined : imports + opened + matched(uploader, 'write') +
    (null == uploader.write ? '' : '// Content above ' + uploader.max + ' bytes goes in an upload session.\n') +
    'var content = BinarySource.Bytes(new byte[] { 1, 2, 3, 4 });\n' +
    'var handle = ' + handle(uploader.name) + ';\n' +
    'try\n' +
    '{\n' +
    '    handle.Put(content' + ('' === sent ? '' : ', ' + sent) + ');\n' +
    '}\n' +
    'catch (' + Name + 'Error err) when (handle.Token() != null)\n' +
    '{\n' +
    '    var token = handle.Token();\n' +
    '    // Bytes of an earlier upload are in the session.\n' +
    '    if (err.Code == "binary_session_conflict")\n' +
    '    {\n' +
    '        BinarySource.Abort(client, token);\n' +
    '        throw;\n' +
    '    }\n' +
    '    handle.Put(content, new Dictionary<string, object?> { ["resume"] = token });\n' +
    '}'

  const file = csStringLiteral(ent.name + '.bin')
  const resume = null == reader ? undefined : imports + opened + matched(reader, 'read') +
    'var handle = ' + handle(reader.name) + ';\n' +
    'try\n' +
    '{\n' +
    '    handle.Save(' + file + ', ' + optionsMap([['keepPartial', 'true'], ...args(reader, 'read')], '    ') + ');\n' +
    '}\n' +
    'catch (' + Name + 'Error err) when (err.Resume != null)\n' +
    '{\n' +
    '    handle.Save(' + file + ', ' + optionsMap([['resume', 'err.Resume'], ...args(reader, 'read')], '    ') + ');\n' +
    '}'

  const options = 'Dictionary<string, object?>?'

  return {
    fence: 'csharp',
    data: '`Data()`',
    handle,
    control: 'Every method is synchronous. The options, `opts`, and the control, `ctrl`, are ' +
      'each a `' + options + '`, `null` by default. The control takes the caller\'s ' +
      '`["signal"]`, a `CancellationToken`' + (feature ?
        '; and a `["progress"]` `Action<Dictionary<string, object?>>`, called with `slot`, ' +
        '`direction`, `count`, `total`, `attempt` and `restarted` at most every 100 ms and ' +
        'once at the end.' : '.'),
    read,
    write: null == uploader?.write && uploader === writer ? upload : write,
    far: '`BinarySource.Link(client, url)`',
    farOptions: 'A third argument, a `' + options + '`, takes `["method"]`, an upload\'s own (`PUT` when ' +
      'absent), `["headers"]`, the file\'s media `["type"]`, its `["digest"]`, which a download verifies, and ' +
      '`["expires"]`, the time when the link ends.',
    upload: !sessions?.length ? undefined : {
      resume: '`["resume"]`',
      abort: '`BinarySource.Abort(client, token)`',
      far: '`["session"]`',
      example: upload,
    },
    resumeOption: {
      keep: '`["keepPartial"] = true`',
      resume: '`["resume"]`',
      error: 'the `' + Name + 'Error`\'s `Resume` field',
    },
    resume,
    session: sessionMethods(cls, session, sentCls),
    sessionExample: sessionExample(ent, eVar, cls, sentCls, Name, imports + opened, parts),
    methods: {
      bytes: {
        name: '`Bytes()`',
        sig: 'Bytes(opts = null, ctrl = null)',
        returns: 'byte[]',
        desc: feature ?
          'The content, whole or one `["range"]` (`{ ["start"], ["length"] }` or ' +
          '`{ ["last"] }`)' + within + '. Options: `["range"]`, `["acceptWhole"]`, ' +
          '`["ifMatch"]`.' :
          'The whole content' + within + '.',
      },
      put: {
        name: '`Put()`',
        sig: 'Put(source, opts = null, ctrl = null)',
        returns: cls,
        desc: 'Sends a source as the content, and returns the entity.' + (feature ?
          ' Options: `["ifMatch"]`, `["ifNoneMatch"]`' + (digest ?
            ', and `["digest"]` (`"sha-256"` or `"sha-512"`)' + (slots.some((s: any) => null != s.link?.write) ?
              ', which an upload by a link refuses.' : '.') : '.') : '') + (0 === opens.length ? '' :
          ' An upload session also takes `["resume"]` (a token of `Token()`), `["chunk"]` (the most bytes of ' +
          'one append) and `["size"]` (for a source that does not know its own).'),
      },
      info: {
        name: '`Info()`',
        sig: 'Info()',
        returns: 'Dictionary<string, object?>?',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, ' +
          '`name`, `size`, `type`, `etag`, `digest` and `range`, each where it said it; ' +
          '`null` before one.' + (0 === opens.length ? '' : ' Where the last answer of an upload session ' +
            'was JSON, `answer` holds it as it came.'),
      },
      stream: {
        name: '`Stream()`',
        sig: 'Stream(opts = null, ctrl = null)',
        returns: 'System.IO.Stream',
        desc: 'The content as it arrives, one chunk in memory, with an `Info` property; ' +
          'disposing it cancels the call. The operation completes at the headers; the last ' +
          'read verifies the length and the digest. Options as `Bytes()`.',
      },
      open: {
        name: '`Open()`',
        sig: 'Open(opts = null, ctrl = null)',
        returns: 'System.IO.Stream',
        desc: 'The same reader as `Stream()`.',
      },
      pipe: {
        name: '`Pipe()`',
        sig: 'Pipe(sink, opts = null, ctrl = null)',
        returns: cls,
        desc: 'Copies the content into a writable `Stream`, which stays the caller\'s to ' +
          'close, or an `Action<byte[]>` given each chunk, and returns the entity.',
      },
      save: {
        name: '`Save()`',
        sig: 'Save(path, opts = null, ctrl = null)',
        returns: cls,
        desc: 'Writes the content to a temporary file beside `path`, moved into place when ' +
          'whole. An existing file is kept unless `["overwrite"]` is `true`.',
      },
      saveInto: {
        name: '`SaveInto()`',
        sig: 'SaveInto(dir, opts = null, ctrl = null)',
        returns: cls,
        desc: 'As `Save()`, into `dir` under the server\'s file name made safe, else the ' +
          '`["name"]` option.',
      },
      token: {
        name: '`Token()`',
        sig: 'Token()',
        returns: 'Dictionary<string, object?>?',
        desc: 0 === opens.length ? 'The resume token of this slot\'s last download kept partial, ' +
          'as plain data, if any; else `null`.' : 'The resume token that this slot kept last, as plain ' +
          'data: of an upload session, while an upload runs and after one that failed' +
          (plugins.includes('resume') ? ', or of a download kept partial' : '') + '; else `null`.',
      },
      link: {
        name: '`Link()`',
        sig: 'Link(way, opts = null, ctrl = null)',
        returns: 'Dictionary<string, object?>',
        desc: 'The link to read or to write the slot by, as `way` says (`"read"` or `"write"`), for a ' +
          'program that moves the bytes itself: its `url`, `method` and `headers`, and in `expires` an ' +
          'ISO time, where the API states one. A form that takes the file has `fields`, and in `file` the ' +
          'name of the part that holds it. ' +
          (0 === opens.length ? '' : 'Where the link opens an upload session, `session` names its ' +
            'protocol and there is no `method`. ') + 'Where an operation ends the upload, `complete` holds ' +
          'what it takes. No byte moves, and the link is a secret. Option: `["args"]`.',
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
      sig: 'Send(source, opts = null, ctrl = null)',
      returns: sentCls,
      desc: (!inParts ? 'Sends a source from the offset the server holds, in appends of at most the ' +
        '`["chunk"]` option\'s bytes, else the feature\'s `session.chunk`, and returns the entity.' :
        'Sends a source in parts, ' + (null == complete ? 'and returns the entity.' :
          'completes the upload, and returns ' + (null == complete.entity ?
            'the entity, which then holds what the completion answered.' :
            'the `' + sentCls + '` that the completion answered.'))) +
        ' The control takes the handle\'s `["signal"]` and `["progress"]`' +
        (inParts ? ', which is told the number of the `part` in flight as well.' : '.'),
    },
    token: {
      name: '`Token()`',
      sig: 'Token()',
      returns: 'Dictionary<string, object?>',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and ' + (inParts ? 'what the upload needs of the parts sent.' :
        'the session URL where the server gave one.') + ' It is a capability, registered as a secret.',
    },
    resume: {
      name: '`Resume()`',
      sig: 'Resume(token)',
      returns: cls,
      desc: 'A new instance of the entity, ready to `Send()` from the token\'s offset. A ' +
        'token for another entity or dialect, or a malformed one, fails with ' +
        '`binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token. One in
// parts shows its answer, which can be a record of another entity.
function sessionExample(ent: any, eVar: string, cls: string, sentCls: string, Name: string,
  opened: string, parts: any): string | undefined {
  const session = entitySession(ent, { parts })
  if (null == session || null == ent.op?.create) {
    return undefined
  }
  const items = exampleItems(ent, fileCallItems(ent, 'create')).map((it) =>
    /^1(?:L|\.0)?$/.test(it.code) && FILE_SIZE.test(it.name) ? { ...it, code: it.code.replace('1', '4') } : it)
  const held = exampleItems(ent, sessionMatchItems(ent, { parts }))
  const inParts = 'part' in session
  const answers = inParts ? session.complete?.entity : undefined
  const done = fileExampleVarName(answers ?? 'done', LANG, [...LOCALS, eVar])
  const takes = inParts ? done + ' = ' : ''
  return opened +
    'var content = BinarySource.Bytes(new byte[] { 1, 2, 3, 4 });\n' +
    'var ' + eVar + ' = (' + cls + ')client.' + csharpAccessor(ent.Name) + '().Create(' + mapLiteral(items) + ')!;\n' +
    (0 === held.length ? '' : eVar + '.Match(' + mapLiteral(held) + ');\n') + '\n' +
    (inParts ? sentCls + ' ' + done + ';\n' : '') +
    'try\n' +
    '{\n' +
    '    ' + takes + eVar + '.Send(content);\n' +
    '}\n' +
    'catch (' + Name + 'Error)\n' +
    '{\n' +
    '    var token = ' + eVar + '.Token();\n' +
    '    ' + takes + '((' + cls + ')client.' + csharpAccessor(ent.Name) + '()).Resume(token).Send(content);\n' +
    '}' + (inParts ? '\nConsole.WriteLine(' + done + '.Data());' : '')
}


export {
  fileLang,
}
