import { flowSteps, leftWrites, opReachable, validateSeeds, fact, fileContentDigest, routeCall, routeParams, routeDirectPath } from '@voxgig/sdkgen'
import { flowOwnIdParams, flowRemoveChecked } from '@voxgig/sdkgen'

import {
  flatten,
  items,
  join,
} from '@voxgig/struct'

import {
  KIT,
  Model,
  ModelEntity,
  ModelEntityFlow,
  ModelEntityFlowStep,
  getModelPath,
  nom,
} from '@voxgig/apidef'


import {
  Content,
  File,
  cmp,
  each,
  buildIdNames,
  getMatchEntries,
  isAuthActive,
  entityDataIdField, entityRecordIdField,
  invalidRequest,
  liveFlowNeeds, liveStrict, liveStrictNote,
  liveRouteExamples, liveStepExamples, flowLoadRoute, flowLoadReadsRecord,
  liveGates, liveExcludedLines, liveExcludedSummary, LIVE_GETONLY_ENV,
  liveEntity, liveIdentity, liveRepeatsId, liveLoadComparesId, liveUnrouted,
} from '@voxgig/sdkgen'

import { formatRubyValue } from './utility_rb'


// The live prologue of a flow built from offline fixtures: blocked without
// the ids it binds, and a create-less load reading the first listed record.
function liveFlowGate(entity: any, needs: any, identity: any, entidEnv: string): string {
  let out = ''
  if (null != needs.examples) {
    out += `    if setup[:live]
      { ${needs.examples
      .map(([k, ex]: any) => JSON.stringify(k) + ' => ' + formatRubyValue(ex)).join(', ')} }.each do |_live_key, _live_ex|
        if setup[:synthetic_only] || setup[:idmap][_live_key].nil?
          setup[:idmap][_live_key] = _live_ex
        end
      end
    end
`
  }
  if (0 < needs.keys.length) {
    out += `    if setup[:live]
      [${needs.keys.map((k: string) => JSON.stringify(k)).join(', ')}].each do |_live_key|
        if setup[:synthetic_only] || setup[:idmap][_live_key].nil?
          Runner.live_miss(LIVE_STRICT, "Live entity test blocked: needs #{_live_key} via ${entidEnv}")
        end
      end
    end
`
  }
  if (null != needs.blocked) {
    out += `    if setup[:live]
      Runner.live_miss(LIVE_STRICT, "Live entity test blocked: " + ${JSON.stringify(needs.blocked)})
    end
`
  }
  out += '    client = setup[:client]\n'
  if (null != needs.record) {
    const id = `setup[:idmap][${JSON.stringify(needs.record)}]`
    out += `    if setup[:live]
      Runner.live_existing(setup, LIVE_STRICT, ${JSON.stringify(entity.name)}, ${JSON.stringify(identity.field)}, ${id}) do
        [{ "id" => ${id} }]
      end
    end
`
  }
  if (null != needs.discover) {
    const match = '{' + Object.entries(needs.discover)
      .map(([k, v]: any) => `${JSON.stringify(k)} => setup[:idmap][${JSON.stringify(v)}]`)
      .concat(liveRouteExamples(entity, 'list', Object.keys(needs.discover))
        .map(([k, ex]) => `${JSON.stringify(k)} => ${formatRubyValue(ex)}`)).join(', ') + '}'
    const omit = needs.unrouted || []
    out += `    if setup[:live]
      _live_id = setup[:synthetic_only] ? nil : setup[:idmap][${JSON.stringify(identity.key)}]
${undefined === identity.ex ? '' : `      _live_id = ${formatRubyValue(identity.ex)} if _live_id.nil?
`}${0 === omit.length ? '' : `      _live_match = ${match}
${liveOmit(omit, '_live_match', '      ')}`}      Runner.live_pace
      Runner.live_existing(setup, LIVE_STRICT, ${JSON.stringify(entity.name)}, ${JSON.stringify(identity.field)}, _live_id) do
        client.${entity.Name}(nil).list(${0 === omit.length ? match : '_live_match'}, nil)
      end
    end
`
  }
  return out
}


// See TestEntity_ts.ts for the GenCtx/OpGen contract.
type GenCtx = {
  model: Model
  entity: ModelEntity
  flow: ModelEntityFlow
  PROJUPPER: string
}

type OpGen = (ctx: GenCtx, step: ModelEntityFlowStep, index: number) => void


