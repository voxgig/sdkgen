import {
  canonScalarKey, entityIdField, entitySlots, slotMedia, matchExampleItems, requestExampleItems,
  entityClassName, entityCollection, fileMethods, entitySession, fileExampleVarName,
  fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { cppEscape, cppOptionValue, cppVarName, quickClient, quickOptions } from './utility_cpp'

import { LANG } from './Language_cpp'


// The names the file examples declare or call beside the entity's own variable.
const LOCALS = [
  'client', 'content', 'err', 'handle', 'head', 'info', 'key', 'secret', 'token', 'vlist', 'vmap',
]


type Item = { name: string, code: string }


function cppLit(type: any, placeholder: string): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'Value(nullptr)'
  if ('INTEGER' === k || 'NUMBER' === k) return 'Value(1)'
  if ('BOOLEAN' === k) return 'Value(true)'
  if ('ARRAY' === k) return 'vlist()'
  if ('OBJECT' === k) return 'vmap()'
  return 'Value("' + cppEscape(placeholder) + '")'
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
      code: cppLit(it.type, it.name === idF ? ent.name + '_id' : it.name),
    }))
}


function mapLiteral(items: Item[]): string {
  return 'vmap({' + items.map((it) => '{"' + cppEscape(it.name) + '", ' + it.code + '}').join(', ') + '})'
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const slots = entitySlots(ent)
  const acc = cppVarName(ent.name)
  const eVar = fileExampleVarName(ent.name, LANG, LOCALS)
  const cls = entityClassName(ent, entityCollection(model))
  const SDK = model.const.Name + 'SDK'
  const only = 1 === slots.length && '' === slots[0].name
  const handle = (slot: string) => eVar + '->binary(' +
    (only || '' === slot ? '' : JSON.stringify(slot)) + ')'
  const digest = plugins.includes('digest')

  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'Value(true)']]
  const options = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = !feature ? '' : own.length < options.length ?
    quickClient(model, options, showKey, showSecret) + '\n' :
    'auto client = std::make_shared<' + SDK + '>(' + cppOptionValue(options) + ');\n'
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const entity = 'auto ' + eVar + ' = client->' + acc + '();\n'

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const read = null == reader ? undefined : opened + entity +
    eVar + '->match(' + mapLiteral(fileIdentity(ent, String(reader.read), 'read')) + ');\n\n' +
    (feature ?
      'BinaryHandle handle = ' + handle(reader.name) + ';\n' +
      'std::vector<uint8_t> head = handle.bytes(vmap({{"range", ' +
      'vmap({{"start", Value(0)}, {"length", Value(4)}})}}));\n' +
      'std::optional<BinaryInfo> info = handle.info();' :
      'std::vector<uint8_t> content = ' + handle(reader.name) + '.bytes();')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : opened + entity +
    eVar + '->data(' + mapLiteral(fileIdentity(ent, String(writer.write), 'write')) + ');\n\n' +
    handle(writer.name) + '.put(binary::bytes(std::vector<uint8_t>{ 1, 2, 3, 4 }' +
    (null == writeType ? '' : ', std::nullopt, std::string(' + JSON.stringify(writeType) + ')') + ')' +
    (feature && digest ? ', vmap({{"digest", Value("sha-256")}})' : '') + ');'

  const file = JSON.stringify(ent.name + '.bin')
  const resume = null == reader ? undefined : opened + entity +
    eVar + '->match(' + mapLiteral(fileIdentity(ent, String(reader.read), 'read')) + ');\n\n' +
    'BinaryHandle handle = ' + handle(reader.name) + ';\n' +
    'try {\n' +
    '  handle.save(' + file + ', vmap({{"keepPartial", Value(true)}}));\n' +
    '} catch (const SdkErrorPtr& err) {\n' +
    '  if (!err->resume) throw;\n' +
    '  handle.save(' + file + ', vmap({{"resume", err->resume->toValue()}}));\n' +
    '}'

  return {
    fence: 'cpp',
    data: '`data()`',
    handle,
    control: 'The options, `opts`, and the control, `ctrl`, are each a `Value` map or ' +
      '`Value::undef()`, their default. The control takes the caller\'s `"signal"`, a function ' +
      '`Value` answering `true` once the call is cancelled, such as `cancelSignal(flag)`' +
      (feature ? '; and a `"progress"` function `Value`, called with `slot`, `direction`, ' +
        '`count`, `total`, `attempt` and `restarted` at most every 100 ms and once at the end.' :
        '.'),
    read,
    write,
    resumeOption: {
      keep: '`{"keepPartial", Value(true)}` in `opts`',
      resume: '`"resume"`',
      error: 'the `SdkError`\'s `resume` member',
    },
    resume,
    session: sessionMethods(),
    sessionExample: sessionExample(ent, eVar, acc, cls, opened),
    methods: {
      bytes: {
        name: '`bytes()`',
        sig: 'bytes(opts, ctrl)',
        returns: 'std::vector<uint8_t>',
        desc: feature ?
          'The content, whole or one `"range"` (`{ "start", "length" }` or `{ "last" }`)' +
          within + '. Options: `"range"`, `"acceptWhole"`, `"ifMatch"`.' :
          'The whole content' + within + '.',
      },
      put: {
        name: '`put()`',
        sig: 'put(source, opts, ctrl)',
        returns: 'SdkEntityPtr',
        desc: 'Sends a `BinarySource` as the content, and returns the entity.' + (feature ?
          ' Options: `"ifMatch"`, `"ifNoneMatch"`' + (digest ?
            ', and `"digest"` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`info()`',
        sig: 'info()',
        returns: 'std::optional<BinaryInfo>',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, ' +
          '`name`, `size`, `type`, `etag`, `digest` and the range (`ranged`, `start`, `end`, ' +
          '`total`), each where it said it; `std::nullopt` before one.',
      },
      stream: {
        name: '`stream()`',
        sig: 'stream(opts, ctrl)',
        returns: 'BinaryReadStreamPtr',
        desc: 'The content as it arrives, one chunk in memory: `next()` returns each chunk, ' +
          'empty at the end, beside `info()` and `cancel()`. The operation completes at the ' +
          'headers; the last read verifies the length and the digest. Options as `bytes()`.',
      },
      open: {
        name: '`open()`',
        sig: 'open(opts, ctrl)',
        returns: 'BinaryReadStreamPtr',
        desc: 'The same reader as `stream()`.',
      },
      pipe: {
        name: '`pipe()`',
        sig: 'pipe(sink, opts, ctrl)',
        returns: 'SdkEntityPtr',
        desc: 'Calls `sink`, a `std::function<void(const std::string&)>`, with each chunk of ' +
          'the content, and returns the entity.',
      },
      save: {
        name: '`save()`',
        sig: 'save(path, opts, ctrl)',
        returns: 'SdkEntityPtr',
        desc: 'Writes the content to a temporary file beside `path`, moved into place when ' +
          'whole. An existing file is kept unless `"overwrite"` is `true`. Files need POSIX ' +
          'calls: elsewhere it fails, saying so.',
      },
      saveInto: {
        name: '`saveInto()`',
        sig: 'saveInto(dir, opts, ctrl)',
        returns: 'SdkEntityPtr',
        desc: 'As `save()`, into `dir` under the server\'s file name made safe, else the ' +
          '`"name"` option.',
      },
      token: {
        name: '`token()`',
        sig: 'token()',
        returns: 'std::optional<BinaryResumeToken>',
        desc: 'The resume token of this slot\'s last download kept partial, as plain data, ' +
          'if any; else `std::nullopt`. `saveResume(path, token, opts, ctrl)` takes it as it ' +
          'is, and `save()` its `toValue()` form.',
      },
    },
  }
}


function sessionMethods(): FileLang['session'] {
  return {
    send: {
      name: '`send()`',
      sig: 'send(source, opts, ctrl)',
      returns: 'SdkEntityPtr',
      desc: 'Sends a `BinarySource` from the offset the server holds, in appends of at most ' +
        'the `"chunk"` option\'s bytes, else the feature\'s `session.chunk`, and returns the ' +
        'entity. The control takes the ' +
        'handle\'s `"signal"` and `"progress"`.',
    },
    token: {
      name: '`token()`',
      sig: 'token()',
      returns: 'BinarySessionToken',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
    },
    resume: {
      name: '`resume()`',
      sig: 'resume(token)',
      returns: 'SdkEntityPtr',
      desc: 'A new instance of the entity, ready to `send()` from the token\'s offset. A ' +
        'token for another entity or dialect, or a malformed one, fails with ' +
        '`binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(ent: any, eVar: string, acc: string, cls: string,
  opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const items = fileIdentity(ent, 'create', 'call')
    .map((it) => 'size' === it.name ? { ...it, code: 'Value(4)' } : it)
  return opened +
    'BinarySource content = binary::bytes(std::vector<uint8_t>{ 1, 2, 3, 4 });\n' +
    'auto ' + eVar + ' = client->' + acc + '();\n' +
    eVar + '->create(' + mapLiteral(items) + ', Value::undef());\n\n' +
    'try {\n' +
    '  ' + eVar + '->send(content);\n' +
    '} catch (const SdkErrorPtr& err) {\n' +
    '  BinarySessionToken token = ' + eVar + '->token();\n' +
    '  std::dynamic_pointer_cast<' + cls + '>(client->' + acc + '()->resume(token))->send(content);\n' +
    '}'
}


export {
  fileLang,
}
