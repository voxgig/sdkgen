import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'


// `param` takes a parameter record, never a name: a lookup by name is
// `paramValue(ctx, point, key)`.

const SDK = Path.join(__dirname, '..', 'project', '.sdk')
const TREES = [Path.join(SDK, 'tm'), Path.join(SDK, 'src', 'cmp')]


// The callee in each target's spelling, then the context argument, then a
// string literal, bare or wrapped in the target's value constructor.
const CALLEE = String.raw`(?:\bparam(?:_util)?|\bu_param|\bParam|ProjectNameParam::call|\(core/uget \w+ :param\))(?!\w)`
const ARGS = String.raw`(?:\.(?:apply|call)|\})?\s*(?:->)?\s*\(?\s*&?\$?\w*ctx\w*\s*,?\s*(?:\(?(?:Str|[\w.:&]*)\s*\(?\s*)?['"]`
const STRING_CALL = new RegExp(CALLEE + ARGS)


// The targets whose sources still name a parameter, each with exactly the
// files that do. An entry that differs from what the target holds fails, so
// the list shrinks as each target moves to paramValue.
const PENDING: Record<string, { files: string[], reason: string }> = {
  c: { files: ['feature/test.c', 'tests/primary_utility_test.c'],
    reason: 'the test feature and the primary utility suite look up the id by name' },
  clojure: { files: ['src/sdk/features.clj'], reason: 'the test feature looks up the id by name' },
  cpp: { files: ['feature/test.hpp'], reason: 'the test feature looks up the id by name' },
  csharp: { files: ['feature/TestFeature.cs'], reason: 'the test feature looks up the id by name' },
  elixir: { files: ['lib/projectname/feature/test.ex'], reason: 'the test feature looks up the id by name' },
  go: { files: ['feature/test_feature.go'], reason: 'the test feature looks up the id by name' },
  java: { files: ['feature/TestFeature.java'], reason: 'the test feature looks up the id by name' },
  kotlin: { files: ['feature/TestFeature.kt'], reason: 'the test feature looks up the id by name' },
  lua: { files: ['feature/test_feature.lua'], reason: 'the test feature looks up the id by name' },
  ocaml: { files: ['sdk_features.ml'], reason: 'the test feature looks up the id by name' },
  perl: { files: ['feature/test_feature.pm'], reason: 'the test feature looks up the id by name' },
  php: { files: ['feature/TestFeature.php'], reason: 'the test feature looks up the id by name' },
  py: { files: ['pkg/feature/test_feature.py'], reason: 'the test feature looks up the id by name' },
  rb: { files: ['feature/test_feature.rb'], reason: 'the test feature looks up the id by name' },
  rust: { files: ['feature/test.rs'], reason: 'the test feature looks up the id by name' },
  scala: { files: ['feature/TestFeature.scala'], reason: 'the test feature looks up the id by name' },
  swift: { files: ['Sources/ProjectNameSDK/feature/TestFeature.swift'],
    reason: 'the test feature looks up the id by name' },
  zig: { files: ['feature/test.zig'], reason: 'the test feature looks up the id by name' },
}


function targets(): string[] {
  const manifest = JSON.parse(Fs.readFileSync(Path.join(SDK, '..', 'sdkgen-package.json'), 'utf8'))
  return [...manifest.provides.target].sort()
}


function walk(dir: string, rel: string, out: string[]) {
  if (!Fs.existsSync(dir)) return
  for (const ent of Fs.readdirSync(dir, { withFileTypes: true })) {
    const childRel = '' === rel ? ent.name : rel + '/' + ent.name
    if (ent.isDirectory()) walk(Path.join(dir, ent.name), childRel, out)
    else out.push(childRel)
  }
}


// The files of a target's templates and components holding such a call,
// each relative to its tree's target directory.
function stringCalls(target: string): { files: string[], lines: string[] } {
  const files = new Set<string>()
  const lines: string[] = []
  for (const tree of TREES) {
    const root = Path.join(tree, target)
    const rels: string[] = []
    walk(root, '', rels)
    for (const rel of rels) {
      const text = Fs.readFileSync(Path.join(root, rel), 'utf8')
      if (text.includes('\u0000')) continue
      text.split('\n').forEach((line, i) => {
        if (STRING_CALL.test(line)) {
          files.add(rel)
          lines.push(target + '/' + rel + ':' + (i + 1) + ': ' + line.trim())
        }
      })
    }
  }
  return { files: [...files].sort(), lines }
}


describe('param takes a parameter record', () => {

  test('the pattern finds each target\'s spelling, and not paramValue', () => {
    for (const line of [
      `let id = param(ctx, 'id')`, `id := ctx.Utility.Param(ctx, "id")`,
      `Object id = ctx.utility.param.apply(ctx, "id");`, `id = fctx.utility.param.call(fctx, "id")`,
      `my $id = $fctx->{utility}{param}->($fctx, 'id');`, `$id = ProjectNameParam::call($fctx, 'id');`,
      `voxgig_value* id = param_util(ctx, v_str("id"));`, `Value id = ctx->utility->param(ctx, Value("id"));`,
      `let mut id = ctx.util().param(ctx, &Value::str("id"));`, `var id = ctx.util().param(ctx, h.vstr("id"));`,
      `var id = ctx2.utility!.param(ctx2, .string("id"))`, `(let [id (or ((core/uget fctx :param) fctx "id")`,
      `let v = (cu fctx).u_param fctx (Str "id") in`, `eid = Utility.param(fctx, "id")`,
    ]) {
      ok(STRING_CALL.test(line), 'not found: ' + line)
    }
    for (const line of [
      `let id = paramValue(ctx, ctx.point, 'id')`, `const v = param(ctx, k)`,
      `val = Param.paramValue(ctx, point, "id")`, `voxgig_value* v = param_util(ctx, v_str(key));`,
      `return utility.param(ctx, paramdef)`,
    ]) {
      ok(!STRING_CALL.test(line), 'found: ' + line)
    }
  })


  test('every pending entry names a target', () => {
    deepStrictEqual(Object.keys(PENDING).filter((t) => !targets().includes(t)), [])
    for (const [target, entry] of Object.entries(PENDING)) {
      ok('' !== entry.reason, target + ': a pending entry needs a reason')
    }
  })


  for (const target of targets()) {
    test(target + ': no call of param names the parameter', () => {
      const found = stringCalls(target)
      const pending = PENDING[target]
      ok(null == pending || 0 < pending.files.length, target + ': an empty pending entry')
      deepStrictEqual(found.files, pending?.files ?? [],
        null == pending
          ? target + ': param called with a name; use paramValue(ctx, point, key):\n' +
          found.lines.join('\n')
          : target + ': the pending entry no longer matches the files that call param with a name; ' +
          'update or remove it:\n' + found.lines.join('\n'))
    })
  }
})