const TestEntity = cmp(function TestEntity(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)

  // The stream test streams the "list" op with no match and asserts a 3-item
  // collection, so it only applies to an entity whose list a bare call can
  // reach: not one without a list (e.g. Batch = create/load), not a nested
  // list needing its parent's id, and not one whose routes all need an action.
  const hasList = opReachable((entity.op as any)?.list, [])

  const basicflow: ModelEntityFlow | undefined =
    getModelPath(model, `main.${KIT}.flow.Basic${nom(entity, 'Name')}Flow`, { required: false })
  const fileflow: any =
    getModelPath(model, `main.${KIT}.flow.File${nom(entity, 'Name')}Flow`, { required: false })
  const dobasic = null != basicflow && true === basicflow.active
  const dofile = null != fileflow && true === fileflow.active && 'file' === fileflow.kind &&
    (null == (entity as any).session || false === (entity as any).session.active)
  if (!dobasic && !dofile) {
    return
  }

  const ENVVAR = fact(model.main[KIT], 'env')
  const PROJUPPER = ENVVAR.prefix

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n    "${ENVVAR.apikey}" => "",${authSecret ? `\n    "${ENVVAR.secret}" => "",` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `\n        **Runner.credential(env["${ENVVAR.apikey}"]${authSecret ? `, env["${ENVVAR.secret}"]` : ''}),`
    : ''

  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: makeOptions raises rather than
  // request a URL with a literal `{account_id}` in it. So the live suite
  // takes them from the environment the same way it takes the apikey.
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n    "${ENVVAR.server[v.name]}" => ${formatRubyValue(v.dflt)},`).join('')
  const serverLiveField = 0 === svars.length ? '' : `
        "server" => { "variable" => {${svars
      .map((v: any) => `
          "${v.name}" => env["${ENVVAR.server[v.name]}"],`).join('')}
        } },`

  const idnames = [...new Set([...(dobasic ? buildIdNames(entity, basicflow as any) : []),
    ...(dofile ? buildIdNames(entity, fileflow) : [])])]
  const idnamesStr = idnames.map(n => `"${n}"`).join(', ')

  const allSteps = (dobasic ? Object.values(flowSteps(basicflow as any)) : []) as any[]
  const updateData = Object.entries(Object.assign({}, ...allSteps
    .filter((s: any) => 'update' === s.o || 'patch' === s.o).map((s: any) => s.d || {})))
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  const aliases = updateData.map(([k, v]: any) => [k, v])

  const genCtx: GenCtx = { model, entity, flow: basicflow as any, PROJUPPER }
  const filetest = dofile ? fileFlowTest(model, entity, fileflow) : ''

  const strict = liveStrict(model, target.name)
  const entidEnv = ENVVAR.entid[entity.name]

  File({ name: entity.name + '_entity_test.' + target.ext }, () => {

    Content(`# ${entity.Name} entity test

require "minitest/autorun"
require "json"
${dofile ? 'require "digest"\n' : ''}require_relative "../${model.const.Name}_sdk"
require_relative "runner"

class ${model.const.Name}::${entity.Name}EntityTest < Minitest::Test
${liveStrictNote(strict, '#', '  ')}
  LIVE_STRICT = ${strict}
${dobasic ? '' : filetest + 'end\n\n'}`)

    if (dobasic) {
      Content(`
  def test_create_instance
    testsdk = ${model.const.Name}SDK.test(nil, nil)
    ent = testsdk.${entity.Name}(nil)
    assert !ent.nil?
  end
${hasList ? `
  def test_list_entities
    seed = {
      "entity" => {
        "${entity.name}" => {
          "l1" => { "id" => "l1" },
          "l2" => { "id" => "l2" },
        },
      },
    }
    items = ${model.const.Name}SDK.test(seed, nil).${entity.Name}(nil).list(nil, nil)
    # list resolves to one entity per record; data_get reads the record.
    assert_equal 2, items.length
    items.each do |item|
      assert item.respond_to?(:data_get)
      assert item.data_get.is_a?(Hash)
    end
  end

  # The entity stream(action, ...) method runs the op pipeline and
  # returns an Enumerator over result items. With the streaming feature active
  # it yields the feature's incremental output; otherwise it falls back to the
  # materialised list so stream always yields.
  def test_stream
    seed = {
      "entity" => {
        "${entity.name}" => {
          "s1" => { "id" => "s1" },
          "s2" => { "id" => "s2" },
          "s3" => { "id" => "s3" },
        },
      },
    }

    # Fallback: streaming inactive -> yields the materialised list items.
    base = ${model.const.Name}SDK.test(seed, nil)
    seen = base.${entity.Name}(nil).stream("list", nil, nil).to_a
    assert_equal 3, seen.length

    # Inbound: streaming active -> yields each item from the feature.
    cfg = ${model.const.Name}Config.shared_config
    if cfg["feature"].is_a?(Hash) && cfg["feature"].key?("streaming")
      sdk = ${model.const.Name}SDK.test(seed, Runner.at_path({ "feature" => { "streaming" => { "active" => true } } }))
      got = []
      sdk.${entity.Name}(nil).stream("list", nil, nil).each do |item|
        if item.is_a?(Array)
          got.concat(item)
        else
          got << item
        end
      end
      assert_equal 3, got.length
    end
  end
${failureTests(model, entity)}${validateListTest(model, entity)}` : ''}${validateTest(model, props.entity)}${routeTest(model, entity)}${filetest}
  def test_basic_flow
    setup = ${entity.name}_basic_setup(nil)
    # Per-op sdk-test-control.json skip.
    _live = setup[:live] || false
    [${(Array.from(new Set((allSteps as any[]).map((s: any) => s.o).filter(Boolean)))).map(o => `"${o}"`).join(', ')}].each do |_op|
      _should_skip, _reason = Runner.is_control_skipped("entityOp", "${entity.name}." + _op, _live ? "live" : "unit")
      if _should_skip
        skip(_reason || "skipped via sdk-test-control.json")
        return
      end
    end
`)

    const flowBody = (flow: any) => {
      const steps = flowSteps(flow) as any[]
      Content(liveFlowGate(entity, liveFlowNeeds(entity, flow), liveIdentity(entity, flow), entidEnv) + '\n')

      // Check if the flow has a create step
      const flowHasCreate = steps.some((s: any) => s.o === 'create')
      if (!flowHasCreate) {
        Content(`    # Bootstrap entity data from existing test data.
    ${entity.name}_ref01_data_raw = Vs.items(Helpers.to_map(
      Vs.getpath(setup[:data], "existing.${entity.name}")))
    ${entity.name}_ref01_data = nil
    if ${entity.name}_ref01_data_raw.length > 0
      ${entity.name}_ref01_data = Helpers.to_map(${entity.name}_ref01_data_raw[0][1])
    end

`)
      }

      // Model-driven step iteration
      each(steps, (step: any, index: any) => {
        // Never emit a REMOVE (or its removed-item verify LIST) without a
        // preceding CREATE: a coherent CRUD flow only removes what it created,
        // so a create-less remove would mutate pre-existing (live) data.
        if (!flowHasCreate) {
          if ('remove' === step.o) { return }
          if ('list' === step.o &&
            (step.v || []).some((v: any) => 'ItemNotExists' === v.apply)) { return }
        }
        const opgen: OpGen = GENERATE_OP[step.o]
        if (opgen) {
          Content(LIVE_PACE)
          opgen({ ...genCtx, flow }, step, index)
          Content('\n')
        }
      })
    }

    for (const { getOnly, plan, runs } of liveGates(entity, basicflow!)) {
      Content(`    if setup[:live]${getOnly ? ` && ENV[${formatRubyValue(LIVE_GETONLY_ENV)}] == "TRUE"` : ''}
${liveExcludedLines(plan).map((line) => '      puts ' + formatRubyValue(line) + '\n').join('')}`)
      if (!runs) {
        Content(`      skip(${formatRubyValue(liveExcludedSummary(plan))})
    end

`)
      }
      else {
        flowBody(plan.flow)
        Content(`      return
    end

`)
      }
    }

    flowBody(basicflow!)

    Content(`${strict ? '' : `  rescue Minitest::Skip
    raise
  rescue StandardError, Minitest::Assertion => e
    Runner.live_observe(e, setup, LIVE_STRICT)
`}  end
end

`)
    }

    // Generate setup function
    Content(`def ${entity.name}_basic_setup(extra)
  Runner.load_env_local
  # Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
  extra ||= { "feature" => { "rbac" => { "permissions" => ["*"] }, "validate" => { "active" => false } } }

  entity_data_file = File.join(__dir__, "..", "${ctx$.stdrep.SDKREL}", ".sdk", "test", "entity", "${entity.name}", "${entity.Name}TestData.json")
  entity_data_source = File.read(entity_data_file, encoding: "UTF-8")
  entity_data = JSON.parse(entity_data_source)
${fixtureIdentity(entity)}
  options = {}
  options["entity"] = entity_data["existing"]

  client = ${model.const.Name}SDK.test(options, Runner.at_path(extra))

`)

    // Generate idmap via Vs.transform
    Content(`  # Generate idmap via transform.
  idmap = Vs.transform(
    [${idnamesStr}],
    {
      "\`$PACK\`" => ["", {
        "\`$KEY\`" => "\`$COPY\`",
        "\`$VAL\`" => ["\`$FORMAT\`", "upper", "\`$COPY\`"],
      }],
    }
  )

`)

    Content(`  # Whether *_ENTID supplied the idmap, read before env_override consumes
  # it: without it, the ids a live flow binds are the fixture's synthetic ones.
  entid_env_raw = ENV["${ENVVAR.entid[entity.name]}"]
  idmap_overridden = !entid_env_raw.nil? && entid_env_raw.strip.start_with?("{")

  env = Runner.env_override({
    "${ENVVAR.entid[entity.name]}" => idmap,
    "${ENVVAR.live}" => "FALSE",
    "${PROJUPPER}_TEST_EXPLAIN" => "FALSE",${apikeyEnvEntry}${serverEnvEntry}
  })

  idmap_resolved = Helpers.to_map(
    env["${ENVVAR.entid[entity.name]}"])
  if idmap_resolved.nil?
    idmap_resolved = Helpers.to_map(idmap)
  end
`)

    // Add aliases
    for (const [key, val] of aliases) {
      Content(`  if idmap_resolved["${key}"].nil?
    idmap_resolved["${key}"] = idmap_resolved["${val}"]
  end
`)
    }

    Content(`
  if env["${ENVVAR.live}"] == "TRUE"
    merged_opts = Vs.merge([
      # FIRST, so the generated fields below win: sdk-test-control.json's
      # test.client.options adds to the live client, it does not redirect it.
      Runner.live_client_options,
      {${apikeyLiveField}${serverLiveField}
      },
      extra || {},
    ])
    client = ${model.const.Name}SDK.new(Runner.at_path(Helpers.to_map(merged_opts)))
  end

  live = env["${ENVVAR.live}"] == "TRUE"
  {
    client: client,
    data: entity_data,
    idmap: idmap_resolved,
    env: env,
    explain: env["${PROJUPPER}_TEST_EXPLAIN"] == "TRUE",
    live: live,
    synthetic_only: live && !idmap_overridden,
    now: (Time.now.to_f * 1000).to_i,
  }
end
`)
  })
})


// The entity's file flow: each step moves content the model describes by
// size and seed, through the slot's handle, a binary field, or the raw body,
// and a read compares with what the flow wrote. Steps switched off are left
// out, as in a basic flow, and a write among them is named. See
// TestEntity_ts.ts for the reference.
function fileFlowTest(model: any, entity: any, flow: any): string {
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const writes = steps.some((step: any) => 'create' === step.o ||
    (step.f || []).some((file: any) => 'put' === file.dir))
  const ops = [...new Set(steps.map((step: any) => step.o))]
  const created = steps.some((step: any) => 'create' === step.o)
  const recid = `record[${null == entity.id ? '"id"' : rid(entity)}]`
  const content = (file: any) =>
    `Runner.file_content("${file.content}", ${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ?
    `client.binary.bytes(${content(file)})` : content(file)
  const select = (file: any) => '' === (file.action ?? '') ? '' :
    `"$action" => ${JSON.stringify(file.action)}, `
  const handle = (file: any) => '' === (file.action ?? '') ? 'binary' :
    `binary(${JSON.stringify(file.action)})`

  const lines: string[] = []
  for (const step of steps) {
    const files: any[] = step.f || []
    const suffix = step.i?.suffix ?? ''
    const match = '{ ' + Object.entries(step.m || {})
      .filter(([k]) => !k.endsWith('$'))
      .map(([k, v]) => `${JSON.stringify(k)} => ` + ('id' === k && created ? recid :
        '*' === v ? JSON.stringify(v) : `(setup[:idmap][${JSON.stringify(v)}] || setup[:idmap][${JSON.stringify(k)}])`))
      .join(', ') + ' }'

    lines.push(`
    # ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}`)

    if ('create' === step.o) {
      const data = 'create' + suffix
      lines.push(`    ${data} = (Helpers.to_map(Vs.getprop(Vs.getpath(setup[:data], "new.${entity.name}"), ${JSON.stringify(step.i?.ref ?? entity.name + '_ref01')})) || {}).dup`)
      for (const [k, v] of Object.entries(step.m || {})) {
        if (!k.endsWith('$')) lines.push(`    ${data}[${JSON.stringify(k)}] = setup[:idmap][${JSON.stringify(v)}]`)
      }
      for (const file of files) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`    ${data}[${JSON.stringify(key)}] = ${source(file)}`)
        if ('' !== (file.action ?? '')) lines.push(`    ${data}["$action"] = ${JSON.stringify(file.action)}`)
      }
      lines.push(`    record = Helpers.to_map(client.${entity.Name}(nil).create(${data}, nil).data_get)
    assert !${recid}.nil?
    own << record["id"]
    moved += ${files.length}`)
      continue
    }

    if ('remove' === step.o) {
      lines.push(`    at.call(${match}).remove(${match}, nil)`)
      continue
    }

    for (const file of files) {
      const got = 'got' + suffix
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`    at.call(${match}).${handle(file)}.put(${source(file)})`)
      }
      else if ('put' === file.dir && 'text' === file.content) {
        lines.push(`    if setup[:live]
      at.call(${match}).${step.o}(${match}.merge({ ${select(file)}"$body" => ${source(file)} }), nil)
    end`)
      }
      else if ('put' === file.dir) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`    at.call(${match}).${step.o}(${match}.merge({ ${select(file)}${JSON.stringify(key)} => ${source(file)} }), nil)`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`    seed.call(${true === file.first ? '{}' : match}, ${JSON.stringify(file.action ?? '')}) unless setup[:live]`)
        }
        lines.push(`    ${got} = at.call(${match}).${handle(file)}.bytes`)
        lines.push(null == file.size ? `    assert ${got}.bytesize > 0` :
          `    assert_equal ${content(file)}, ${got}.b
    assert_equal ${JSON.stringify(fileContentDigest(file.content, file.size, file.seed))}, sha256.call(${got})`)
      }
      else {
        lines.push(`    if setup[:live]
      ${got} = Helpers.to_map(at.call(${match}).load(${match}.merge({ ${select(file)}}), nil).data_get)["$body"]
      ${null == file.size ? `assert ${got}.is_a?(String) && !${got}.empty?` :
          `assert_equal ${content(file)}, ${got}
      assert_equal ${JSON.stringify(fileContentDigest(file.content, file.size, file.seed))}, sha256.call(${got}.b)`}
    end`)
      }
      // The mock keeps no text body: a text step runs live only.
      lines.push('text' === file.content ? `    if setup[:live]
      moved += 1
    else
      offline += 1
    end` : '    moved += 1')
    }
  }

  return `
  def test_file
    setup = ${entity.name}_basic_setup(nil)
    _live = setup[:live] || false
    ${JSON.stringify(ops).replace(/,/g, ', ')}.each do |_op|
      _should_skip, _reason = Runner.is_control_skipped("entityOp", "${entity.name}." + _op, _live ? "live" : "unit")
      if _should_skip
        skip(_reason || "skipped via sdk-test-control.json")
        return
      end
    end
${writes ? `    if _live && ENV[${JSON.stringify(LIVE_GETONLY_ENV)}] == "TRUE"
      skip("GET-only live run: the ${flow.name} flow writes")
    end
