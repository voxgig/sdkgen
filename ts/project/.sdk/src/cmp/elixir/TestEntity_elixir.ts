
import {
  KIT,
  Model,
  ModelEntity,
  getModelPath,
} from '@voxgig/apidef'

import {
  Content,
  File,
  buildIdNames,
  cmp,
  each,
  entityCollection,
  entityRecordIdField,
  entitySlots,
  fileContentDigest,
  flowSteps,
  invalidRequest,
  leftWrites,
  opReachable,
  opReadsRecord,
} from '@voxgig/sdkgen'

import { elixirAccessor } from './Language_elixir'


// Whether a plain create sends the entity's own file, for which test mode asks
// that the record be there.
function createsFile(entity: any): boolean {
  return entitySlots(entity).some((slot: any) => '' === slot.name) &&
    each(entity.op?.create?.points || [])
      .some((pt: any) => null == pt.q?.['$action'] && true === pt.rb?.binary)
}


// Emit a per-entity ExUnit test that drives the real op pipeline against the
// `test` feature's in-memory mock, seeded from the scaffolded fixture
// (the project's .sdk/test/entity/<Name>/<Name>TestData.json -> existing.<entity>).
const TestEntity = cmp(function TestEntity(props: any) {
  const { model }: { model: Model } = props.ctx$
  const target = props.target
  const entity: ModelEntity = props.entity

  const Name = model.const.Name
  const EName = entity.Name
  const ename = entity.name
  const accessor = elixirAccessor(entity, entityCollection(model))

  // Each test calls with only what it shows, so a bare call must reach a
  // route: an id for load, nothing for list, a name for create.
  const ops: any = entity.op || {}
  const hasLoad = opReachable(ops.load, ['id'])
  const hasList = opReachable(ops.list, [])
  const hasCreate = opReadsRecord(ops.create, ['name']) && !createsFile(entity)

  const fixture = `${props.ctx$.stdrep.SDKREL}/.sdk/test/entity/${ename}/${EName}TestData.json`
  const bad = invalidRequest(entity)

  const fileflow = getModelPath(model, `main.${KIT}.flow.File${EName}Flow`, { required: false })
  const dofile = null != fileflow && true === fileflow.active && 'file' === fileflow.kind &&
    (null == (entity as any).session || false === (entity as any).session.active)

  // Only what the emitted tests call: elixir warns on an unused alias or
  // private function.
  const seeded = hasList || hasLoad || dofile
  const head = [
    ...(seeded || hasCreate || null != bad ? ['  alias Voxgig.Struct, as: S'] : []),
    ...(seeded ? [`  alias ${Name}.Helpers, as: H`, `  alias ${Name}.Json`, `
  defp fixture do
    Json.parse(File.read!(${JSON.stringify(fixture)}))
  end

  # Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
  defp mk_sdk do
    existing = H.or_(S.getpath(fixture(), "existing"), S.jm([]))
    held = S.jm(["feature", S.jm(["rbac", S.jm(["permissions", S.jt(["*"])]), "validate", S.jm(["active", false])])])
    ${Name}.test(S.jm(["entity", existing]), ${Name}.Omni.at_path(held))
  end`] : []),
    ...(hasLoad ? [`
  defp first_id do
    existing = H.or_(S.getpath(fixture(), "existing.${ename}"), S.jm([]))
    keys = S.keysof(existing)
    if keys == [], do: nil, else: hd(keys)
  end`] : []),
  ]

  File({ name: ename + '_entity_test.exs' }, () => {

    Content(`# ${EName} entity test (offline, mock transport)

defmodule ${Name}.${EName}EntityTest do
  use ExUnit.Case
${0 < head.length ? '\n' + head.join('\n') + '\n' : ''}
  test "should create instance" do
    sdk = ${Name}.test()
    ent = ${Name}.${accessor}(sdk)
    assert ent != nil
  end
`)

    if (hasList) {
      Content(`
  test "should list records" do
    sdk = mk_sdk()
    ent = ${Name}.${accessor}(sdk)
    # The op resolves to one ENTITY per record; the record is reached with
    # data_get.
    result = ${Name}.Entity.${EName}.list(ent, S.jm([]))
    assert S.islist(result)
    if S.size(result) > 0 do
      Enum.each(0..(S.size(result) - 1), fn i ->
        assert S.ismap(${Name}.EntityBase.data_get(S.getelem(result, i)))
      end)
    end
  end
`)
    }

    if (hasLoad) {
      Content(`
  test "should load an existing record" do
    id = first_id()

    if id != nil do
      sdk = mk_sdk()
      ent = ${Name}.${accessor}(sdk)
      loaded = ${Name}.Entity.${EName}.load(ent, S.jm(["id", id]))
      rec = ${Name}.EntityBase.data_get(loaded)
      assert S.ismap(rec)${opReadsRecord(ops.load, ['id']) ? `
      assert S.getprop(rec, "id") == id` : ''}
    end
  end
`)
    }

    if (hasCreate) {
      Content(`
  test "should create then read back" do
    sdk = ${Name}.test(S.jm(["entity", S.jm(["${ename}", S.jm([])])]))
    ent = ${Name}.${accessor}(sdk)
    created = ${Name}.Entity.${EName}.create(ent, S.jm(["name", "test-create"]))
    made = ${Name}.EntityBase.data_get(created)
    assert S.ismap(made)
    assert S.getprop(made, "id") != nil
  end
`)
    }

    if (hasList) {
      Content(`
  test "should report a failed stream" do
    offline = S.jm(["net", S.jm(["offline", true])])

    err =
      assert_raise ${Name}.Error, fn ->
        Enum.to_list(${Name}.EntityBase.stream(${Name}.${accessor}(${Name}.test(offline)), "list"))
      end

    assert String.contains?(Exception.message(err), "offline")

    quiet = S.jm(["ctrl", S.jm(["throw", false])])
    Enum.to_list(${Name}.EntityBase.stream(${Name}.${accessor}(${Name}.test(offline)), "list", nil, quiet))

    if ${Name}.FeatureHarness.has_feature("rbac") do
      rules = S.jm(["${entity.name}.list", "nobody"])
      denied = ${Name}.test(nil, ${Name}.Omni.at_path(S.jm(["feature", S.jm(["rbac", S.jm(["active", true, "rules", rules])])])))

      err =
        assert_raise ${Name}.Error, fn ->
          Enum.to_list(${Name}.EntityBase.stream(${Name}.${accessor}(denied), "list"))
        end

      assert err.code == "rbac_denied"
    end
  end

  test "should leave the caller's ctrl" do
    explain = S.jm([])
    ctrl = S.jm(["explain", explain])
    Enum.to_list(${Name}.EntityBase.stream(${Name}.${accessor}(${Name}.test()), "list", nil, S.jm(["ctrl", ctrl])))
    assert S.keysof(ctrl) == ["explain"]
    assert S.size(explain) > 0
  end

  test "should end a stream whose source fails as the operation would" do
    seen = S.jm(["n", 0])

    hook =
      S.jm([
        "name", "lazyhook", "version", "0.0.1", "active", true, "options", S.jm([]),
        "init", fn _ctx, _opts -> nil end,
        "PreDone", fn ctx ->
          S.setprop(S.getprop(ctx, "result"), "stream",
            fn -> Stream.map([1], fn _ -> raise "${ename} source failed" end) end)
        end,
        "PreUnexpected", fn _ctx -> S.setprop(seen, "n", S.getprop(seen, "n") + 1) end
      ])

    client = ${Name}.Omni.extended_client(S.jm(["feature", S.jm(["test", S.jm(["active", true])]), "extend", S.jt([hook])]))

    err =
      try do
        Enum.to_list(${Name}.EntityBase.stream(${Name}.${accessor}(client), "list"))
        nil
      rescue
        e -> e
      end

    assert err != nil and String.contains?(Exception.message(err), "source failed")
    assert S.getprop(seen, "n") > 0

    fired = S.getprop(seen, "n")
    quiet = S.jm(["ctrl", S.jm(["throw", false])])
    assert Enum.to_list(${Name}.EntityBase.stream(${Name}.${accessor}(client), "list", nil, quiet)) == []
    assert S.getprop(seen, "n") > fired
  end

  test "should fire PreUnexpected" do
    seen = S.jm(["n", 0])

    hook =
      S.jm([
        "name", "failhook", "version", "0.0.1", "active", true, "options", S.jm([]),
        "init", fn _ctx, _opts -> nil end,
        "PreSpec", fn _ctx -> raise "${ename} hook failed" end,
        "PreUnexpected", fn _ctx -> S.setprop(seen, "n", S.getprop(seen, "n") + 1) end
      ])

    client = ${Name}.Omni.extended_client(S.jm(["feature", S.jm(["test", S.jm(["active", true])]), "extend", S.jt([hook])]))

    err =
      try do
        ${Name}.Entity.${EName}.list(${Name}.${accessor}(client), S.jm([]))
        nil
      rescue
        e -> e
      end

    assert err != nil and String.contains?(Exception.message(err), "hook failed")
    assert S.getprop(seen, "n") > 0

    fired = S.getprop(seen, "n")
    assert ${Name}.Entity.${EName}.list(${Name}.${accessor}(client), S.jm([]), S.jm(["throw", false])) == nil
    assert S.getprop(seen, "n") > fired
  end
`)
    }

    if (null != bad) {
      const args = Object.entries(bad.args)
        .map(([k, v]) => JSON.stringify(k) + ', ' + JSON.stringify(v)).join(', ')
      Content(`
  test "should refuse an invalid request" do
    if ${Name}.FeatureHarness.has_feature("validate") do
      client = ${Name}.test(nil, ${Name}.Omni.at_path(S.jm(["feature", S.jm(["validate", S.jm(["active", true])])])))

      err =
        assert_raise ${Name}.Error, fn ->
          ${Name}.Entity.${EName}.${bad.op}(${Name}.${accessor}(client), S.jm([${args}]))
        end

      assert err.code == "validate_failed"
    end
  end
`)
    }

    if (dofile) {
      Content(fileFlowTest(Name, String(EName), accessor, entity, fileflow))
    }

    Content(`end
`)
  })
})


