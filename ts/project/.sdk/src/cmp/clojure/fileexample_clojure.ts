import {
  canonScalarKey, entityIdField, entitySlots, slotMedia, matchExampleItems, requestExampleItems,
  fileMethods, entitySession, fileExampleVarName, fact, optionPath,
} from '@voxgig/sdkgen'

import type { FileLang } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { cljOptions, cljString, quickOptions } from './utility_clojure'

import { LANG } from './Language_clojure'


// The names the file examples bind or call beside the entity's own variable.
const LOCALS = ['byte-array', 'client', 'content', 'e', 'file', 'head', 'info', 'require', 'token']


type Item = { name: string, code: string }


function cljLit(type: any, placeholder: string): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'nil'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return '(vs/jt)'
  if ('OBJECT' === k) return '(vs/jm)'
  return cljString(placeholder)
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
      code: cljLit(it.type, it.name === idF ? ent.name + '_id' : it.name),
    }))
}


function structMap(items: Item[]): string {
  return '(vs/jm' + items.map((it) => ' ' + cljString(it.name) + ' ' + it.code).join('') + ')'
}


// Every namespace a file example calls, so a block stands on its own.
function requires(ent: any, more: string[] = []): string {
  return '(require \'[sdk.api :as api]\n' +
    ['\'[sdk.entity.' + ent.name + ' :as e-' + ent.name + ']', ...more, '\'[voxgig.struct :as vs])']
      .map((line) => '         ' + line).join('\n') + '\n\n'
}


// The entity's files as this target's reference and README show them.
function fileLang(model: any, ent: any, target: any): FileLang {
  const { feature, plugins } = fileMethods(model, target)
  const slots = entitySlots(ent)
  const eVar = fileExampleVarName(ent.name, LANG, LOCALS)
  const ns = 'e-' + ent.name
  const handle = (slot: string) =>
    '(' + ns + '/binary ' + eVar + ('' === slot ? '' : ' ' + cljString(slot)) + ')'
  // What the page's first example shows of the credential.
  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const own: [string, any][] = [['feature.binary.active', 'true']]
  const options = quickOptions(model, target, showKey, showSecret, own, ['binary'])
  const opened = feature ? '(def client (api/make-sdk ' +
    cljOptions(options, own.length < options.length ? '                           ' : undefined) + '))\n' : ''
  const buffer = optionPath(model, 'limit.buffer')
  const within = null == buffer ? '' : ', within `' + buffer + '`'
  const digest = plugins.includes('digest')
  const H = '\'[sdk.codec.handle :as handle]'

  const reader = slots.find((s: any) => null != s.read)
  const writer = slots.find((s: any) => null != s.write)

  const matched = null == reader ? '' : opened +
    '(def ' + eVar + ' (api/' + ent.name + ' client nil))\n' +
    '((:match-set ' + eVar + ') ' + structMap(fileIdentity(ent, String(reader.read), 'read')) + ')\n\n' +
    '(def file ' + handle(reader.name) + ')\n'

  const read = null == reader ? undefined : requires(ent, [H]) + matched +
    (feature ?
      '(def head (handle/bytes file {:range {:start 0 :length 4}}))\n' +
      '(def info (handle/info file))' :
      '(def content (handle/bytes file))')

  const writeType = null == writer ? undefined : slotMedia(ent, writer).write
  const write = null == writer ? undefined : requires(ent, [H]) + opened +
    '(def ' + eVar + ' (api/' + ent.name + ' client nil))\n' +
    '((:data-set ' + eVar + ') ' + structMap(fileIdentity(ent, String(writer.write), 'write')) + ')\n\n' +
    '(handle/put ' + handle(writer.name) + '\n' +
    '            (api/binary-bytes (byte-array [1 2 3 4])' +
    (null == writeType ? '' : ' {:type ' + cljString(writeType) + '}') + ')' +
    (feature && digest ? '\n            {:digest "sha-256"}' : '') + ')'

  const path = cljString(ent.name + '.bin')
  const resume = null == reader ? undefined : requires(ent, [H, '\'[sdk.core :as core]']) + matched + '\n' +
    '(try\n' +
    '  (handle/save file ' + path + ' {:keepPartial true})\n' +
    '  (catch clojure.lang.ExceptionInfo e\n' +
    '    (let [token (:resume (core/ex->sdk e))]\n' +
    '      (when (nil? token) (throw e))\n' +
    '      (handle/save file ' + path + ' {:resume token}))))'

  return {
    fence: 'clojure',
    data: '`((:data-get ent))`',
    handle,
    control: 'The options, `opts`, and the control, `ctrl`, are maps, and both may be left off. ' +
      'The control takes the caller\'s `:signal`: a function of no arguments answering `true` ' +
      'once the call is cancelled' + (feature ?
        '; and a `:progress` function of one map, called with `"slot"`, `"direction"`, ' +
        '`"count"`, `"total"`, `"attempt"` and `"restarted"` at most every 100 ms and once ' +
        'at the end.' : '.'),
    read,
    write,
    resumeOption: {
      keep: '`{:keepPartial true}`',
      resume: '`:resume`',
      error: '`(:resume (core/ex->sdk e))`',
    },
    resume,
    session: sessionMethods(ns),
    sessionExample: sessionExample(ent, eVar, ns, opened),
    methods: {
      bytes: {
        name: '`handle/bytes`',
        sig: '(handle/bytes h opts ctrl)',
        returns: 'byte array',
        desc: feature ?
          'The content, whole or one `:range` (`{:start 0 :length 4}` or `{:last 4}`)' + within +
          '. Options: `:range`, `:acceptWhole`, `:ifMatch`.' :
          'The whole content' + within + '.',
      },
      put: {
        name: '`handle/put`',
        sig: '(handle/put h source opts ctrl)',
        returns: 'entity',
        desc: 'Sends a source as the content, and returns the entity.' + (feature ?
          ' Options: `:ifMatch`, `:ifNoneMatch`' + (digest ?
            ', and `:digest` (`"sha-256"` or `"sha-512"`).' : '.') : ''),
      },
      info: {
        name: '`handle/info`',
        sig: '(handle/info h)',
        returns: 'map or nil',
        desc: 'What the server said of this slot\'s last completed transfer: `"status"`, ' +
          '`"name"`, `"size"`, `"type"`, `"etag"`, `"digest"` and `"range"`, each where it said it.',
      },
      stream: {
        name: '`handle/stream`',
        sig: '(handle/stream h opts ctrl)',
        returns: 'lazy seq of byte arrays',
        desc: 'The content as it arrives, one chunk in memory; the seq\'s metadata holds ' +
          '`:info` and `:cancel` functions. The operation completes at the headers; the last ' +
          'read verifies the length and the digest. Options as `handle/bytes`.',
      },
      open: {
        name: '`handle/open`',
        sig: '(handle/open h opts ctrl)',
        returns: 'lazy seq of byte arrays',
        desc: 'The same reader as `handle/stream`.',
      },
      pipe: {
        name: '`handle/pipe`',
        sig: '(handle/pipe h sink opts ctrl)',
        returns: 'entity',
        desc: 'Copies the content into a function called per chunk, or an `OutputStream`.',
      },
      save: {
        name: '`handle/save`',
        sig: '(handle/save h path opts ctrl)',
        returns: 'entity',
        desc: 'Writes the content to a temporary file beside `path`, moved into place when ' +
          'whole. An existing file is kept unless `:overwrite true`.',
      },
      saveInto: {
        name: '`handle/save-into`',
        sig: '(handle/save-into h dir opts ctrl)',
        returns: 'entity',
        desc: 'As `handle/save`, into `dir` under the server\'s file name made safe, else the ' +
          '`:name` option.',
      },
      token: {
        name: '`handle/token`',
        sig: '(handle/token h)',
        returns: 'map or nil',
        desc: 'The resume token of this slot\'s last download kept partial, as plain data, ' +
          'if any.',
      },
    },
  }
}