` : ''}    client = setup[:client]
    record = {}
    own = []
    moved = 0
    offline = 0

    # Each step addresses its record afresh: a read of text replaces an entity's data.
    at = lambda do |match|
      ent = client.${entity.Name}(nil)
      ent.data_set(record.merge(match))
      ent.match_set(match)
      ent
    end

    # The model's digest of what a read must return, independent of file_content.
    sha256 = ->(data) { Digest::SHA256.hexdigest(data) }

    # Offline, a read of content the flow did not write reads what the mock is seeded
    # with: under the record it names, or the first by key, and under each the flow made.
    seed = lambda do |match, slot|
      mock = client.features.find { |f| f.get_name == "test" }
      first = Vs.keysof(Vs.getpath(setup[:data], "existing.${entity.name}")).first
      content = { (slot == "" ? "$body" : slot) => Runner.file_content("bytes", 64, 0) }
      ids = [match["id"].nil? ? first : match["id"], *own].compact
      mock.seed_slots({ ${JSON.stringify(entity.name)} => ids.to_h { |id| [id.to_s, content] } })
    end
${lines.join('\n')}

${leftWrites(flow).map((text) => `    puts ${JSON.stringify('file: ' + flow.name + ' ' + text)}\n`).join('')}    puts "file: ${flow.name} moved #{moved} transfer(s), #{offline} left to a live run"
  end
`
}


