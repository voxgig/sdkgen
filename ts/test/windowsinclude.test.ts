import { test, describe } from 'node:test'
import { ok, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'
import Module from 'node:module'

import { Aontu } from 'aontu'


// The real fs reaches aontu as `opts.fs`, so the include resolver uses
// POSIX path rules, and a native win32 path has no POSIX directory.
const UPSTREAM =
  '#433: @tabnas/multisource makeFileResolver picks POSIX paths for any ' +
  'injected fs, including the real one @voxgig/model passes'

const SDK_MODEL = '@"./api/api-info.aontu"\nname: "demo"\n'
const API_INFO = 'main: kit: info: title: "Demo"\n'


describe('windows include', () => {

  test('a relative include resolves from the including file when the real fs is injected',
    { todo: 'win32' === process.platform && UPSTREAM }, () => {
      const root = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-433-'))
      try {
        const model = Path.join(root, '.sdk', 'model')
        Fs.mkdirSync(Path.join(model, 'api'), { recursive: true })
        const path = Path.join(model, 'sdk.aontu')
        Fs.writeFileSync(path, SDK_MODEL)
        Fs.writeFileSync(Path.join(model, 'api', 'api-info.aontu'), API_INFO)

        const errs: any[] = []
        const out = new Aontu().generate(SDK_MODEL, { path, fs: { ...Fs }, errs } as any)
        strictEqual(errs.length, 0, errs.map((e: any) => e?.message ?? e).join('\n'))
        strictEqual(out.main.kit.info.title, 'Demo')
      }
      finally {
        Fs.rmSync(root, { recursive: true, force: true })
      }
    })


  test('the file resolver keeps win32 rules for a native path on an injected fs',
    { todo: UPSTREAM }, () => {
      const resolver = winResolver()
      const W = Path.win32
      const sdk = 'C:\\proj\\.sdk\\model\\sdk.aontu'
      const info = 'C:\\proj\\.sdk\\model\\api\\api-info.aontu'
      const files: Record<string, string> = { [sdk]: SDK_MODEL, [info]: API_INFO }
      const fs = {
        statSync: (p: string) => {
          const k = W.resolve(p)
          if (null != files[k]) return { isFile: () => true }
          if (Object.keys(files).some((f) => f.startsWith(k + '\\'))) return { isFile: () => false }
          throw Object.assign(new Error('ENOENT: ' + p), { code: 'ENOENT' })
        },
        readFileSync: (p: string) => {
          const k = W.resolve(p)
          if (null != files[k]) return files[k]
          throw Object.assign(new Error('ENOENT: ' + p), { code: 'ENOENT' })
        },
      }
      const res = resolver('./api/api-info.aontu', { path: sdk }, null,
        { meta: { fs, multisource: { path: sdk } } })
      ok(res.found, 'searched: ' + res.search.join(', '))
      strictEqual(res.full, info)
    })
})


// The resolver as Windows loads it.
function winResolver() {
  const file = require.resolve('@tabnas/multisource/resolver/file',
    { paths: [require.resolve('aontu')] })
  const M: any = Module
  const load = M._load
  M._load = function (req: string, parent: any, ...rest: any[]) {
    if (('node:path' === req || 'path' === req) && file === parent?.filename) {
      return Path.win32
    }
    return load.call(this, req, parent, ...rest)
  }
  const cached = require.cache[file]
  delete require.cache[file]
  try {
    return require(file).makeFileResolver((s: any) => s)
  }
  finally {
    M._load = load
    if (cached) require.cache[file] = cached
    else delete require.cache[file]
  }
}