function sessionMethods(ns: string): FileLang['session'] {
  return {
    send: {
      name: '`' + ns + '/send`',
      sig: '(' + ns + '/send ent source opts ctrl)',
      returns: 'entity',
      desc: 'Sends a source from the offset the server holds, in appends of at most the ' +
        'feature\'s `session.chunk` bytes, and returns the entity. The control takes the ' +
        'handle\'s `:signal` and `:progress`.',
    },
    token: {
      name: '`' + ns + '/token`',
      sig: '(' + ns + '/token ent)',
      returns: 'map',
      desc: 'Plain data that resumes this session in another client or process: the entity, ' +
        'its match, the offset, the size, and the session URL where the server gave one. It is ' +
        'a capability, registered as a secret.',
    },
    resume: {
      name: '`' + ns + '/resume`',
      sig: '(' + ns + '/resume ent token)',
      returns: 'entity',
      desc: 'A new instance of the entity, ready to send from the token\'s offset. A token ' +
        'for another entity or dialect, or a malformed one, fails with `binary_resume_invalid`.',
    },
  }
}


// A session opened by its create, sent, and on failure resumed from its token.
function sessionExample(ent: any, eVar: string, ns: string, opened: string): string | undefined {
  if (null == entitySession(ent) || null == ent.op?.create) {
    return undefined
  }
  const items = fileIdentity(ent, 'create', 'call')
    .map((it) => 'size' === it.name ? { ...it, code: '4' } : it)
  return requires(ent) + opened +
    '(def content (api/binary-bytes (byte-array [1 2 3 4])))\n' +
    '(def ' + eVar + ' (' + ns + '/create (api/' + ent.name + ' client nil) ' + structMap(items) + ' nil))\n\n' +
    '(try\n' +
    '  (' + ns + '/send ' + eVar + ' content)\n' +
    '  (catch clojure.lang.ExceptionInfo _\n' +
    '    (let [token (' + ns + '/token ' + eVar + ')]\n' +
    '      (' + ns + '/send (' + ns + '/resume ' + eVar + ' token) content))))'
}


export {
  fileLang,
}