const generateCreate: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const datavar = step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? ''))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasDatvar = priorSteps.some((s: any) => {
    if ('create' === s.o) {
      const priorRef = s.i.ref ?? entity.name + '_ref01'
      const priorDatvar = s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? ''))
      return priorDatvar === datavar
    }
    return false
  })

  Content(`    # CREATE
`)
  if (needsEnt) {
    Content(`    ${entvar} = client.${entity.Name}(nil)
`)
  }

  if (hasDatvar) {
    Content(`    ${datavar} = Helpers.to_map(Vs.getprop(
      Vs.getpath(setup[:data], "new.${entity.name}"), "${ref}"))
`)
  } else {
    Content(`    ${datavar} = Helpers.to_map(Vs.getprop(
      Vs.getpath(setup[:data], "new.${entity.name}"), "${ref}"))
`)
  }

  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`    ${datavar}["${key}"] = setup[:idmap]["${val}"]
`)
  }

  Content(`
    ${datavar}_result = ${entvar}.create(${datavar}, nil)
    ${datavar} = Helpers.to_map(${datavar}_result.respond_to?(:data_get) ? ${datavar}_result.data_get : ${datavar}_result)
    assert !${datavar}.nil?
`)
  if (null != ctx.entity.id) {
    Content(`    assert !${datavar}[${rid(ctx.entity)}].nil?
`)
  }
}