// The entity's file flow, as one test named `file` among the entity's tests:
// this target's entity tests are a test per behaviour against the mock, not
// a test per flow with a live switch, so the flow runs offline only and each
// text step, which the mock does not keep, is left to a live run. A write that
// is switched off is named.
function fileFlowTest(Name: string, EName: string, accessor: string, entity: any, flow: any): string {
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const created = steps.some((step: any) => 'create' === step.o)
  const idfield = JSON.stringify(entityRecordIdField(entity))
  const idmap = Object.fromEntries(buildIdNames(entity, flow).map((n: string) => [n, n.toUpperCase()]))
  const ex = (v: any) => JSON.stringify(v)
  const content = (file: any) =>
    `FileContent.content(${ex(file.content)}, ${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ? `Binary.bytes(${content(file)})` : content(file)
  const handle = (file: any, ent: string) => '' === (file.action ?? '') ?
    `${Name}.Entity.${EName}.binary(${ent})` : `${Name}.Entity.${EName}.binary(${ent}, ${ex(file.action)})`

  const unsized = steps.some((step: any) => (step.f || []).some((file: any) =>
    'get' === file.dir && 'slot' === file.via && 'text' !== file.content && null == file.size))

  const lines: string[] = []
  steps.forEach((step: any, index: number) => {
    const files: any[] = step.f || []
    const pairs = Object.entries(step.m || {}).filter(([k]) => !k.endsWith('$'))
    const match = '[' + pairs.map(([k, v]) => '{' + ex(k) + ', ' + ('id' === k && created ?
      'S.getprop(record, ' + idfield + ')' : '*' === v ? ex(v) :
        `idmap[${ex(v)}] || idmap[${ex(k)}]`) + '}').join(', ') + ']'
    const m = 'm' + index

    const start = lines.length
    lines.push(`
    # ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}`)
    const bind = () => {
      if (lines.slice(start + 1).some((line) => new RegExp('\\b' + m + '\\b').test(line))) {
        lines[start] += `\n    ${m} = ${match}`
      }
    }

    if ('create' === step.o) {
      lines.push(`    data = S.clone(H.or_(S.getpath(fixture(), ${ex('new.' + entity.name + '.' + (step.i?.ref ?? entity.name + '_ref01'))}), S.jm([])))
    Enum.each(${m}, fn {k, v} -> S.setprop(data, k, v) end)`)
      for (const file of files) {
        lines.push(`    S.setprop(data, ${ex('field' === file.via ? file.field : '$body')}, ${source(file)})`)
        if ('' !== (file.action ?? '')) lines.push(`    S.setprop(data, "$action", ${ex(file.action)})`)
      }
      lines.push(`    made = ${Name}.EntityBase.data_get(${Name}.Entity.${EName}.create(at.([]), data))
    Enum.each(H.entries(made), fn {k, v} -> S.setprop(record, k, v) end)
    assert S.getprop(record, ${idfield}) != nil${unsized ? `
    S.setprop(own, S.size(own), S.getprop(record, "id"))` : ''}
    moved = moved + ${files.length}`)
      bind()
      return
    }

    if ('remove' === step.o) {
      lines.push(`    ${Name}.Entity.${EName}.remove(at.(${m}), S.jm(Enum.flat_map(${m}, &Tuple.to_list/1)))`)
      bind()
      return
    }

    for (const file of files) {
      if ('text' === file.content) {
        lines.push('    offline = offline + 1')
        continue
      }
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`    BinaryHandle.put(${handle(file, 'at.(' + m + ')')}, ${source(file)})`)
      }
      else if ('put' === file.dir) {
        const key = 'field' === file.via ? file.field : '$body'
        const select = '' === (file.action ?? '') ? '' : `, "$action", ${ex(file.action)}`
        lines.push(`    ${Name}.Entity.${EName}.${step.o}(at.(${m}), S.jm(Enum.flat_map(${m}, &Tuple.to_list/1) ++ [${ex(key)}, ${source(file)}${select}]))`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) lines.push(`    seed.(${true === file.first ? '[]' : m}, ${ex(file.action ?? '')})`)
        lines.push(`    got = BinaryHandle.bytes(${handle(file, 'at.(' + m + ')')})`)
        lines.push(null == file.size ? '    assert byte_size(got) > 0' :
          `    assert got == ${content(file)}
    assert sha256.(got) == ${ex(fileContentDigest(file.content, file.size, file.seed))}`)
      }
      else {
        lines.push('    offline = offline + 1')
        continue
      }
      lines.push('    moved = moved + 1')
    }
    bind()
  })

  // Only what the steps use: elixir warns on an unused alias or variable.
  const body = lines.join('\n')
  const uses = (name: string) => body.includes(name)
  const aliases = ['Binary', 'BinaryHandle', 'FileContent'].filter((a) => uses(a + '.') || 'FileContent' === a && uses('seed.('))

  return `
  test "file" do${0 < aliases.length ? `
    alias ${Name}.${1 === aliases.length ? aliases[0] : '{' + aliases.join(', ') + '}'}` : ''}
    sdk = mk_sdk()${uses('idmap[') ? `
    idmap = ${'%{' + Object.entries(idmap).map(([k, v]) => ex(k) + ' => ' + ex(v)).join(', ') + '}'}` : ''}
    record = S.jm([])
    moved = 0
    offline = 0

    # Each step addresses its record afresh: a read of text replaces an entity's data.
    at = fn pairs ->
      ent = ${Name}.${accessor}(sdk)
      data = S.clone(record)
      Enum.each(pairs, fn {k, v} -> S.setprop(data, k, v) end)
      ${Name}.EntityBase.data_set(ent, data)
      ${Name}.EntityBase.match_set(ent, S.jm(Enum.flat_map(pairs, &Tuple.to_list/1)))
      ent
    end

${uses('sha256.(') ? `
    # The model's digest of what a read must return, independent of FileContent.
    sha256 = fn data -> Base.encode16(:crypto.hash(:sha256, data), case: :lower) end
` : ''}${unsized ? `
    # A read of content the flow did not write reads what the mock is seeded
    # with, under the record it names, or with no id under each there is.
    own = S.jt([])

    seed = fn pairs, slot ->
      test = Enum.find(S.getprop(sdk, "features"), &(S.getprop(&1, "name") == "test"))
      id = Enum.find_value(pairs, fn {k, v} -> if k == "id", do: v end)
      existing = H.or_(S.getpath(fixture(), ${ex('existing.' + entity.name)}), S.jm([]))
      ids = if id, do: [id], else: S.keysof(existing) ++ H.elements(own)
      key = if slot == "", do: "$body", else: slot
      seeds = Map.new(ids, &{&1, %{key => FileContent.content("bytes", 64, 0)}})
      S.getprop(test, "seed_slots").(H.deep(%{${ex(entity.name)} => seeds}))
    end
` : ''}${body}

${leftWrites(flow).map((text) => `    IO.puts(${ex('file: ' + flow.name + ' ' + text)})\n`).join('')}    IO.puts("file: ${flow.name} moved #{moved} transfer(s), #{offline} left to a live run")
  end
`
}


export {
  TestEntity
}
