import {
  entityIdField, entitySlots, slotMedia, matchExampleItems, requestExampleItems, fileExampleVarName,
  entityCollection, fileMethods, entitySession, fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { elixirLit, elixirOptions, elixirString, quickOptions } from './utility_elixir'

import { LANG, elixirAccessor } from './Language_elixir'


// The names the file examples bind beside the entity's own variable.
const LOCALS = ['content', 'err', 'handle', 'head', 'info', 'sdk', 'source', 'token']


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
      code: elixirLit(it.type, it.name === idF ? ent.name + '_id' : it.name),
    }))
}


function deepMap(Name: string, items: Item[]): string {
  return Name + '.Helpers.deep(%{' +
    items.map((it) => elixirString(it.name) + ' => ' + it.code).join(', ') + '})'
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const Name = model.const.Name
  const slots = entitySlots(ent)
  const eVar = fileExampleVarName(ent.name, LANG, LOCALS)
  const mod = Name + '.Entity.' + ent.Name
  const accessor = Name + '.' + elixirAccessor(ent, entityCollection(model)) + '(sdk)'
  const handle = (slot: string) =>
    mod + '.binary(' + eVar + ('' === slot ? '' : ', ' + elixirString(slot)) + ')'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'true']]
  const options = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = feature ? 'sdk = ' + Name + '.new(' + Name + '.Helpers.deep(' +
    elixirOptions(options, own.length < options.length ? '' : undefined) + '))\n' : ''
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const digest = plugins.includes('digest')
  const H = Name + '.BinaryHandle'

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const matched = null == reader ? '' : opened +
    eVar + ' = ' + accessor + '\n' +
    mod + '.match_set(' + eVar + ', ' +
    deepMap(Name, fileIdentity(ent, String(reader.read), 'read')) + ')\n\n'

  const read = null == reader ? undefined : matched +
    (feature ?
      'handle = ' + handle(reader.name) + '\n' +
      'head = ' + H + '.bytes(handle, range: [start: 0, length: 4])\n' +
      'info = ' + H + '.info(handle)' :
      'content = ' + H + '.bytes(' + handle(reader.name) + ')')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : opened +
    eVar + ' = ' + accessor + '\n' +
    mod + '.data_set(' + eVar + ', ' +
    deepMap(Name, fileIdentity(ent, String(writer.write), 'write')) + ')\n\n' +
    'source = ' + Name + '.Binary.bytes(<<1, 2, 3, 4>>' +
    (null == writeType ? '' : ', type: ' + elixirString(writeType)) + ')\n' +
    H + '.put(' + handle(writer.name) + ', source' +
    (feature && digest ? ', digest: "sha-256"' : '') + ')'

  const file = elixirString(ent.name + '.bin')
  const resume = null == reader ? undefined : matched +
    'handle = ' + handle(reader.name) + '\n\n' +
    'try do\n' +
    '  ' + H + '.save(handle, ' + file + ', keepPartial: true)\n' +
    'rescue\n' +
    '  err in ' + Name + '.Error ->\n' +
    '    if err.resume == nil, do: reraise(err, __STACKTRACE__)\n' +
    '    ' + H + '.save(handle, ' + file + ', resume: err.resume)\n' +
    'end'

  const ctrlArgs = ', opts \\\\ nil, ctrl \\\\ nil)'

  return {
    fence: 'elixir',
    data: '`data_get/1`',
    handle,
    control: 'The control, `ctrl`, a keyword list or a map, takes the caller\'s `signal`: a ' +
      'function of no arguments answering `true` once the call is cancelled' + (feature ?
        '; and a `progress` function of one argument, called with a map of `"slot"`, ' +
        '`"direction"`, `"count"`, `"total"`, `"attempt"` and `"restarted"` at most every ' +
        '100 ms and once at the end.' : '.'),
    read,
    write,
    resumeOption: { keep: '`keepPartial: true`', resume: '`resume`', error: '`err.resume`' },
    resume,
    session: sessionMethods(),
    sessionExample: sessionExample(model, ent, eVar, accessor, opened),
    methods: {
      bytes: {
        name: '`bytes/3`',
        sig: 'bytes(handle' + ctrlArgs,
        returns: 'binary()',
        desc: feature ?
          'The content as a binary, whole or one `range` (`[start: 0, length: 4]` or ' +
          '`[last: 4]`)' + within + '. Options: `range`, `acceptWhole`, `ifMatch`.' :
          'The whole content as a binary' + within + '.',
      },
      put: {
        name: '`put/4`',
        sig: 'put(handle, source' + ctrlArgs,
        returns: 'entity',
        desc: 'Sends a source as the content, and returns the entity.' + (feature ?
          ' Options: `ifMatch`, `ifNoneMatch`' + (digest ?
            ', and `digest` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`info/1`',
        sig: 'info(handle)',
        returns: 'map() | nil',
        desc: 'What the server said of this slot\'s last completed transfer: `"status"`, ' +
          '`"name"`, `"size"`, `"type"`, `"etag"`, `"digest"` and `"range"`, each where it said it.',
      },
      stream: {
        name: '`stream/3`',
        sig: 'stream(handle' + ctrlArgs,
        returns: 'Enumerable.t()',
        desc: 'The content as it arrives, one binary chunk in memory, for `Enum` and `Stream`; ' +
          'its reader answers `info/1` and `cancel/1`. The operation completes at the headers; ' +
          'the last read verifies the length and the digest. Options as `bytes/3`.',
      },
      open: {
        name: '`open/3`',
        sig: 'open(handle' + ctrlArgs,
        returns: 'Enumerable.t()',
        desc: 'The same reader as `stream/3`.',
      },
      pipe: {
        name: '`pipe/4`',
        sig: 'pipe(handle, sink' + ctrlArgs,
        returns: 'entity',
        desc: 'Copies the content into a function of one chunk, or a `Collectable`.',
      },
      save: {
        name: '`save/4`',
        sig: 'save(handle, path' + ctrlArgs,
        returns: 'entity',
        desc: 'Writes the content to a temporary file beside `path`, moved into place when ' +
          'whole. An existing file is kept unless `overwrite: true`.',
      },
      saveInto: {
        name: '`save_into/4`',
        sig: 'save_into(handle, dir' + ctrlArgs,
        returns: 'entity',
        desc: 'As `save/4`, into `dir` under the server\'s file name made safe, else the ' +
          '`name` option.',
      },
      token: {
        name: '`token/1`',
        sig: 'token(handle)',
        returns: 'map() | nil',
        desc: 'The resume token of this slot\'s last download kept partial, as plain data, ' +
          'if any.',
      },
    },
  }
}


function sessionMethods(): FileLang['session'] {
  return {
    send: {
      name: '`send/4`',
      sig: 'send(entity, source, opts \\\\ nil, ctrl \\\\ nil)',
      returns: 'entity',
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and returns the entity. The control takes the ' +
        'handle\'s `signal` and `progress`.',
    },
    token: {
      name: '`token/1`',
      sig: 'token(entity)',
      returns: 'map()',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
    },
    resume: {
      name: '`resume/2`',
      sig: 'resume(entity, token)',
      returns: 'entity',
      desc: 'A new instance of the entity, ready to `send/4` from the token\'s offset. A token ' +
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
  const Name = model.const.Name
  const mod = Name + '.Entity.' + ent.Name
  const items = fileIdentity(ent, 'create', 'call')
    .map((it) => 'size' === it.name ? { ...it, code: '4' } : it)
  return opened +
    'content = ' + Name + '.Binary.bytes(<<1, 2, 3, 4>>)\n' +
    eVar + ' = ' + mod + '.create(' + accessor + ', ' + deepMap(Name, items) + ')\n\n' +
    'try do\n' +
    '  ' + mod + '.send(' + eVar + ', content)\n' +
    'rescue\n' +
    '  ' + Name + '.Error ->\n' +
    '    token = ' + mod + '.token(' + eVar + ')\n' +
    '    ' + mod + '.send(' + mod + '.resume(' + eVar + ', token), content)\n' +
    'end'
}


export {
  fileLang,
}
