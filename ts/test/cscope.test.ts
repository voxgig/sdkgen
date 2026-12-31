import { test, describe, before } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Path from 'node:path'
import Fs from 'node:fs'

import { SCAFFOLD, generateFiles, makeModel, makeRoot } from './generateharness'
import { CODEC_MODEL, SESSION_MODEL } from './codeccases'


type Files = Record<string, string>

// A source of a c SDK records what it is handed in the scope of the call that
// runs (core/scope.h), and core/scope_names.h names each function whose answer
// is recorded so. One that answers a value or an error and has no name there
// leaks, or frees what a program was given.

// Those with no name there, for its caller's sake.
const UNSCOPED: Record<string, string[]> = {
  // Its caller owns the reference, inside a call as well.
  owned: ['binary_signal', 'cancel_signal', 'codec_encode_form', 'codec_encode_multipart', 'codec_read_raw',
    'entity_data', 'entity_matchv', 'entity_stream', 'make_config', 'make_entityspec', 'make_optspec',
    'sdk_direct', 'sdk_graphql', 'sdk_prepare', 'test_slots', 'unsupported_op'],
  // Another holds what it answers.
  borrowed: ['entity_run_op', 'option_auth_scheme', 'option_auth_set', 'option_declared_scheme',
    'option_declared_set', 'shared_config', 'shared_entityspec', 'shared_optspec', 'to_map'],
}

const STRUCT_BORROWED = ['voxgig_list_get', 'voxgig_lookup', 'voxgig_map_get', 'voxgig_map_get_n',
  'voxgig_map_val_at']

// The sources that define both forms of the functions named, and the one that
// counts the references of the values it copies itself.
const RAW = ['core/error.c', 'core/helpers.c', 'core/ring.c', 'core/scope.c']

const OTHERS = /^(tests\/|feature\/(hmac\/sha256|secrets\/(plugin|plugins|sekreto)\/)|utility\/(struct|tls)\/)/

const code = (text: string) => text.replace(/\/\*[^]*?\*\/|\/\/.*$|"(?:\\.|[^"\\\n])*"/gm, (m) =>
  m.replace(/[^\n]/g, ' '))