const generateList: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const hasDataId = null != entityDataIdField(entity)
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const matchvar = step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? ''))
  const listvar = step.i.listvar ?? (ref + '_list' + (step.i.suffix ?? ''))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`    # LIST
`)
  if (needsEnt) {
    Content(`    ${entvar} = client.${entity.Name}(nil)
`)
  }

  const matchEntries = getMatchEntries(step)
  if (matchEntries.length === 0) {
    Content(`    ${matchvar} = {}
`)
  } else {
    Content(`    ${matchvar} = {
`)
    for (const [key, val] of matchEntries) {
      Content(`      "${key}" => setup[:idmap]["${val}"],
`)
    }
    Content(`    }
`)
  }
  Content(liveFill(entity, step, matchvar, flow))

  Content(`
    ${listvar}_result = ${entvar}.list(${matchvar}, nil)
    assert ${listvar}_result.is_a?(Array)
`)

  // Handle validators
  const allSteps = Object.values(flowSteps(flow)) as any[]
  if (step.v) {
    for (const validator of step.v) {
      const validRef = validator.def?.ref
      const hasRefData = validRef && allSteps.some((s: any) => 'create' === s.o &&
        ((s.i.ref ?? entity.name + '_ref01') === validRef))

      if ('ItemExists' === validator.apply && hasRefData && hasDataId) {
        const refDataVar = validRef + '_data'
        Content(`
    found_item = Vs.select(
      Runner.entity_list_to_data(${listvar}_result),
      { ${rid(entity)} => ${refDataVar}[${rid(entity)}] })
    assert !Vs.isempty(found_item)
`)
      } else if ('ItemNotExists' === validator.apply && hasRefData && hasDataId) {
        const refDataVar = validRef + '_data'
        Content(`
    not_found_item = Vs.select(
      Runner.entity_list_to_data(${listvar}_result),
      { ${rid(entity)} => ${refDataVar}[${rid(entity)}] })
    assert Vs.isempty(not_found_item)
`)
      }
    }
  }
}


