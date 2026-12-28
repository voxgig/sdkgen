import {
  entityIdField, entitySlots, slotMedia, matchExampleItems, requestExampleItems, canonScalarKey,
  entityClassName, entityCollection, fileMethods, entitySession, fileExampleVarName,
  fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { crateIdent, quickOptions, rustMethodName, rustOptions } from './utility_rust'

import { LANG } from './Language_rust'


// The names the file examples declare or call beside the entity's own variable.
const LOCALS = ['client', 'content', 'err', 'handle', 'head', 'i', 'info', 'jo', 'keep', 'resumed', 'source', 'token']


type Item = { name: string, code: string }


// A type-correct rust expression constructing a voxgig struct Value.
function rustLit(type: any, placeholder: string): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'Value::Null'
  if ('INTEGER' === k || 'NUMBER' === k) return 'Value::Num(1.0)'
  if ('BOOLEAN' === k) return 'Value::Bool(true)'
  if ('ARRAY' === k) return 'Value::empty_list()'
  if ('OBJECT' === k) return 'Value::empty_map()'
  return `Value::str(${JSON.stringify(placeholder)})`
}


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
    .map((it: any) => ({
      name: it.name,
      code: rustLit(it.type, it.name === idF ? ent.name + '_id' : it.name),
    }))
}


