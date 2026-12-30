
import { test, describe } from 'node:test'
import { deepStrictEqual, strictEqual } from 'node:assert'

import Path from 'node:path'
import Fs from 'node:fs'

import { entityClassName, opTypeName } from '../dist/sdkgen.js'

import { bundledModule } from './generateharness'

const {
  isTsSdkType, isTsReservedType, tsSafeTypeName, tsActionTypeName, tsMatchTypeName, tsTypeName,
} = bundledModule('ts')
const { goMatchTypeName, goConstructorName: entityConstructorName } = bundledModule('go')
const { pyMatchTypeName } = bundledModule('py')



const ENTITY_FRAGMENT = Path.join(
  __dirname, '..', 'project', '.sdk', 'src', 'cmp', 'ts', 'fragment', 'Entity.fragment.ts')

// Substituted by Entity_ts, so the generated file never declares them.
const PLACEHOLDERS = new Set(['EntyClass'])

const IMPORT = /^import\s+(type\s+)?([^'"]*?)\s+from\s+'([^']+)'/gms
const DECL =
  /^(?:export\s+)?(?:declare\s+)?(?:abstract\s+)?(?:class|interface|type|enum|const|let|var|function)\s+([A-Za-z_$][A-Za-z0-9_$]*)/gm


// Every name the generated entity file binds at module scope, other than
// the ones carrying the project's own prefix, which an entity cannot take.
function boundNames(): string[] {
  const src = Fs.readFileSync(ENTITY_FRAGMENT, 'utf8')
  const found = new Set<string>()

  for (const m of src.matchAll(IMPORT)) {
    if (m[3].includes('ProjectName')) continue
    const clause = m[2].trim()
    const named = clause.match(/\{([^}]*)\}/)
    if (named) {
      for (const part of named[1].split(',')) {
        const local = part.trim().replace(/^type\s+/, '').split(/\s+as\s+/).pop()
        if (local) found.add(local.trim())
      }
    }
    const bare = clause.replace(/\{[^}]*\}/, '').replace(/,/g, ' ').trim()
    const ns = bare.match(/\*\s+as\s+([A-Za-z_$][A-Za-z0-9_$]*)/)
    if (ns) found.add(ns[1])
    else if (bare) found.add(bare)
  }

  for (const m of src.matchAll(DECL)) {
    if (!PLACEHOLDERS.has(m[1])) found.add(m[1])
  }

  // An entity data type is PascalCase, so only a PascalCase name can meet it.
  return Array.from(found).filter((n) => /^[A-Z]/.test(n)).sort()
}


describe('ts SDK type guard', () => {

  test('every name the ts entity file binds is in the collision guard', () => {
    const bound = boundNames()
    deepStrictEqual(
      bound.filter((n) => !isTsSdkType(n) && !isTsReservedType(n)),
      [],
      'The ts entity file binds these names beside the entity data type, but ' +
      'TS_SDK_TYPES in src/cmp/ts/Language_ts.ts does not list them. An API entity of ' +
      'the same name fails the ts build with "Duplicate identifier". Add them.',
    )
  })

  test('the scan sees the imports that caused the collision', () => {
    // Neon's `operation` and Novu's `context` entities.
    deepStrictEqual(
      ['Context', 'Control', 'Operation'].filter((n) => !boundNames().includes(n)),
      [],
    )
  })

  test('a colliding entity data type is renamed, any other is not', () => {
    strictEqual(tsSafeTypeName('Operation'), 'OperationType')
    strictEqual(tsSafeTypeName('Context'), 'ContextType')
    strictEqual(tsSafeTypeName('Control'), 'ControlType')
    strictEqual(tsSafeTypeName('Record'), 'RecordType')
    strictEqual(tsSafeTypeName('Branch'), 'Branch')
  })
})

describe('ts match type names', () => {

  test('a match type meets no data, op or class name, and no other match type', () => {
    const ent = (name: string, ops: string[] = []) =>
      ({ name, op: Object.fromEntries(ops.map((o) => [o, { points: [] }])) })
    const coll: any = {
      project: ent('project', ['load']),
      project_match: ent('project_match'),
      project_load: ent('project_load'),
      record: ent('record'),
      record_type_match: ent('record_type_match'),
      plain: ent('plain'),
    }
    const match = (n: string) => tsMatchTypeName(coll[n], coll)
    strictEqual(match('project'), 'ProjectMatch2')
    strictEqual(match('project_load'), 'ProjectLoadMatch2')
    strictEqual(match('plain'), 'PlainMatch')
    strictEqual(tsTypeName(coll.record, coll), 'RecordType')

    const held = new Set<string>()
    for (const e of Object.values(coll) as any[]) {
      held.add(tsTypeName(e, coll))
      held.add(entityClassName(e, coll))
      for (const op of Object.keys(e.op)) held.add(opTypeName(e.Name, op))
    }
    const names = Object.keys(coll).map(match)
    deepStrictEqual(names.filter((n) => held.has(n) || isTsSdkType(n) || isTsReservedType(n)), [])
    strictEqual(new Set(names).size, names.length)
  })

  test('a go match type meets no data, op or class name, constructor, or other match type', () => {
    const ent = (name: string, ops: string[] = []) =>
      ({ name, op: Object.fromEntries(ops.map((o) => [o, { points: [] }])) })
    const coll: any = {
      project: ent('project', ['load']),
      project_match: ent('project_match'),
      project_load: ent('project_load'),
      record: ent('record'),
      record_type_match: ent('record_type_match'),
      new_widget_entity: ent('new_widget_entity'),
      new_widget_entity_match: ent('new_widget_entity_match'),
      widget: ent('widget'),
    }
    const match = (n: string) => goMatchTypeName(coll[n], coll)
    strictEqual(match('project'), 'ProjectMatch2')
    strictEqual(match('project_load'), 'ProjectLoadMatch2')
    strictEqual(match('record'), 'RecordMatch')

    const held = new Set<string>()
    for (const e of Object.values(coll) as any[]) {
      held.add(e.Name)
      held.add(entityClassName(e, coll))
      held.add(entityConstructorName(e, coll))
      for (const op of Object.keys(e.op)) held.add(opTypeName(e.Name, op))
    }
    const names = Object.keys(coll).map(match)
    deepStrictEqual(names.filter((n) => held.has(n)), [])
    strictEqual(new Set(names).size, names.length)
  })


  test('a py match type meets no data, op or class name, or other match type', () => {
    const ent = (name: string, ops: string[] = []) =>
      ({ name, op: Object.fromEntries(ops.map((o) => [o, { points: [] }])) })
    const coll: any = {
      project: ent('project', ['load']),
      project_match: ent('project_match'),
      project_load: ent('project_load'),
      new_widget_entity: ent('new_widget_entity'),
      new_widget_entity_match: ent('new_widget_entity_match'),
      widget: ent('widget'),
    }
    const match = (n: string) => pyMatchTypeName(coll[n], coll)
    strictEqual(match('project'), 'ProjectMatch2')
    strictEqual(match('project_load'), 'ProjectLoadMatch2')
    strictEqual(match('new_widget_entity'), 'NewWidgetEntityMatch2')
    strictEqual(match('widget'), 'WidgetMatch')

    const held = new Set<string>()
    for (const e of Object.values(coll) as any[]) {
      held.add(e.Name)
      held.add(entityClassName(e, coll))
      for (const op of Object.keys(e.op)) held.add(opTypeName(e.Name, op))
    }
    const names = Object.keys(coll).map(match)
    deepStrictEqual(names.filter((n) => held.has(n)), [])
    strictEqual(new Set(names).size, names.length)
  })

  test('the type of the actions of an operation steps aside for an entity of its name', () => {
    const named = (...Names: string[]) => Object.fromEntries(Names.map((Name) =>
      [Name.toLowerCase(), { name: Name.toLowerCase(), Name, fields: {}, op: { create: {}, load: {} } }]))
    const alone = named('Job')
    const held = named('Job', 'JobCreateAction', 'JobCreateAction2')
    for (const actionTypeName of [tsActionTypeName, bundledModule('js').jsActionTypeName]) {
      deepStrictEqual(['create', 'load'].map((op) => actionTypeName(alone.job, op, alone)),
        ['JobCreateAction', 'JobLoadAction'])
      deepStrictEqual(['create', 'load'].map((op) => actionTypeName(held.job, op, held)),
        ['JobCreateAction3', 'JobLoadAction'])
    }
  })
})