const generateUpdate: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const datavar = step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? ''))
  const resdatavar = step.i.resdatavar ?? (ref + '_resdata' + (step.i.suffix ?? ''))
  const markdefvar = step.i.markdefvar ?? (ref + '_markdef' + (step.i.suffix ?? ''))
  const srcdatavar = step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? ''))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasEntIdU = null != entity.id

  Content(`    # ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`    ${entvar} = client.${entity.Name}(nil)
`)
  }
  Content(`    ${datavar}_up = {
`)
  if (hasEntIdU) {
    Content(`      "id" => ${srcdatavar}[${rid(entity)}],
`)
  }

  if (step.d) {
    const dataEntries = Object.entries(step.d).filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    for (const [key] of dataEntries) {
      Content(`      "${key}" => setup[:idmap]["${key}"],
`)
    }
  }

  Content(`    }
`)
  Content(parentMatch(step, `${datavar}_up`, entity, hasEntIdU ? srcdatavar : undefined))

  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        const fieldname = step.i.textfield
        const fieldvalue = spec.def?.mark ?? `Mark01-${ref}`
        Content(`
    ${markdefvar}_name = "${fieldname}"
    ${markdefvar}_value = "${fieldvalue}_#{setup[:now]}"
    ${datavar}_up[${markdefvar}_name] = ${markdefvar}_value
`)
      }
    }
  }

  Content(`
    ${resdatavar}_result = ${entvar}.${step.o}(${datavar}_up, nil)
    ${resdatavar} = Helpers.to_map(${resdatavar}_result.respond_to?(:data_get) ? ${resdatavar}_result.data_get : ${resdatavar}_result)
    assert !${resdatavar}.nil?
`)
  if (hasEntIdU) {
    Content(sameId(liveRepeatsId(entity), `${resdatavar}[${rid(entity)}]`, `${datavar}_up["id"]`))
  }

  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        Content(`    assert_equal ${resdatavar}[${markdefvar}_name], ${markdefvar}_value
`)
      }
    }
  }
}


const generateLoad: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const matchvar = step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? ''))
  const datavar = step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? ''))
  const srcdatavar = step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? ''))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const hasEntVar = priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const flowHasCreate = Object.values(flowSteps(flow)).some((s: any) => (s as any).o === 'create')
  const preambleRef = entity.name + '_ref01'
  const hasSrcData = (!flowHasCreate && srcdatavar === (preambleRef + '_data')) ||
    priorSteps.some((s: any) => {
      if ('create' === s.o) {
        const priorRef = s.i.ref ?? entity.name + '_ref01'
        const priorDatvar = s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? ''))
        return priorDatvar === srcdatavar
      }
      return false
    })

  const hasEntId = null != entity.id

  Content(`    # LOAD
`)
  if (!hasEntVar) {
    Content(`    ${entvar} = client.${entity.Name}(nil)
`)
  }
  if (!hasSrcData && (hasEntId || flowLoadReadsRecord(entity, step))) {
    Content(`    ${srcdatavar}_raw = Vs.items(Helpers.to_map(
      Vs.getpath(setup[:data], "existing.${entity.name}")))
    ${srcdatavar} = nil
    if ${srcdatavar}_raw.length > 0
      ${srcdatavar} = Helpers.to_map(${srcdatavar}_raw[0][1])
    end
`)
  }
  if (hasEntId) {
    Content(`    ${matchvar} = {
      "id" => ${srcdatavar}[${rid(entity)}],
    }
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}    ${datavar}_loaded = ${entvar}.load(${matchvar}, nil)
    ${datavar}_load_result = Helpers.to_map(${datavar}_loaded.respond_to?(:data_get) ? ${datavar}_loaded.data_get : ${datavar}_loaded)
    assert !${datavar}_load_result.nil?
${sameId(liveLoadComparesId(entity, flow), `${datavar}_load_result[${rid(entity)}]`, `${srcdatavar}[${rid(entity)}]`)}`)
  }
  else {
    Content(`    ${matchvar} = {}
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}    ${datavar}_loaded = ${entvar}.load(${matchvar}, nil)
    assert !${datavar}_loaded.nil?
`)
  }
}


const generateRemove: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  if (null == entityDataIdField(entity)) {
    return
  }
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const matchvar = step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? ''))
  const srcdatavar = step.i.srcdatavar ?? (ref + '_data')

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`    # REMOVE
`)
  if (needsEnt) {
    Content(`    ${entvar} = client.${entity.Name}(nil)
`)
  }
  // Always match the prior-created entity by id to avoid mock-order flakes.
  Content(`    ${matchvar} = {
      "id" => ${srcdatavar}[${rid(entity)}],
    }
${parentMatch(step, matchvar, entity, srcdatavar)}`)
  const checked = flowRemoveChecked(entity, step)
  if (checked) {
    Content(`    unless setup[:live]
      assert_equal ${srcdatavar}[${rid(entity)}], Helpers.to_map(${entvar}.load(${matchvar}, nil).data_get)[${rid(entity)}]
    end
`)
  }
  Content(`    ${entvar}.remove(${matchvar}, nil)
`)
  if (checked) {
    Content(`    unless setup[:live]
      ${matchvar}_gone = begin
        ${entvar}.load(${matchvar}, nil)
        false
      rescue => err
        err.respond_to?(:not_found?) && err.not_found?
      end
      assert ${matchvar}_gone, "the removed record must not load"
    end
`)
  }
}



// The record field the entity's identity is read from, as a Ruby string.
function rid(entity: any): string {
  return JSON.stringify(entityRecordIdField(entity))
}


const LIVE_PACE = `    Runner.live_pace if setup[:live]
`


// A result's identity matches the one asked for, live only as the live
// entity harness compares it.
function sameId(compares: boolean, result: string, expected: string): string {
  return `    assert Runner.live_same_id(${result}, ${expected})${compares ? '' : ' unless setup[:live]'}
`
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  const field = entityRecordIdField(entity)
  return 'id' === field ? '' : `
  ((entity_data["existing"] || {})[${JSON.stringify(entity.name)}] || {}).each_value do |rec|
    rec[${JSON.stringify(field)}] = rec["id"] if rec.is_a?(Hash) && !rec["id"].nil?
  end