const answering = (text: string): string[] =>
  [...code(text).matchAll(/^(?:voxgig_value|PNError)\s*\*\s*(\w+)\(/gm)].map((m) => m[1])

const renamed = (text: string, form: string): string[] =>
  [...text.matchAll(/^#define (\w+) (\w+)$/gm)].filter((m) => form + m[1] === m[2]).map((m) => m[1])


// The variables that all threads of a program share: not a constant, nor a table of constant texts.
const STATIC = /^[ \t]*static\b([^=;(){}]*)[=;]/gm

const shared = (files: Files): string[] =>
  Object.keys(files).filter((path) => !OTHERS.test(path)).sort().flatMap((path) =>
    [...code(files[path]).matchAll(STATIC)].map(([, text]) => text.split('['))
      .filter(([head, size]) => !/\b(_Atomic|_Thread_local)\b/.test(head) &&
        !/\bconst\b/.test(null == size ? head.split('*').pop()! : head))
      .map(([head]) => path + ': ' + head.trimEnd().split(/\W+/).pop()))


function findings(files: Files): string[] {
  const own = Object.keys(files).filter((path) => !OTHERS.test(path)).sort()
  const scoped = new Set(renamed(files['core/scope_names.h'], 'scoped_'))
  const struct = [...new Set(Object.keys(files).filter((path) => /^utility\/struct\/\w+\.h$/.test(path))
    .flatMap((path) => answering(files[path])))].sort()
  const found: string[] = []

  const unscoped = Object.values(UNSCOPED).flat()
  const stream = /^\w+_stream$/
  const headers = own.filter((path) => path.endsWith('.h') && !['core/noted.h', 'core/scope.h'].includes(path))
  const declared = new Set(headers.flatMap((path) => answering(files[path])))
  for (const path of headers) {
    for (const name of answering(files[path])) {
      if (scoped.has(name) || unscoped.includes(name) || ('core/api.h' === path && stream.test(name))) continue
      found.push(path + ': core/scope_names.h does not name ' + name)
    }
  }
  for (const name of unscoped) {
    if (!declared.has(name)) found.push('UNSCOPED: no header declares ' + name)
  }

  const calls = new RegExp('(\\bv_own\\(\\s*)?\\b(' + [...scoped, ...struct].join('|') + ')\\(', 'g')
  for (const path of own.filter((path) => path.endsWith('.c') && !RAW.includes(path))) {
    const text = code(files[path])
    const made = [...text.matchAll(calls)]
    const includes = /^#include "(?:[\w/]*\/)?(?:scope|entity_base|BinaryFeature)\.h"/m.test(files[path])
    if (0 < made.length && !includes) found.push(path + ': calls ' + made[0][2] + ' without core/scope.h')
    for (const [, kept, name] of made) {
      if (scoped.has(name) || STRUCT_BORROWED.includes(name) || null != kept) continue
      found.push(path + ': nothing records what ' + name + ' answers')
    }
  }

  const makes = struct.filter((name) => /^voxgig_(new_\w+|clone|parse_json\w*)$/.test(name))
  const noted = renamed(files['core/noted.h'], 'noted_')
  const shells = [...files['core/scope.c'].matchAll(/^V_NOTED\((\w+),/gm)].map((m) => m[1])
  for (const name of makes) {
    if (!noted.includes(name)) found.push('core/noted.h: does not name ' + name)
    if (!shells.includes(name)) found.push('core/scope.c: no V_NOTED for ' + name)
  }

  return found
}


describe('c sources record what they are handed', () => {
  let files: Files = {}

  before(async () => {
    const features = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
      .filter((f) => f.endsWith('.aontu') && 'feature-index.aontu' !== f).map((f) => f.replace(/\.aontu$/, ''))
    const all = await generateFiles(makeModel(['c'], undefined, CODEC_MODEL + SESSION_MODEL, features), makeRoot())
    files = Object.fromEntries(Object.entries(all).filter(([path]) => path.startsWith('c/'))
      .map(([path, text]) => [path.slice(2), text]))
  })

  test('each function that answers a value is named, or excepted', () => {
    ok(60 < Object.keys(files).filter((path) => path.endsWith('.c')).length, 'too few c sources were generated')
    deepStrictEqual(findings(files), [])
  })

  test('threads share no variable that a call writes', () => {
    // Pinned, so what a thread writes there is what it holds.
    deepStrictEqual(shared(files), ['core/scope.c: noval'])
    const written = { 'utility/make_url.c': '  static char upper[16];\n  static const char* last = NULL;\n' }
    deepStrictEqual(shared(written), ['utility/make_url.c: upper', 'utility/make_url.c: last'])
  })

  const WRONG: [string, string, (text: string) => string, string][] = [
    ['a function of a header with no name there', 'core/sdk.h',
      (text) => text + '\nvoxgig_value* fresh_answer(Context* ctx);\n', 'core/sdk.h: core/scope_names.h does not name fresh_answer'],
    ['a struct call nobody records', 'feature/audit.c',
      (text) => text + '\nstatic void lost(voxgig_value* v) { voxgig_slice(v, 0, 1, false); }\n',
      'feature/audit.c: nothing records what voxgig_slice answers'],
    ['a source that includes sdk.h alone', 'utility/make_url.c',
      (text) => text.replace('#include "scope.h"', '#include "sdk.h"'), 'utility/make_url.c: calls '],
    ['a constructor the struct library gains', 'utility/struct/value.h',
      (text) => text + '\nvoxgig_value* voxgig_new_tree(void);\n', 'core/noted.h: does not name voxgig_new_tree'],
  ]

  for (const [what, path, edit, finding] of WRONG) {
    test('reports ' + what, () => {
      const edited = { ...files, [path]: edit(files[path]) }
      ok(edited[path] !== files[path], 'the edit changed nothing')
      const found = findings(edited)
      ok(found.some((line) => line.startsWith(finding)), 'found only: ' + found.join('; '))
    })
  }
})