function mapLiteral(items: Item[]): string {
  return 'jo(vec![' + items.map((it) => '(' + JSON.stringify(it.name) + ', ' + it.code + ')').join(', ') + '])'
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const Name = model.const.Name
  const err = Name + 'Error'
  const slots = entitySlots(ent)
  const eVar = fileExampleVarName(ent.name, LANG, LOCALS)
  const method = rustMethodName(ent.name)
  const cls = entityClassName(ent, entityCollection(model))
  // A lone unnamed slot's accessor takes no argument.
  const only = 1 === slots.length && '' === slots[0].name
  const handle = (slot: string) => eVar + '.binary(' + (only ? '' : JSON.stringify(slot)) + ')'
  const uses = 'use ' + crateIdent(model) + '::{jo, Entity, ' + (feature ? Name + 'SDK, ' : '') + 'Value};\n\n'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'Value::Bool(true)']]
  const options = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = uses + (feature ?
    'let client = ' + Name + 'SDK::new(' + rustOptions(options, '') +
    ')\n.expect("valid client options");\n' : '')
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const instance = 'let ' + eVar + ' = client.' + method + '(Value::Noval);\n'
  const digest = plugins.includes('digest')

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const matched = null == reader ? '' :
    eVar + '.matchv(Some(&' + mapLiteral(fileIdentity(ent, String(reader.read), 'read')) + '));\n\n'

  const read = null == reader ? undefined : opened + instance + matched +
    (feature ?
      'let handle = ' + handle(reader.name) + ';\n' +
      'let head: Vec<u8> = handle.bytes(jo(vec![\n' +
      '    ("range", jo(vec![("start", Value::Num(0.0)), ("length", Value::Num(4.0))])),\n' +
      ']), Value::Noval).unwrap();\n' +
      'let info = handle.info().unwrap();\n' +
      'println!("{} {:?}", head.len(), info.map(|i| i.status));' :
      'let content: Vec<u8> = ' + handle(reader.name) + '.bytes(Value::Noval, Value::Noval).unwrap();\n' +
      'println!("{}", content.len());')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : opened + instance +
    eVar + '.data(Some(&' + mapLiteral(fileIdentity(ent, String(writer.write), 'write')) + '));\n\n' +
    'let source = client.binary().bytes(vec![1u8, 2, 3, 4], None, ' +
    (null == writeType ? 'None' : 'Some(' + JSON.stringify(writeType) + ')') + ');\n' +
    handle(writer.name) + '.put(source, ' +
    (feature && digest ? 'jo(vec![("digest", Value::str("sha-256"))])' : 'Value::Noval') +
    ', Value::Noval).unwrap();'

  const file = JSON.stringify(ent.name + '.bin')
  const resume = null == reader ? undefined : opened + instance + matched +
    'let handle = ' + handle(reader.name) + ';\n' +
    'let keep = jo(vec![("keepPartial", Value::Bool(true))]);\n' +
    'if let Err(err) = handle.save(' + file + ', keep, Value::Noval) {\n' +
    '    let Some(token) = err.resume.clone() else {\n' +
    '        panic!("{}", err);\n' +
    '    };\n' +
    '    handle.save_resume(' + file + ', &token, Value::Noval, Value::Noval).unwrap();\n' +
    '}'

  const returns = 'Result<Rc<' + cls + '>, ' + err + '>'
  const ctrl = 'ctrl: impl Into<BinaryCtrl>'

  return {
    fence: 'rust',
    data: '`data(None)`',
    handle,
    control: 'The control, `ctrl`, is the operation\'s control `Value` (`Value::Noval` for none), ' +
      'whose `signal` cancels the call' + (feature ?
        ', or a `BinaryCtrl` holding that `Value` as `ctrl`, a `progress` callback called with a ' +
        '`Progress` `{ slot, direction, count, total, attempt, restarted }` at most every 100 ms ' +
        'and once at the end, and a `cancel` flag polled between chunks.' : '.'),
    read,
    write,
    resumeOption: {
      keep: '`"keepPartial"` set to `Value::Bool(true)`',
      call: '`save_resume(path, &token, opts, ctrl)`',
      error: 'the `resume` field of the `' + err + '`',
    },
    resume,
    session: sessionMethods(cls, err),
    // The entity's operations are the base trait's.
    sessionExample: sessionExample(ent, eVar, method,
      opened.replace('Entity, ', 'Entity, ' + Name + 'EntityBase, ')),
    methods: {
      bytes: {
        name: '`bytes()`',
        sig: 'bytes(opts: Value, ' + ctrl + ')',
        returns: 'Result<Vec<u8>, ' + err + '>',
        desc: feature ?
          'The content, whole or one `"range"` (`{ "start", "length" }` or `{ "last" }`)' + within +
          '. Options: `"range"`, `"acceptWhole"`, `"ifMatch"`.' :
          'The whole content' + within + '.',
      },
      put: {
        name: '`put()`',
        sig: 'put(source: BinarySource, opts: Value, ' + ctrl + ')',
        returns,
        desc: 'Sends a source as the content, and returns the entity.' + (feature ?
          ' Options: `"ifMatch"`, `"ifNoneMatch"`' + (digest ?
            ', and `"digest"` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`info()`',
        sig: 'info()',
        returns: 'Result<Option<TransferInfo>, ' + err + '>',
        desc: 'What the server said of this slot\'s last completed transfer: `status`, ' +
          '`name`, `size`, `ty`, `etag`, `digest` and `range`, each where it said it.',
      },
      stream: {
        name: '`stream()`',
        sig: 'stream(opts: Value, ' + ctrl + ')',
        returns: 'Result<BinaryReadStream, ' + err + '>',
        desc: 'The content as it arrives, one chunk in memory: a `std::io::Read` with `info()`, ' +
          'whose `cancel()` drops the download. The operation completes at the headers; the last ' +
          'read verifies the length and the digest. Options as `bytes()`.',
      },
      open: {
        name: '`open()`',
        sig: 'open(opts: Value, ' + ctrl + ')',
        returns: 'Result<BinaryReadStream, ' + err + '>',
        desc: 'The same reader as `stream()`.',
      },
      pipe: {
        name: '`pipe()`',
        sig: 'pipe(sink: Sink, opts: Value, ' + ctrl + ')',
        returns,
        desc: 'Copies the content into a `Sink::Writer` over a `&mut dyn Write`, which stays the ' +
          'caller\'s, or a `Sink::Callback` given each chunk.',
      },
      save: {
        name: '`save()`',
        sig: 'save(path: &str, opts: Value, ' + ctrl + ')',
        returns,
        desc: 'Writes the content to a temporary file beside `path`, moved into place when ' +
          'whole. An existing file is kept unless `"overwrite"` is `true`.',
      },
      saveInto: {
        name: '`save_into()`',
        sig: 'save_into(dir: &str, opts: Value, ' + ctrl + ')',
        returns,
        desc: 'As `save()`, into `dir` under the server\'s file name made safe, else the ' +
          '`"name"` option.',
      },
      token: {
        name: '`token()`',
        sig: 'token()',
        returns: 'Result<Option<ResumeToken>, ' + err + '>',
        desc: 'The resume token of this slot\'s last download kept partial, as plain data, ' +
          'if any.',
      },
    },
  }
}


function sessionMethods(cls: string, err: string): FileLang['session'] {
  return {
    send: {
      name: '`send()`',
      sig: 'send(source: BinarySource, opts: Value, ctrl: impl Into<BinaryCtrl>)',
      returns: 'Result<Rc<' + cls + '>, ' + err + '>',
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and returns the entity. The control is the ' +
        'handle\'s: the `signal`, `progress` and `cancel`.',
    },
    token: {
      name: '`token()`',
      sig: 'token()',
      returns: 'Result<SessionToken, ' + err + '>',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
    },
    resume: {
      name: '`resume()`',
      sig: 'resume(token: &SessionToken)',
      returns: 'Result<Rc<' + cls + '>, ' + err + '>',
      desc: 'A new instance of the entity, ready to `send()` from the token\'s offset. A token ' +
        'for another entity or dialect, or a malformed one, fails with `binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(ent: any, eVar: string, method: string, opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const items = fileIdentity(ent, 'create', 'call')
    .map((it) => 'size' === it.name ? { ...it, code: 'Value::Num(4.0)' } : it)
  return opened +
    'let content = client.binary().bytes(vec![1u8, 2, 3, 4], None, None);\n' +
    'let ' + eVar + ' = client.' + method + '(Value::Noval)\n' +
    '    .create(' + mapLiteral(items) + ', Value::Noval)\n' +
    '    .unwrap();\n\n' +
    'if ' + eVar + '.send(content.clone(), Value::Noval, Value::Noval).is_err() {\n' +
    '    let token = ' + eVar + '.token().unwrap();\n' +
    '    let resumed = client.' + method + '(Value::Noval).resume(&token).unwrap();\n' +
    '    resumed.send(content, Value::Noval, Value::Noval).unwrap();\n' +
    '}'
}


export {
  fileLang,
}