`
}


// A child's route names its parents, and an entity no earlier step has
// filled knows none of them, so the call itself gives each parent id. A live
// ENTID may key a parent by its field name, the fixture by its own name.
// A live step sends each example its route requires and the step leaves unbound.
function liveFill(entity: any, step: any, matchvar: string, flow: any): string {
  const fills = liveStepExamples(entity, step, flow)
  const omit = liveUnrouted(entity, step, flow)
  return 0 === fills.length + omit.length ? '' : `    if setup[:live]
${fills.map(([k, ex]) => `      ${matchvar}[${JSON.stringify(k)}] = ${formatRubyValue(ex)}\n`).join('')}${liveOmit(omit, matchvar, '      ')}    end
`
}


// A binding the live route does not take is sent only as *_ENTID gives it.
function liveOmit(omit: [string, string][], matchvar: string, indent: string): string {
  return omit.map(([name, key]) =>
    `${indent}${matchvar}.delete(${JSON.stringify(name)}) if setup[:synthetic_only] || setup[:idmap][${JSON.stringify(key)}].nil?
`).join('')
}


function parentMatch(step: any, matchvar: string, entity?: any, srcdatavar?: string): string {
  const own = null == srcdatavar ? [] : flowOwnIdParams(entity, step)
  return Object.entries(step.m || {})
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    .map(([key, val]: any) => own.includes(key) ?
      `    ${matchvar}["${key}"] = ${srcdatavar}.fetch("${key}") { ${srcdatavar}[${rid(entity)}] }
` : `    ${matchvar}["${key}"] = setup[:idmap]["${key}"] || setup[:idmap]["${val}"]
`).join('')
}

// A load of a known record fills its route from that record, and from the
// step's binding where the record holds no scalar for it. A record only the
// fixture holds replaces the step's binding offline.
function loadMatch(entity: any, step: any, matchvar: string, srcdatavar: string): string {
  const route = flowLoadRoute(entity, step)
  if (null == route) {
    return parentMatch(step, matchvar, entity, null == entity.id ? undefined : srcdatavar)
  }
  if (route.offline) {
    const own = route.args.filter((arg) => null != arg.field)
    return parentMatch(step, matchvar) + (0 === own.length ? '' : `    unless setup[:live]
${own.map((arg) => `      own = ${srcdatavar}["${arg.field}"]
      ${matchvar}["${arg.name}"] = own if [String, Numeric, TrueClass, FalseClass].any? { |c| own.is_a?(c) }
`).join('')}    end
`)
  }
  return route.args.map((arg) => {
    const bound = arg.idmap.map((key) => `setup[:idmap]["${key}"]`).join(' || ')
    const own = `${srcdatavar}["${arg.field}"]`
    return `    ${matchvar}["${arg.name}"] = ${null == arg.field ? bound :
      `[String, Numeric, TrueClass, FalseClass].any? { |c| ${own}.is_a?(c) } ? ${own} : (${bound})`}
`
  }).join('')
}


const GENERATE_OP: Record<string, OpGen> = {
  create: generateCreate,
  list: generateList,
  update: generateUpdate,
  patch: generateUpdate,
  load: generateLoad,
  remove: generateRemove,
}


// A failed operation raises from a stream as it does from the operation: a
// transport failure, and a hook that rejects the call. A raising hook fires
// PreUnexpected, and under throw false the call returns nil. The caller's
// ctrl stays its own.
function failureTests(model: Model, entity: ModelEntity): string {
  const Name = model.const.Name
  const Entity = entity.Name
  return `
  class FailHook < ${Name}BaseFeature
    attr_reader :unexpected

    def initialize
      super()
      @name = "failhook"
      @unexpected = 0
    end

    def PreSpec(ctx)
      raise "${entity.name} hook failed"
    end

    def PreUnexpected(ctx)
      @unexpected += 1
    end
  end

  def test_stream_error
    offline = { "net" => { "offline" => true } }
    err = assert_raises(StandardError) do
      ${Name}SDK.test(offline, nil).${Entity}(nil).stream("list", nil, nil).to_a
    end
    assert_match(/offline/, err.message)

    ${Name}SDK.test(offline, nil).${Entity}(nil)
      .stream("list", nil, { "ctrl" => { "throw" => false } }).to_a

    cfg = ${Name}Config.shared_config
    if cfg["feature"].is_a?(Hash) && cfg["feature"].key?("rbac")
      denied = ${Name}SDK.test(nil, Runner.at_path({ "feature" => { "rbac" => { "active" => true,
        "rules" => { "${entity.name}.list" => "nobody" } } } }))
      err = assert_raises(StandardError) do
        denied.${Entity}(nil).stream("list", nil, nil).to_a
      end
      assert_equal "rbac_denied", err.code
    end
  end

  def test_stream_ctrl
    explain = {}
    ctrl = { "explain" => explain }
    ${Name}SDK.test(nil, nil).${Entity}(nil).stream("list", nil, { "ctrl" => ctrl }).to_a
    assert_equal ["explain"], ctrl.keys
    assert_same explain, ctrl["explain"]
    refute_empty explain
  end

  def test_unexpected
    hook = FailHook.new
    client = Runner.extended_client({ "feature" => { "test" => { "active" => true } }, "extend" => [hook] })

    err = assert_raises(StandardError) do
      client.${Entity}(nil).list(nil, nil)
    end
    assert_match(/hook failed/, err.message)
    assert_operator hook.unexpected, :>, 0

    fired = hook.unexpected
    assert_nil client.${Entity}(nil).list(nil, { "throw" => false })
    assert_operator hook.unexpected, :>, fired
  end
