import {
  entityIdField, entitySlots, slotMedia, matchExampleItems, requestExampleItems,
  entityClassName, entityCollection, fileMethods, entitySession, fileExampleVarName,
  fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { csLit, csOptionMap, csStringLiteral, quickOptions } from './utility_csharp'

import { slotConsts } from './Entity_csharp'

import { LANG } from './Language_csharp'


// The names the file examples declare beside the entity's own variable.
const LOCALS = ['client', 'content', 'err', 'handle', 'head', 'info', 'token']


type Item = { name: string, code: string }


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
      code: csLit(it.type, it.name === idF ? ent.name + '_id' : it.name),
    }))
}


function mapLiteral(items: Item[]): string {
  return 'new Dictionary<string, object?> {' +
    items.map((it) => ' [' + csStringLiteral(it.name) + '] = ' + it.code).join(',') + ' }'
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const slots = entitySlots(ent)
  const eVar = fileExampleVarName(ent.name, LANG, LOCALS)
  const cls = entityClassName(ent, entityCollection(model))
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
  const entity = 'var ' + eVar + ' = (' + cls + ')client.' + ent.Name + '();\n'

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const read = null == reader ? undefined : imports + opened + entity +
    eVar + '.Match(' + mapLiteral(fileIdentity(ent, String(reader.read), 'read')) + ');\n\n' +
    (feature ?
      'var handle = ' + handle(reader.name) + ';\n' +
      'byte[] head = handle.Bytes(new Dictionary<string, object?>\n' +
      '{\n' +
      '    ["range"] = new Dictionary<string, object?> { ["start"] = 0, ["length"] = 4 },\n' +
      '});\n' +
      'var info = handle.Info();' :
      'byte[] content = ' + handle(reader.name) + '.Bytes();')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : imports + opened + entity +
    eVar + '.Data(' + mapLiteral(fileIdentity(ent, String(writer.write), 'write')) + ');\n\n' +
    handle(writer.name) + '.Put(BinarySource.Bytes(new byte[] { 1, 2, 3, 4 }' +
    (null == writeType ? '' : ', null, ' + csStringLiteral(writeType)) + ')' +
    (feature && digest ? ',\n    new Dictionary<string, object?> { ["digest"] = "sha-256" }' : '') + ');'

  const file = csStringLiteral(ent.name + '.bin')
  const resume = null == reader ? undefined : imports + opened + entity +
    eVar + '.Match(' + mapLiteral(fileIdentity(ent, String(reader.read), 'read')) + ');\n\n' +
    'var handle = ' + handle(reader.name) + ';\n' +
    'try\n' +
    '{\n' +
    '    handle.Save(' + file + ', new Dictionary<string, object?> { ["keepPartial"] = true });\n' +
    '}\n' +
    'catch (' + Name + 'Error err) when (err.Resume != null)\n' +
    '{\n' +
    '    handle.Save(' + file + ', new Dictionary<string, object?> { ["resume"] = err.Resume });\n' +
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
    write,
    resumeOption: {
      keep: '`["keepPartial"] = true`',
      resume: '`["resume"]`',
      error: 'the `' + Name + 'Error`\'s `Resume` field',
    },
    resume,
    session: sessionMethods(cls),
    sessionExample: sessionExample(ent, eVar, cls, Name, imports, opened),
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
            ', and `["digest"]` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`Info()`',
        sig: 'Info()',
        returns: 'Dictionary<string, object?>?',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, ' +
          '`name`, `size`, `type`, `etag`, `digest` and `range`, each where it said it; ' +
          '`null` before one.',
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
        desc: 'The resume token of this slot\'s last download kept partial, as plain data, ' +
          'if any; else `null`.',
      },
    },
  }
}


function sessionMethods(cls: string): FileLang['session'] {
  return {
    send: {
      name: '`Send()`',
      sig: 'Send(source, opts = null, ctrl = null)',
      returns: cls,
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        '`["chunk"]` option\'s bytes, else the feature\'s `session.chunk`, and returns the ' +
        'entity. The control takes the handle\'s `["signal"]` and `["progress"]`.',
    },
    token: {
      name: '`Token()`',
      sig: 'Token()',
      returns: 'Dictionary<string, object?>',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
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


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(ent: any, eVar: string, cls: string, Name: string, imports: string,
  opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const items = fileIdentity(ent, 'create', 'call').map((it) => 'size' === it.name ?
    { ...it, code: /L$/.test(it.code) ? '4L' : /\.0$/.test(it.code) ? '4.0' : '4' } : it)
  return imports + opened +
    'var content = BinarySource.Bytes(new byte[] { 1, 2, 3, 4 });\n' +
    'var ' + eVar + ' = (' + cls + ')client.' + ent.Name + '().Create(' + mapLiteral(items) + ')!;\n\n' +
    'try\n' +
    '{\n' +
    '    ' + eVar + '.Send(content);\n' +
    '}\n' +
    'catch (' + Name + 'Error)\n' +
    '{\n' +
    '    var token = ' + eVar + '.Token();\n' +
    '    ((' + cls + ')client.' + ent.Name + '()).Resume(token).Send(content);\n' +
    '}'
}


export {
  fileLang,
}
