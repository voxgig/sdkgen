import {
  entityIdField, entitySlots, slotMedia, matchExampleItems, requestExampleItems, canonScalarKey,
  fileMethods, entitySession, fileExampleVarName,
  fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { entityModule, ocamlOptions, ocamlString, ocamlVarName, quickOptions } from './utility_ocaml'

import { LANG } from './Language_ocaml'


// The names the file examples declare or call beside the entity's own variable.
const LOCALS = ['client', 'content', 'empty_list', 'empty_map', 'err', 'handle', 'head', 'info', 'jo',
  'saved', 'sent', 'source', 'token', 'written']


type Item = { name: string, code: string }


// A field's example as a `value` literal; a string is the placeholder.
function ocamlLit(type: any, placeholder: string): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'Null'
  if ('INTEGER' === k || 'NUMBER' === k) return '(Num 1.)'
  if ('BOOLEAN' === k) return '(Bool true)'
  if ('ARRAY' === k) return '(empty_list ())'
  if ('OBJECT' === k) return '(empty_map ())'
  return '(Str "' + ocamlString(placeholder) + '")'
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
      code: ocamlLit(it.type, it.name === idF ? ent.name + '_id' : it.name),
    }))
}


function valueMap(items: Item[]): string {
  return 'jo [' + items.map((it) => '("' + ocamlString(it.name) + '", ' + it.code + ')').join('; ') + ']'
}


// The module an entity's own functions live in.
function moduleOf(ent: any): string {
  const mod = entityModule(ent.name)
  return mod[0].toUpperCase() + mod.slice(1)
}


// The handle expression, as Entity_ocaml's accessor takes the slot: absent
// where the entity's own bytes are its only slot, labelled where they are
// one of several, positional where every slot is named.
function handleOf(ent: any, eVar: string): (slot: string) => string {
  const slots = entitySlots(ent)
  const mod = moduleOf(ent)
  const named = slots.filter((s: any) => '' !== s.name)
  const slotConst = (slot: string) => mod + '.slot_' + ocamlVarName(slot)
  return (slot: string) =>
    0 === named.length ? mod + '.binary ' + eVar :
      named.length < slots.length ?
        ('' === slot ? mod + '.binary ' + eVar : mod + '.binary ~slot:' + slotConst(slot) + ' ' + eVar) :
        mod + '.binary ' + eVar + ' ' + slotConst(slot)
}


