import {
  entityIdField, entitySlots, slotMedia, matchExampleItems, requestExampleItems, fileMethods,
  entitySession, fileExampleVarName, fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { cIdent, cVarName, cString, cLit, cOptions, quickOptions } from './utility_c'

import { LANG } from './Language_c'


// The names the file examples declare or call beside the entity's own variable.
const LOCALS = [
  'binary_bytes', 'binary_handle_bytes', 'binary_handle_info', 'binary_handle_put',
  'binary_handle_save', 'binary_handle_save_resume', 'binary_session_token_free', 'client',
  'cmap', 'content', 'created', 'err', 'failed', 'fprintf', 'free', 'handle', 'head', 'info',
  'len', 'printf', 'resumed', 'size_t', 'source', 'stderr', 'token', 'uint8_t', 'v_bool',
  'v_int', 'v_list', 'v_map', 'v_null', 'v_num', 'v_str', 'written',
]


// The record a file example addresses: what a slot's read is matched by, its
// write is sent with, or a call takes, as the pairs of a cmap. A handle sends
// no header and no cookie from it.
function fileIdentity(ent: any, op: string, way: 'read' | 'write' | 'call'): string[] {
  const idF = entityIdField(ent)
  const items = ('read' === way ? matchExampleItems(ent, op, idF) :
    requestExampleItems(ent, op).filter((it: any) => !it.optional || it.name === idF))
    .filter((it: any) => 'call' === way || null == it.wire)
  return items
    .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    .map((it: any) => cString(it.name) + ', ' +
      ('size' === it.name && 'create' === op && null != entitySession(ent) ? 'v_int(4)' :
        cLit(it.type, it.name === idF ? ent.name + '_id' : it.name)))
}


function cmapOf(pairs: string[]): string {
  return 0 === pairs.length ? 'v_map()' : 'cmap(' + pairs.length + ', ' + pairs.join(', ') + ')'
}


const FAIL = '    fprintf(stderr, "%s\\n", err->msg);\n'

const INCLUDES = '#include <stdio.h>\n#include <stdlib.h>\n#include "core/api.h"\n\n'


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const Name = model.const.Name
  const ident = cIdent(model)
  const slots = entitySlots(ent)
  const fn = cVarName(ent.name)
  const evar = fileExampleVarName(ent.name, LANG, LOCALS)
  const handle = (slot: string) => fn + '_binary(' + evar + ', ' +
    ('' === slot ? 'NULL' : cString(slot)) + ')'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'v_bool(true)']]
  const options = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = feature ?
    'PNError* err = NULL;\n' +
    Name + 'SDK* client = ' + ident + '_sdk_new(' + cOptions(options) + ', &err);\n' : ''
  // getenv() is in <stdlib.h>, which the page need not show elsewhere.
  const opening = (feature && showKey ? INCLUDES : '') + opened
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const instance = 'Entity* ' + evar + ' = ' + ident + '_' + fn + '(client, NULL);\n'
  const digest = plugins.includes('digest')

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const read = null == reader ? undefined :
    INCLUDES + opened + instance +
    evar + '->vt->matchv(' + evar + ', ' +
    cmapOf(fileIdentity(ent, String(reader.read), 'read')) + ');\n\n' +
    'BinaryHandle handle = ' + handle(reader.name) + ';\n' +
    'size_t len = 0;\n' +
    (feature ?
      'uint8_t* head = binary_handle_bytes(&handle,\n' +
      '    cmap(1, "range", cmap(2, "start", v_int(0), "length", v_int(4))), NULL, &len, &err);\n' +
      'if (NULL == head) {\n' + FAIL + '    return;\n}\n' +
      'BinaryInfo info;\n' +
      'if (binary_handle_info(&handle, &info, NULL)) {\n' +
      '    printf("%zu bytes of %lld, %s\\n", len, (long long)info.total, info.type);\n' +
      '}\n' +
      'free(head);' :
      'uint8_t* content = binary_handle_bytes(&handle, NULL, NULL, &len, &err);\n' +
      'if (NULL == content) {\n' + FAIL + '    return;\n}\n' +
      'printf("%zu bytes\\n", len);\n' +
      'free(content);')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : opening + instance +
    evar + '->vt->data(' + evar + ', ' +
    cmapOf(fileIdentity(ent, String(writer.write), 'write')) + ');\n\n' +
    'static const uint8_t content[] = {1, 2, 3, 4};\n' +
    'BinaryHandle handle = ' + handle(writer.name) + ';\n' +
    'Entity* written = binary_handle_put(&handle,\n' +
    '    binary_bytes(content, sizeof(content), NULL, ' +
    (null == writeType ? 'NULL' : cString(writeType)) + '),\n' +
    '    ' + (feature && digest ? 'cmap(1, "digest", v_str("sha-256"))' : 'NULL') +
    ', NULL, &err);\n' +
    'if (NULL == written) {\n' + FAIL + '}'

  const file = cString(ent.name + '.bin')
  const resume = null == reader ? undefined : opening + instance +
    evar + '->vt->matchv(' + evar + ', ' +
    cmapOf(fileIdentity(ent, String(reader.read), 'read')) + ');\n\n' +
    'BinaryHandle handle = ' + handle(reader.name) + ';\n' +
    'if (NULL == binary_handle_save(&handle, ' + file + ',\n' +
    '        cmap(1, "keepPartial", v_bool(true)), NULL, &err)) {\n' +
    '    PNError* failed = err;\n' +
    '    if (NULL == failed->resume) {\n' +
    '        fprintf(stderr, "%s\\n", failed->msg);\n' +
    '        return;\n' +
    '    }\n' +
    '    if (NULL == binary_handle_save_resume(&handle, ' + file + ', failed->resume,\n' +
    '            NULL, NULL, &err)) {\n' +
    '        fprintf(stderr, "%s\\n", err->msg);\n' +
    '        return;\n' +
    '    }\n' +
    '}'

  const h = 'BinaryHandle* h, '
  const tail = 'voxgig_value* opts, voxgig_value* ctrl, PNError** err'

  return {
    fence: 'c',
    data: '`vt->data`',
    handle,
    control: '`opts` and the control, `ctrl`, are maps, each `NULL` for none; `ctrl` takes ' +
      'the caller\'s `signal`, made by `binary_signal(&flag)`' + (feature ?
      ', and `progress`, a function value called with `{ slot, direction, count, total, ' +
      'attempt, restarted }` at most every 100 ms and once at the end.' : '.'),
    read,
    write,
    resumeOption: {
      keep: '`"keepPartial"` set to `v_bool(true)` in `opts`',
      call: '`binary_handle_save_resume(h, path, token, opts, ctrl, &err)`',
      error: 'the `PNError`\'s `resume` field',
    },
    resume,
    session: sessionMethods(fn),
    sessionExample: sessionExample(ent, evar, fn, ident, opening),
    methods: {
      bytes: {
        name: '`binary_handle_bytes()`',
        sig: 'binary_handle_bytes(' + h + 'voxgig_value* opts, voxgig_value* ctrl, size_t* len, ' +
          'PNError** err)',
        returns: 'uint8_t*',
        desc: (feature ?
          'The content, whole or one `range` (`{ start, length }` or `{ last }`)' + within +
          '. Options: `range`, `acceptWhole`, `ifMatch`.' :
          'The whole content' + within + '.') +
          ' Malloc\'d, `*len` bytes, the caller\'s to `free`; `NULL` with `*err` set on failure.',
      },
      put: {
        name: '`binary_handle_put()`',
        sig: 'binary_handle_put(' + h + 'BinarySource source, ' + tail + ')',
        returns: 'Entity*',
        desc: 'Sends a source as the content, and returns the entity, or `NULL` with `*err` set ' +
          'on failure. The source\'s bytes are borrowed for the call.' + (feature ?
          ' Options: `ifMatch`, `ifNoneMatch`' + (digest ?
            ', and `digest` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`binary_handle_info()`',
        sig: 'binary_handle_info(' + h + 'BinaryInfo* out, PNError** err)',
        returns: 'bool',
        desc: 'Copies into `*out` what the server said of this slot\'s last completed transfer: ' +
          '`status`, `name`, `size`, `type`, `etag`, `digest` and the range (`ranged`, `start`, ' +
          '`end`, `total`), each where it said it; `false` when there is none. `err` may be `NULL`.',
      },
      stream: {
        name: '`binary_handle_stream()`',
        sig: 'binary_handle_stream(' + h + tail + ')',
        returns: 'BinaryReadStream*',
        desc: 'The content as it arrives, one chunk in memory: `binary_read_stream_read` reads it, ' +
          '`binary_read_stream_info` and `binary_read_stream_cancel` answer for it, and the caller ' +
          'frees it with `binary_read_stream_free`. The operation completes at the headers; the ' +
          'last read verifies the length and the digest. Options as `binary_handle_bytes()`.',
      },
      open: {
        name: '`binary_handle_open()`',
        sig: 'binary_handle_open(' + h + tail + ')',
        returns: 'BinaryReadStream*',
        desc: 'The same reader as `binary_handle_stream()`.',
      },
      pipe: {
        name: '`binary_handle_pipe()`',
        sig: 'binary_handle_pipe(' + h + 'BinarySinkFn sink, void* user, ' + tail + ')',
        returns: 'Entity*',
        desc: 'Hands the content to `sink(user, chunk, len)` a chunk at a time, each chunk borrowed ' +
          'for the call; a non-zero answer stops the transfer.',
      },
      save: {
        name: '`binary_handle_save()`',
        sig: 'binary_handle_save(' + h + 'const char* path, ' + tail + ')',
        returns: 'Entity*',
        desc: 'Writes the content to a temporary file beside `path`, moved into place when ' +
          'whole. An existing file is kept unless `overwrite` is true.',
      },
      saveInto: {
        name: '`binary_handle_save_into()`',
        sig: 'binary_handle_save_into(' + h + 'const char* dir, ' + tail + ')',
        returns: 'Entity*',
        desc: 'As `binary_handle_save()`, into `dir` under the server\'s file name made safe, ' +
          'else the `name` option.',
      },
      token: {
        name: '`binary_handle_token()`',
        sig: 'binary_handle_token(' + h + 'PNError** err)',
        returns: 'BinaryResumeToken*',
        desc: 'The resume token of this slot\'s last download kept partial, as plain data, ' +
          'if any: a copy the caller frees with `binary_resume_token_free`, else `NULL`. ' +
          '`binary_handle_save_resume(h, path, token, opts, ctrl, &err)` continues the download ' +
          'from it; the token is borrowed.',
      },
    },
  }
}


function sessionMethods(fn: string): FileLang['session'] {
  return {
    send: {
      name: '`' + fn + '_send()`',
      sig: fn + '_send(Entity* e, BinarySource source, voxgig_value* opts, voxgig_value* ctrl, ' +
        'PNError** err)',
      returns: 'Entity*',
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and returns the entity, or `NULL` with `*err` set. ' +
        'The control is the handle\'s: `signal` and `progress`.',
    },
    token: {
      name: '`' + fn + '_token()`',
      sig: fn + '_token(Entity* e, PNError** err)',
      returns: 'BinarySessionToken*',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret. The caller frees it with ' +
        '`binary_session_token_free`.',
    },
    resume: {
      name: '`' + fn + '_resume()`',
      sig: fn + '_resume(Entity* e, const BinarySessionToken* token, PNError** err)',
      returns: 'Entity*',
      desc: 'A new instance of the entity, ready to send from the token\'s offset; the token ' +
        'is borrowed. A token for another entity or dialect, or a malformed one, fails with ' +
        '`binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(ent: any, evar: string, fn: string, ident: string,
  opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const acc = ident + '_' + fn
  return opened +
    'static const uint8_t content[] = {1, 2, 3, 4};\n' +
    'BinarySource source = binary_bytes(content, sizeof(content), NULL, NULL);\n' +
    'Entity* ' + evar + ' = ' + acc + '(client, NULL);\n' +
    'Entity* created = ' + evar + '->vt->create(' + evar + ', ' +
    cmapOf(fileIdentity(ent, 'create', 'call')) + ', NULL, &err);\n' +
    'if (NULL == created) {\n' + FAIL + '    return;\n}\n\n' +
    'if (NULL == ' + fn + '_send(created, source, NULL, NULL, &err)) {\n' +
    '    BinarySessionToken* token = ' + fn + '_token(created, &err);\n' +
    '    if (NULL == token) {\n' +
    '        fprintf(stderr, "%s\\n", err->msg);\n' +
    '        return;\n' +
    '    }\n' +
    '    Entity* resumed = ' + fn + '_resume(' + acc + '(client, NULL), token, &err);\n' +
    '    binary_session_token_free(token);\n' +
    '    if (NULL == resumed || NULL == ' + fn + '_send(resumed, source, NULL, NULL, &err)) {\n' +
    '        fprintf(stderr, "%s\\n", err->msg);\n' +
    '    }\n' +
    '}'
}


export {
  fileLang,
}