`
}


// An invalid request fails with validate's own error, before it is sent.
function validateTest(model: Model, entity: ModelEntity): string {
  const bad = invalidRequest(entity)
  if (null == bad) {
    return ''
  }
  const Name = model.const.Name
  const args = Object.entries(bad.args)
    .map(([k, v]) => JSON.stringify(k) + ' => ' + formatRubyValue(v)).join(', ')
  return `
  def test_validate
    cfg = ${Name}Config.shared_config
    unless cfg["feature"].is_a?(Hash) && cfg["feature"].key?("validate")
      skip("feature not present in this SDK: validate")
    end
    client = ${Name}SDK.test(nil, Runner.at_path({ "feature" => { "validate" => { "active" => true } } }))
    err = assert_raises(StandardError) do
      client.${entity.Name}(nil).${bad.op}({ ${args} }, nil)
    end
    assert_equal "validate_failed", err.code
  end
`
}


// A create's path parameters are given on the entity, in the data or by the client's
// params option; in the data alone where the rest of the call names another route's. A
// parameter may have a secret's name, so the URL is read with cleaning off.
function routeTest(model: Model, entity: ModelEntity): string {
  const params = routeParams((entity.op as any)?.create)
  if (0 === params.length) {
    return ''
  }
  const { rest, rivals } = routeCall((entity.op as any)?.create)
  const literal = (args: { name: string, value: string | number }[]) => 0 === args.length ? '{}' :
    '{ ' + args.map((p) => JSON.stringify(p.name) + ' => ' + formatRubyValue(p.value)).join(', ') + ' }'
  const SDK = model.const.Name + 'SDK'
  const E = entity.Name
  const open = 0 === rivals.length
  const alone = `create-route: ${entity.name}.create takes its route parameters from the data alone, ` +
    `as another route takes ${rivals.join(' and ')}`
  return `
  def test_create_route
    clean = { "active" => false }
    given = ${literal(params)}
    rest = ${literal(rest)}
    client = ${SDK}.test(nil, Runner.at_path({ "clean" => clean }))
${open ? `    dflt = ${SDK}.test(nil, Runner.at_path({ "clean" => clean, "params" => given }))` :
      `    puts ${formatRubyValue(alone)}`}
    [[client.${E}(nil), given.merge(rest)]${
      open ? `, [client.${E}(given), rest],\n     [dflt.${E}(nil), rest]` : ''}].each do |ent, data|
      explain = {}
      assert_same ent, ent.create(data.dup, { "explain" => explain })
      url = explain["fetchdef"]["url"].to_s
      given.each_value { |val| assert_includes url, val.to_s }
    end
  end
${directRouteTest(model, entity)}`
}


// A direct() call of the create's route, written as the API names its
// placeholders, takes them from the params option under the model's names.
function directRouteTest(model: Model, entity: ModelEntity): string {
  const path = routeDirectPath(model, (entity.op as any)?.create)
  if ('' === path) {
    return ''
  }
  const given = '{ ' + routeParams((entity.op as any)?.create)
    .map((p) => JSON.stringify(p.name) + ' => ' + formatRubyValue(p.value)).join(', ') + ' }'
  return `
  def test_direct_route
    given = ${given}
    fetchdef = ${model.const.Name}SDK.test(nil, Runner.at_path({ "params" => given }))
      .prepare({ "path" => ${formatRubyValue(path)}, "method" => "GET" })
    given.each_value { |val| assert_includes fetchdef["url"], val.to_s }
  end
`
}


// A list response is checked record by record, not entity by entity.
function validateListTest(model: Model, entity: ModelEntity): string {
  const seeds = validateSeeds(entity)
  if (null == seeds) {
    return ''
  }
  const Name = model.const.Name
  const seed = (rec: Record<string, any>) =>
    '{ "entity" => { ' + formatRubyValue(entity.name) + ' => { "v1" => { ' +
    Object.entries(rec).map(([k, v]) => formatRubyValue(k) + ' => ' + formatRubyValue(v)).join(', ') +
    ' } } } }'
  return `
  def test_validate_list_response
    cfg = ${Name}Config.shared_config
    unless cfg["feature"].is_a?(Hash) && cfg["feature"].key?("validate")
      skip("feature not present in this SDK: validate")
    end
    opts = Runner.at_path({ "feature" => { "validate" => { "active" => true, "request" => false, "response" => true } } })
    listed = ${Name}SDK.test(${seed(seeds.valid)}, opts).${entity.Name}(nil).list(nil, nil)
    assert_equal ["v1"], listed.map { |ent| ent.data_get["id"] }
${null == seeds.invalid ? '' : `    err = assert_raises(StandardError) do
      ${Name}SDK.test(${seed(seeds.invalid)}, opts).${entity.Name}(nil).list(nil, nil)
    end
    assert_equal "validate_failed", err.code
`}  end
`
}


export {
  TestEntity
}