const BYTES = '"\\001\\002\\003\\004"'


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const slots = entitySlots(ent)
  const accessor = ocamlVarName(ent.name)
  const eVar = fileExampleVarName(accessor, LANG, LOCALS)
  const handle = handleOf(ent, eVar)
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'Bool true']]
  const options = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = feature ? 'let client = Sdk_client.make (' +
    ocamlOptions(options, own.length < options.length ? '' : undefined) + ')\n' : ''
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const digest = plugins.includes('digest')
  const resumes = plugins.includes('resume')
  const instance = 'let ' + eVar + ' = Sdk_client.' + accessor + ' client Noval\n'

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const matched = null == reader ? '' : opened + instance +
    'let () = ' + eVar + '.e_match_set (' +
    valueMap(fileIdentity(ent, String(reader.read), 'read')) + ')\n\n'

  const read = null == reader ? undefined : matched +
    (feature ?
      'let handle = ' + handle(reader.name) + '\n' +
      'let head : string =\n' +
      '  handle.bh_bytes ~opts:(jo [("range", jo [("start", Num 0.); ("length", Num 4.)])]) ()\n' +
      'let info : transfer_info option = handle.bh_info ()' :
      'let content : string = (' + handle(reader.name) + ').bh_bytes ()')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : opened + instance +
    'let () = ' + eVar + '.e_data_set (' +
    valueMap(fileIdentity(ent, String(writer.write), 'write')) + ')\n\n' +
    'let source = Sdk_binary.bytes ' +
    (null == writeType ? '' : '~type_:"' + ocamlString(writeType) + '" ') + BYTES + '\n' +
    'let written : entity_obj = (' + handle(writer.name) + ').bh_put' +
    (feature && digest ? ' ~opts:(jo [("digest", Str "sha-256")])' : '') + ' source'

  const file = '"' + ocamlString(ent.name + '.bin') + '"'
  const resume = null == reader ? undefined : matched +
    'let handle = ' + handle(reader.name) + '\n' +
    'let saved : entity_obj =\n' +
    '  try handle.bh_save ~opts:(jo [("keepPartial", Bool true)]) ' + file + '\n' +
    '  with Sdk_error_exc err ->\n' +
    '    match err.err_resume with\n' +
    '    | None -> raise (Sdk_error_exc err)\n' +
    '    | Some token ->\n' +
    '      handle.bh_save ~opts:(jo [("resume", Sdk_binary.token_value token)]) ' + file

  const sig = (args: string, returns: string) =>
    '?opts:value -> ?ctrl:value -> ' + args + ' -> ' + returns

  return {
    fence: 'ocaml',
    data: '`e_data_get`',
    handle,
    control: 'The options, `~opts`, and the control, `~ctrl`, are `value` maps. The control ' +
      'takes the caller\'s `"signal"`: a `Func` answering `Bool true` once the call is ' +
      'cancelled' + (feature ?
        '; and `"progress"`, a `Func` called with a map of `"slot"`, `"direction"`, ' +
        '`"count"`, `"total"`, `"attempt"` and `"restarted"` at most every 100 ms and once ' +
        'at the end.' : '.'),
    read,
    write,
    resumeOption: {
      keep: '`("keepPartial", Bool true)`',
      resume: '`"resume"`',
      error: 'the error\'s `err_resume`',
    },
    resume,
    session: sessionMethods(),
    sessionExample: sessionExample(ent, eVar, opened),
    methods: {
      bytes: {
        name: '`bh_bytes`',
        sig: 'bh_bytes : ' + sig('unit', 'string'),
        returns: 'string',
        desc: feature ?
          'The content as a string of bytes, whole or one `"range"` (`{ start, length }` or ' +
          '`{ last }`, as a map of `Num`)' + within + '. Options: `"range"`, ' +
          '`"acceptWhole"`, `"ifMatch"`.' :
          'The whole content as a string of bytes' + within + '.',
      },
      put: {
        name: '`bh_put`',
        sig: 'bh_put : ' + sig('binary_source', 'entity_obj'),
        returns: 'entity_obj',
        desc: 'Sends a source made by `Sdk_binary.bytes`' + (plugins.includes('fs') ?
          ' or `Sdk_binary.path`' : '') + ' as the content, and returns the entity.' + (feature ?
          ' Options: `"ifMatch"`, `"ifNoneMatch"`' + (digest ?
            ', and `"digest"` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`bh_info`',
        sig: 'bh_info : unit -> transfer_info option',
        returns: 'transfer_info option',
        desc: 'What the server said of this slot\'s last completed transfer: `ti_status`, ' +
          '`ti_name`, `ti_size`, `ti_type`, `ti_etag`, `ti_digest` and `ti_range`, each ' +
          'where it said it.',
      },
      stream: {
        name: '`bh_stream`',
        sig: 'bh_stream : ' + sig('unit', 'binary_reader'),
        returns: 'binary_reader',
        desc: 'The content as it arrives, one chunk in memory: `br_read ()` answers ' +
          '`Some chunk` until `None`, with `br_info` and `br_cancel`. The operation completes ' +
          'at the headers; the last read verifies the length and the digest. Options as ' +
          '`bh_bytes`.',
      },
      open: {
        name: '`bh_open`',
        sig: 'bh_open : ' + sig('unit', 'binary_reader'),
        returns: 'binary_reader',
        desc: 'The same reader as `bh_stream`.',
      },
      pipe: {
        name: '`bh_pipe`',
        sig: 'bh_pipe : ' + sig('binary_sink', 'entity_obj'),
        returns: 'entity_obj',
        desc: 'Copies the content into a sink: `Sink_fn f`, called per chunk, or ' +
          '`Sink_channel oc`, a channel the caller opened.',
      },
      save: {
        name: '`bh_save`',
        sig: 'bh_save : ' + sig('string', 'entity_obj'),
        returns: 'entity_obj',
        desc: 'Writes the content to a temporary file beside the path, moved into place when ' +
          'whole. An existing file is kept unless `("overwrite", Bool true)`.' + (resumes ?
          ' `bh_save_resume path token` takes the token as its record.' : ''),
      },
      saveInto: {
        name: '`bh_save_into`',
        sig: 'bh_save_into : ' + sig('string', 'entity_obj'),
        returns: 'entity_obj',
        desc: 'As `bh_save`, into the directory under the server\'s file name made safe, ' +
          'else the `"name"` option.',
      },
      token: {
        name: '`bh_token`',
        sig: 'bh_token : unit -> resume_token option',
        returns: 'resume_token option',
        desc: 'The resume token of this slot\'s last download kept partial, as plain data, ' +
          'if any.',
      },
    },
  }
}


function sessionMethods(): FileLang['session'] {
  return {
    send: {
      name: '`send`',
      sig: 'send : ?opts:value -> ?ctrl:value -> entity_obj -> binary_source -> entity_obj',
      returns: 'entity_obj',
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and returns the entity. The control takes the ' +
        'handle\'s `"signal"` and `"progress"`.',
    },
    token: {
      name: '`token`',
      sig: 'token : entity_obj -> session_token',
      returns: 'session_token',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
    },
    resume: {
      name: '`resume`',
      sig: 'resume : entity_obj -> session_token -> entity_obj',
      returns: 'entity_obj',
      desc: 'A new instance of the entity, ready to `send` from the token\'s offset. A token ' +
        'for another entity or dialect, or a malformed one, fails with `binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(ent: any, eVar: string, opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const mod = moduleOf(ent)
  const items = fileIdentity(ent, 'create', 'call')
    .map((it) => 'size' === it.name ? { ...it, code: '(Num 4.)' } : it)
  return opened +
    'let content = Sdk_binary.bytes ' + BYTES + '\n' +
    'let ' + eVar + ' = (Sdk_client.' + ocamlVarName(ent.name) + ' client Noval).e_create (' + valueMap(items) + ') Noval\n\n' +
    'let sent : entity_obj =\n' +
    '  try ' + mod + '.send ' + eVar + ' content\n' +
    '  with Sdk_error_exc _ ->\n' +
    '    let token = ' + mod + '.token ' + eVar + ' in\n' +
    '    ' + mod + '.send (' + mod + '.resume ' + eVar + ' token) content'
}


export {
  fileLang,
}
