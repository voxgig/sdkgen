import { flowSteps, leftWrites, opReachable, fact, fileContentDigest, hasLiveScenarios } from '@voxgig/sdkgen'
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

import { formatLuaValue, luaPackage } from './utility_lua'

import { luaKey } from './Language_lua'


// See TestEntity_ts.ts for the GenCtx/OpGen contract.
type GenCtx = {
  model: Model
  entity: ModelEntity
  flow: ModelEntityFlow
  PROJUPPER: string
}

type OpGen = (ctx: GenCtx, step: ModelEntityFlowStep, index: number) => void


// The live prologue of a flow built from offline fixtures: blocked without
// the ids it binds, a create-less load reading the first listed record, and
// a lenient run observing its checks rather than failing on them.
function liveFlowGate(entity: any, needs: any, identity: any, entidEnv: string, strict: boolean): string {
  let out = ''
  if (null != needs.examples) {
    out += `    if setup.live then
      for _live_key, _live_ex in pairs({${needs.examples
      .map(([k, ex]: any) => '[' + JSON.stringify(k) + '] = ' + formatLuaValue(ex)).join(', ')}}) do
        if setup.synthetic_only or setup.idmap[_live_key] == nil then
          setup.idmap[_live_key] = _live_ex
        end
      end
    end
`
  }
  if (0 < needs.keys.length) {
    out += `    if setup.live then
      for _, _live_key in ipairs({${needs.keys.map((k: string) => JSON.stringify(k)).join(', ')}}) do
        if setup.synthetic_only or setup.idmap[_live_key] == nil then
          runner.live_miss(pending, LIVE_STRICT, "Live entity test blocked: needs " .. _live_key .. " via ${entidEnv}")
        end
      end
    end
`
  }
  if (null != needs.blocked) {
    out += `    if setup.live then
      runner.live_miss(pending, LIVE_STRICT, "Live entity test blocked: " .. ${JSON.stringify(needs.blocked)})
    end
`
  }
  out += '    local client = setup.client\n'
  if (null != needs.record) {
    const id = `setup.idmap[${JSON.stringify(needs.record)}]`
    out += `    if setup.live then
      runner.live_existing(pending, setup, LIVE_STRICT, ${JSON.stringify(entity.name)}, function()
        return { { id = ${id} } }
      end, ${JSON.stringify(identity.field)}, ${id})
    end
`
  }
  if (null != needs.discover) {
    const match = '{' + Object.entries(needs.discover)
      .map(([k, v]: any) => `[${JSON.stringify(k)}] = setup.idmap[${JSON.stringify(v)}]`)
      .concat(liveRouteExamples(entity, 'list', Object.keys(needs.discover))
        .map(([k, ex]) => `[${JSON.stringify(k)}] = ${formatLuaValue(ex)}`)).join(', ') + '}'
    const omit = needs.unrouted || []
    out += `    if setup.live then
      local _live_id = nil
      if not setup.synthetic_only then
        _live_id = setup.idmap[${JSON.stringify(identity.key)}]
      end
${undefined === identity.ex ? '' : `      if _live_id == nil then
        _live_id = ${formatLuaValue(identity.ex)}
      end
`}${0 === omit.length ? '' : `      local _live_match = ${match}
${liveOmit(omit, '_live_match', '      ')}`}      runner.live_pace()
      runner.live_existing(pending, setup, LIVE_STRICT, ${JSON.stringify(entity.name)}, function()
        return client:${entity.Name}(nil):list(${0 === omit.length ? match : '_live_match'}, nil)
      end, ${JSON.stringify(identity.field)}, _live_id)
    end
`
  }
  if (!strict) {
    out += '    local _live_ok, _live_err = pcall(function()\n'
  }
  return out
}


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
    getModelPath(model, `main.${KIT}.flow.Basic${nom(entity, 'Name')}Flow`)
  const fileflow: any = getModelPath(model, `main.${KIT}.flow.File${nom(entity, 'Name')}Flow`,
    { required: false })
  const dobasic = null != basicflow && true === basicflow.active
  const dofile = null != fileflow && true === fileflow.active && 'file' === fileflow.kind &&
    (null == (entity as any).session || false === (entity as any).session.active)
  if (!dobasic && !dofile) {
    return
  }
  const setupflow: any = dobasic ? basicflow : fileflow

  const ENVVAR = fact(model.main[KIT], 'env')
  const PROJUPPER = ENVVAR.prefix

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n    ["${ENVVAR.apikey}"] = "",${authSecret ? `\n    ["${ENVVAR.secret}"] = "",` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `\n      runner.credential(env["${ENVVAR.apikey}"]${authSecret ? `, env["${ENVVAR.secret}"]` : ''}),`
    : ''

  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: makeOptions raises rather than
  // request a URL with a literal `{account_id}` in it. So the live suite
  // takes them from the environment the same way it takes the apikey.
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n    ["${ENVVAR.server[v.name]}"] = ${formatLuaValue(v.dflt)},`).join('')
  const serverLiveField = 0 === svars.length ? '' : `
        server = { variable = {${svars
      .map((v: any) => `
          ["${v.name}"] = env["${ENVVAR.server[v.name]}"],`).join('')}
        } },`

  const idnames = [...new Set([...buildIdNames(entity, setupflow),
    ...(dofile ? buildIdNames(entity, fileflow) : [])])]
  const idnamesStr = idnames.map(n => `"${n}"`).join(', ')

  const allSteps = Object.values(flowSteps(setupflow)) as any[]
  const updateData = Object.entries(Object.assign({}, ...allSteps
    .filter((s: any) => 'update' === s.o || 'patch' === s.o).map((s: any) => s.d || {})))
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  const aliases = updateData.map(([k, v]: any) => [k, v])

  const genCtx: GenCtx = { model, entity, flow: setupflow, PROJUPPER }

  const strict = liveStrict(model, target.name)
  const entidEnv = ENVVAR.entid[entity.name]

  File({ name: entity.name + '_entity_test.' + target.ext }, () => {

    Content(`-- ${entity.Name} entity test

local json = require("dkjson")
local vs = require("${luaPackage(model)}.utility.struct.struct")
local sdk = require("${model.name}_sdk")
local helpers = require("${luaPackage(model)}.core.helpers")
local runner = require("test.runner")

local _test_dir = debug.getinfo(1, "S").source:match("^@(.+/)")  or "./"

${liveStrictNote(strict, '--')}
local LIVE_STRICT = ${strict}

${hasList ? failHookClass(model, entity) : ''}
describe("${entity.Name}Entity", function()
  it("should create instance", function()
    local testsdk = sdk.test(nil, nil)
    local ent = testsdk:${entity.Name}(nil)
    assert.is_not_nil(ent)
  end)
`)

    if (dobasic) {
      Content(`${hasList ? `
  -- The entity stream(action, ...) method runs the op pipeline and
  -- returns an iterator over result items. With the streaming feature active it
  -- yields the feature's incremental output; otherwise it falls back to the
  -- materialised list so stream always yields.
  it("should stream", function()
    local seed = {
      entity = {
        ["${entity.name}"] = {
          s1 = { id = "s1" },
          s2 = { id = "s2" },
          s3 = { id = "s3" },
        },
      },
    }

    -- Fallback: streaming inactive -> yields the materialised list items.
    local base = sdk.test(seed, nil)
    local seen = {}
    for item in base:${entity.Name}(nil):stream("list", nil, nil) do
      table.insert(seen, item)
    end
    assert.are.equal(3, #seen)

    -- Inbound: streaming active -> yields each item from the feature.
    local config = require("${luaPackage(model)}.config_shared")()
    if type(config.feature) == "table" and config.feature.streaming ~= nil then
      local streamsdk = sdk.test(seed, runner.at_path({ feature = { streaming = { active = true } } }))
      local got = {}
      for item in streamsdk:${entity.Name}(nil):stream("list", nil, nil) do
        if vs.islist(item) then
          for _, sub in ipairs(item) do
            table.insert(got, sub)
          end
        else
          table.insert(got, item)
        end
      end
      assert.are.equal(3, #got)
    end
  end)
${failureTests(model, entity)}` : ''}${validateTest(model, props.entity)}
  it("should run basic flow", function()
    local setup = ${entity.name}_basic_setup(nil)
    -- Per-op sdk-test-control.json skip.
    local _live = setup.live or false
    for _, _op in ipairs({${(Array.from(new Set((allSteps as any[]).map((s: any) => s.o).filter(Boolean)))).map(o => `"${o}"`).join(', ')}}) do
      local _should_skip, _reason = runner.is_control_skipped("entityOp", "${entity.name}." .. _op, _live and "live" or "unit")
      if _should_skip then
        pending(_reason or "skipped via sdk-test-control.json")
        return
      end
    end
`)
    }

    const flowBody = (flow: any) => {
      const steps = flowSteps(flow) as any[]
      Content(liveFlowGate(entity, liveFlowNeeds(entity, flow), liveIdentity(entity, flow), entidEnv, strict) + '\n')

      // Check if the flow has a create step
      const flowHasCreate = steps.some((s: any) => s.o === 'create')
      if (!flowHasCreate) {
        Content(`    -- Bootstrap entity data from existing test data.
    local ${entity.name}_ref01_data_raw = vs.items(helpers.to_map(
      vs.getpath(setup.data, "existing.${entity.name}")))
    local ${entity.name}_ref01_data = nil
    if #${entity.name}_ref01_data_raw > 0 then
      ${entity.name}_ref01_data = helpers.to_map(${entity.name}_ref01_data_raw[1][2])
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

      Content(strict ? '' : `    end)
    if not _live_ok then
      runner.live_observe(pending, _live_err, setup, LIVE_STRICT)
    end
`)
    }

    if (dobasic) {
      for (const { getOnly, plan, runs } of liveGates(entity, basicflow as any)) {
        Content(`    if setup.live${getOnly ? ` and os.getenv(${formatLuaValue(LIVE_GETONLY_ENV)}) == "TRUE"` : ''} then
${liveExcludedLines(plan).map((line) => '      print(' + formatLuaValue(line) + ')\n').join('')}`)
        if (!runs) {
          Content(`      pending(${formatLuaValue(liveExcludedSummary(plan))})
      return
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

      flowBody(basicflow)

      Content(`  end)
`)
    }

    if (dofile) {
      Content(fileFlowTest(model, entity, fileflow, ENVVAR))
    }

    Content(`end)

`)

    // The setup both flows share, the file flow's ids included.
    Content(`function ${entity.name}_basic_setup(extra)
  runner.load_env_local()
  -- Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
  extra = extra or { feature = { rbac = { permissions = { "*" } }, validate = { active = false } } }

  local entity_data_file = _test_dir .. "../${ctx$.stdrep.SDKREL}/.sdk/test/entity/${entity.name}/${entity.Name}TestData.json"
  local f = io.open(entity_data_file, "r")
  if f == nil then
    error("failed to read ${entity.name} test data: " .. entity_data_file)
  end
  local entity_data_source = f:read("*a")
  f:close()

  local entity_data = json.decode(entity_data_source)
${fixtureIdentity(entity)}
  local options = {}
  options["entity"] = entity_data["existing"]

  local client = sdk.test(options, runner.at_path(extra))

`)

    // Generate idmap via vs.transform
    Content(`  -- Generate idmap via transform.
  local idmap = vs.transform(
    { ${idnamesStr} },
    {
      ["\`$PACK\`"] = { "", {
        ["\`$KEY\`"] = "\`$COPY\`",
        ["\`$VAL\`"] = { "\`$FORMAT\`", "upper", "\`$COPY\`" },
      }},
    }
  )

`)

    Content(`  -- Whether *_ENTID supplied the idmap, read before env_override consumes
  -- it: without it, the ids a live flow binds are the fixture's synthetic ones.
  local entid_env_raw = os.getenv("${ENVVAR.entid[entity.name]}")
  local idmap_overridden = entid_env_raw ~= nil and entid_env_raw:match("^%s*{") ~= nil

  local env = runner.env_override({
    ["${ENVVAR.entid[entity.name]}"] = idmap,
    ["${ENVVAR.live}"] = "FALSE",
    ["${PROJUPPER}_TEST_EXPLAIN"] = "FALSE",${apikeyEnvEntry}${serverEnvEntry}
  })

  local idmap_resolved = helpers.to_map(
    env["${ENVVAR.entid[entity.name]}"])
  if idmap_resolved == nil then
    idmap_resolved = helpers.to_map(idmap)
  end
`)

    // Add aliases
    for (const [key, val] of aliases) {
      Content(`  if idmap_resolved["${key}"] == nil then
    idmap_resolved["${key}"] = idmap_resolved["${val}"]
  end
`)
    }

    Content(`
  if env["${ENVVAR.live}"] == "TRUE" then
    local merged_opts = vs.merge({
      -- FIRST, so the generated fields below win: sdk-test-control.json's
      -- test.client.options adds to the live client, it does not redirect it.
      runner.live_client_options(),${apikeyLiveField}
      {${serverLiveField}
      },
      extra or {},
    })
    client = sdk.new(runner.at_path(helpers.to_map(merged_opts)))
  end

  local live = env["${ENVVAR.live}"] == "TRUE"
  return {
    client = client,
    data = entity_data,
    idmap = idmap_resolved,
    env = env,
    explain = env["${PROJUPPER}_TEST_EXPLAIN"] == "TRUE",
    live = live,
    synthetic_only = live and not idmap_overridden,
    now = os.time() * 1000,
  }
end
`)
  })
})


// The file flow as a test beside the basic flow's, in the entity's describe. A write
// that is switched off is named.
function fileFlowTest(model: any, entity: any, flow: any, ENVVAR: any): string {
  const Name = entity.Name
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const writes = steps.some((step: any) => 'create' === step.o ||
    (step.f || []).some((file: any) => 'put' === file.dir))
  const ops = [...new Set(steps.map((step: any) => step.o))]
  const created = steps.some((step: any) => 'create' === step.o)
  const recid = 'record[' + rid(entity) + ']'
  const lit = (v: any) => formatLuaValue(v)
  const content = (file: any) =>
    `runner.file_content("${file.content}", ${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ?
    `client.binary.bytes(${content(file)})` : content(file)
  const select = (file: any) => '' === (file.action ?? '') ? '' : ` ["$action"] = ${lit(file.action)},`
  const handle = (file: any) => '' === (file.action ?? '') ? 'binary()' : `binary(${lit(file.action)})`
  const digest = (file: any) => lit(fileContentDigest(file.content, file.size, file.seed))

  const lines: string[] = []
  for (const step of steps) {
    const files: any[] = step.f || []
    const sfx = step.i?.suffix ?? ''
    const match = '{ ' + Object.entries(step.m || {})
      .filter(([k]) => !k.endsWith('$'))
      .map(([k, v]: any) => `[${lit(k)}] = ` + ('id' === k && created ? recid :
        '*' === v ? lit(v) : `(setup.idmap[${lit(v)}] or setup.idmap[${lit(k)}])`))
      .join(', ') + ' }'

    lines.push(`
    -- ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}`)

    if ('create' === step.o) {
      lines.push(`    local create${sfx} = vs.clone(helpers.to_map(vs.getpath(setup.data,
      "new.${entity.name}." .. ${lit(step.i?.ref ?? entity.name + '_ref01')})) or {})`)
      for (const [k, v] of Object.entries(step.m || {})) {
        if (!k.endsWith('$')) lines.push(`    create${sfx}[${lit(k)}] = setup.idmap[${lit(v)}]`)
      }
      for (const file of files) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`    create${sfx}[${lit(key)}] = ${source(file)}`)
        if ('' !== (file.action ?? '')) lines.push(`    create${sfx}["$action"] = ${lit(file.action)}`)
      }
      lines.push(`    local made${sfx} = assert(client:${Name}(nil):create(create${sfx}))
    record = made${sfx}:data_get()
    assert.is_not_nil(${recid})
    own[#own + 1] = record.id
    moved = moved + ${files.length}`)
      continue
    }

    if ('remove' === step.o) {
      lines.push(`    assert(at(${match}):remove(${match}))`)
      continue
    }

    for (const file of files) {
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`    assert(at(${match}):${handle(file)}:put(${source(file)}))`)
      }
      else if ('put' === file.dir && 'text' === file.content) {
        lines.push(`    if setup.live then
      assert(at(${match}):${step.o}(merge(${match}, {${select(file)} ["$body"] = ${source(file)} })))
    end`)
      }
      else if ('put' === file.dir) {
        const key = 'field' === file.via ? lit(file.field) : '"$body"'
        lines.push(`    assert(at(${match}):${step.o}(merge(${match}, {${select(file)} [${key}] = ${source(file)} })))`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`    if not setup.live then seed(${true === file.first ? '{}' : match}, ${lit(file.action ?? '')}) end`)
        }
        lines.push(`    local got${sfx} = assert(at(${match}):${handle(file)}:bytes())`)
        lines.push(null == file.size ? `    assert.is_true(0 < #got${sfx})` :
          `    assert.is_true(got${sfx} == ${content(file)}, "the content read back")
    assert.are.equal(${digest(file)}, sha256(got${sfx}))`)
      }
      else {
        const got = 'got' + sfx
        lines.push(`    if setup.live then
      local ${got} = assert(at(${match}):load(merge(${match}, {${select(file)} }))):data_get()["$body"]
      ${null == file.size ? `assert.is_true(type(${got}) == "string" and 0 < #${got})` :
          `assert.are.equal(${content(file)}, ${got})
      assert.are.equal(${digest(file)}, sha256(${got}))`}
    end`)
      }
      // The mock keeps no text body: a text step runs live only.
      lines.push('text' === file.content ?
        '    if setup.live then moved = moved + 1 else offline = offline + 1 end' :
        '    moved = moved + 1')
    }
  }

  return `
  it("file", function()
    local setup = ${entity.name}_basic_setup(nil)
    local _live = setup.live or false
    for _, _op in ipairs({${ops.map((o) => lit(o)).join(', ')}}) do
      local _should_skip, _reason = runner.is_control_skipped("entityOp", "${entity.name}." .. _op, _live and "live" or "unit")
      if _should_skip then
        pending(_reason or "skipped via sdk-test-control.json")
        return
      end
    end
${writes ? `    if _live and os.getenv(${lit(LIVE_GETONLY_ENV)}) == "TRUE" then
      pending("GET-only live run: the ${flow.name} flow writes")
      return
    end
` : ''}${hasLiveScenarios(model) ? `    if _live then
      pending("Covered by live operation scenarios")
      return
    end
` : ''}    local client = setup.client
    local record = {}
    local own = {}
    local moved, offline = 0, 0

    local function merge(a, b)
      local out = {}
      for k, v in pairs(a) do out[k] = v end
      for k, v in pairs(b) do out[k] = v end
      return out
    end

    -- Each step addresses its record afresh: a read of text replaces an entity's data.
    local function at(match)
      local ent = client:${Name}(nil)
      ent:data_set(merge(record, match))
      ent:match_set(match)
      return ent
    end

    -- The model's digest of what a read must return, independent of file_content.
    local function sha256(data)
      local sha = require("${luaPackage(model)}.utility.sha")
      return (sha.sha256(data):gsub(".", function(c) return string.format("%02x", c:byte()) end))
    end

    -- Offline, a read of content the flow did not write reads what the mock is seeded
    -- with: under the record it names, or the first by key, and under each the flow made.
    local function seed(match, slot)
      local first = match.id
      if first == nil then
        first = vs.keysof(vs.getpath(setup.data, "existing.${entity.name}"))[1]
      end
      local held = {}
      local function hold(id)
        held[tostring(id)] = {
          [slot == "" and "$body" or slot] = runner.file_content("bytes", 64, 0) }
      end
      if first ~= nil then hold(first) end
      for _, id in ipairs(own) do hold(id) end
      for _, f in ipairs(client.features or {}) do
        if f.name == "test" then
          f:_seed_slots({ [${lit(entity.name)}] = held })
        end
      end
    end
${lines.join('\n')}

${leftWrites(flow).map((text) => `    print(${lit('file: ' + flow.name + ' ' + text)})\n`).join('')}    print("file: ${flow.name} moved " .. moved .. " transfer(s), " .. offline .. " left to a live run")
  end)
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

  Content(`    -- CREATE
`)
  if (needsEnt) {
    Content(`    local ${entvar} = client:${entity.Name}(nil)
`)
  }

  if (hasDatvar) {
    Content(`    ${datavar} = helpers.to_map(vs.getprop(
      vs.getpath(setup.data, "new.${entity.name}"), "${ref}"))
`)
  } else {
    Content(`    local ${datavar} = helpers.to_map(vs.getprop(
      vs.getpath(setup.data, "new.${entity.name}"), "${ref}"))
`)
  }

  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`    ${datavar}["${key}"] = setup.idmap["${val}"]
`)
  }

  Content(`
    local ${datavar}_result, err = ${entvar}:create(${datavar}, nil)
    assert.is_nil(err)
    ${datavar} = helpers.to_map(type(${datavar}_result) == 'table' and ${datavar}_result.data_get and ${datavar}_result:data_get() or ${datavar}_result)
    assert.is_not_nil(${datavar})
`)
  if (null != ctx.entity.id) {
    Content(`    assert.is_not_nil(${datavar}[${rid(ctx.entity)}])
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

  Content(`    -- LIST
`)
  if (needsEnt) {
    Content(`    local ${entvar} = client:${entity.Name}(nil)
`)
  }

  const matchEntries = getMatchEntries(step)
  if (matchEntries.length === 0) {
    Content(`    local ${matchvar} = {}
`)
  } else {
    Content(`    local ${matchvar} = {
`)
    for (const [key, val] of matchEntries) {
      Content(`      ["${key}"] = setup.idmap["${val}"],
`)
    }
    Content(`    }
`)
  }
  Content(liveFill(entity, step, matchvar, flow))

  Content(`
    local ${listvar}_result, err = ${entvar}:list(${matchvar}, nil)
    assert.is_nil(err)
    assert.is_table(${listvar}_result)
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
    local found_item = vs.select(
      runner.entity_list_to_data(${listvar}_result),
      { ${luaKey(entityRecordIdField(entity))} = ${refDataVar}[${rid(entity)}] })
    assert.is_false(vs.isempty(found_item))
`)
      } else if ('ItemNotExists' === validator.apply && hasRefData && hasDataId) {
        const refDataVar = validRef + '_data'
        Content(`
    local not_found_item = vs.select(
      runner.entity_list_to_data(${listvar}_result),
      { ${luaKey(entityRecordIdField(entity))} = ${refDataVar}[${rid(entity)}] })
    assert.is_true(vs.isempty(not_found_item))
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

  Content(`    -- ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`    local ${entvar} = client:${entity.Name}(nil)
`)
  }
  Content(`    local ${datavar}_up = {
`)
  if (hasEntIdU) {
    Content(`      id = ${srcdatavar}[${rid(entity)}],
`)
  }

  if (step.d) {
    const dataEntries = Object.entries(step.d).filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    for (const [key] of dataEntries) {
      Content(`      ["${key}"] = setup.idmap["${key}"],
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
    local ${markdefvar}_name = "${fieldname}"
    local ${markdefvar}_value = "${fieldvalue}_" .. tostring(setup.now)
    ${datavar}_up[${markdefvar}_name] = ${markdefvar}_value
`)
      }
    }
  }

  Content(`
    local ${resdatavar}_result, err = ${entvar}:${step.o}(${datavar}_up, nil)
    assert.is_nil(err)
    local ${resdatavar} = helpers.to_map(type(${resdatavar}_result) == 'table' and ${resdatavar}_result.data_get and ${resdatavar}_result:data_get() or ${resdatavar}_result)
    assert.is_not_nil(${resdatavar})
`)
  if (hasEntIdU) {
    Content(sameId(liveRepeatsId(entity), `${resdatavar}[${rid(entity)}]`, `${datavar}_up["id"]`))
  }

  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        Content(`    assert.are.equal(${resdatavar}[${markdefvar}_name], ${markdefvar}_value)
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

  Content(`    -- LOAD
`)
  if (!hasEntVar) {
    Content(`    local ${entvar} = client:${entity.Name}(nil)
`)
  }
  if (!hasSrcData && (hasEntId || flowLoadReadsRecord(entity, step))) {
    Content(`    local ${srcdatavar}_raw = vs.items(helpers.to_map(
      vs.getpath(setup.data, "existing.${entity.name}")))
    local ${srcdatavar} = nil
    if #${srcdatavar}_raw > 0 then
      ${srcdatavar} = helpers.to_map(${srcdatavar}_raw[1][2])
    end
`)
  }
  if (hasEntId) {
    Content(`    local ${matchvar} = {
      id = ${srcdatavar}[${rid(entity)}],
    }
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}    local ${datavar}_loaded, err = ${entvar}:load(${matchvar}, nil)
    assert.is_nil(err)
    local ${datavar}_load_result = helpers.to_map(type(${datavar}_loaded) == 'table' and ${datavar}_loaded.data_get and ${datavar}_loaded:data_get() or ${datavar}_loaded)
    assert.is_not_nil(${datavar}_load_result)
${sameId(liveLoadComparesId(entity, flow), `${datavar}_load_result[${rid(entity)}]`, `${srcdatavar}[${rid(entity)}]`)}`)
  }
  else {
    Content(`    local ${matchvar} = {}
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}    local ${datavar}_loaded, err = ${entvar}:load(${matchvar}, nil)
    assert.is_nil(err)
    assert.is_not_nil(${datavar}_loaded)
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

  Content(`    -- REMOVE
`)
  if (needsEnt) {
    Content(`    local ${entvar} = client:${entity.Name}(nil)
`)
  }
  // Always match the prior-created entity by id to avoid mock-order flakes.
  Content(`    local ${matchvar} = {
      id = ${srcdatavar}[${rid(entity)}],
    }
${parentMatch(step, matchvar, entity, srcdatavar)}`)
  const checked = flowRemoveChecked(entity, step)
  if (checked) {
    Content(`    if not setup.live then
      local ${matchvar}_found, ${matchvar}_err = ${entvar}:load(${matchvar}, nil)
      assert.is_nil(${matchvar}_err)
      assert.are.equal(${srcdatavar}[${rid(entity)}], helpers.to_map(${matchvar}_found:data_get())[${rid(entity)}])
    end
`)
  }
  Content(`    local _, err = ${entvar}:remove(${matchvar}, nil)
    assert.is_nil(err)
`)
  if (checked) {
    Content(`    if not setup.live then
      local _, ${matchvar}_gone = ${entvar}:load(${matchvar}, nil)
      assert.is_true(type(${matchvar}_gone) == 'table' and nil ~= ${matchvar}_gone.not_found and ${matchvar}_gone:not_found(), "the removed record must not load")
    end
`)
  }
}



// The record field the entity's identity is read from, as a Lua string.
function rid(entity: any): string {
  return JSON.stringify(entityRecordIdField(entity))
}


const LIVE_PACE = `    if setup.live then
      runner.live_pace()
    end
`


// A result's identity matches the one asked for, live only as the live
// entity harness compares it.
function sameId(compares: boolean, result: string, expected: string): string {
  const check = `assert.is_true(runner.live_same_id(${result}, ${expected}))`
  return !compares ? `    if not setup.live then
      ${check}
    end
` : `    ${check}
`
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  const field = entityRecordIdField(entity)
  return 'id' === field ? '' : `
  for _, rec in pairs(((entity_data["existing"] or {})[${JSON.stringify(entity.name)}]) or {}) do
    if type(rec) == "table" and rec["id"] ~= nil then
      rec[${JSON.stringify(field)}] = rec["id"]
    end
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
  return 0 === fills.length + omit.length ? '' : `    if setup.live then
${fills.map(([k, ex]) => `      ${matchvar}[${JSON.stringify(k)}] = ${formatLuaValue(ex)}\n`).join('')}${liveOmit(omit, matchvar, '      ')}    end
`
}


// A binding the live route does not take is sent only as *_ENTID gives it.
function liveOmit(omit: [string, string][], matchvar: string, indent: string): string {
  return omit.map(([name, key]) => `${indent}if setup.synthetic_only or setup.idmap[${JSON.stringify(key)}] == nil then
${indent}  ${matchvar}[${JSON.stringify(name)}] = nil
${indent}end
`).join('')
}


function parentMatch(step: any, matchvar: string, entity?: any, srcdatavar?: string): string {
  const own = null == srcdatavar ? [] : flowOwnIdParams(entity, step)
  return Object.entries(step.m || {})
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    .map(([key, val]: any) => own.includes(key) ?
      `    ${matchvar}["${key}"] = ${srcdatavar}["${key}"] or ${srcdatavar}[${rid(entity)}]
` : `    ${matchvar}["${key}"] = setup.idmap["${key}"] or setup.idmap["${val}"]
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
    return parentMatch(step, matchvar) + (0 === own.length ? '' : `    if not setup.live then
${own.map((arg) => `      do
        local own = ${srcdatavar}["${arg.field}"]
        if type(own) == "string" or type(own) == "number" or type(own) == "boolean" then
          ${matchvar}["${arg.name}"] = own
        end
      end
`).join('')}    end
`)
  }
  return route.args.map((arg) => {
    const bound = arg.idmap.map((key) => `setup.idmap["${key}"]`).join(' or ')
    return null == arg.field ? `    ${matchvar}["${arg.name}"] = ${bound}
` : `    do
      local own = ${srcdatavar}["${arg.field}"]
      if type(own) == "string" or type(own) == "number" or type(own) == "boolean" then
        ${matchvar}["${arg.name}"] = own
      else
        ${matchvar}["${arg.name}"] = ${bound}
      end
    end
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


// A feature whose PreSpec hook raises, counting the PreUnexpected calls it sees.
function failHookClass(model: any, entity: ModelEntity): string {
  return `
local BaseFeature = require("${luaPackage(model)}.feature.base_feature")

local FailHook = {}
FailHook.__index = FailHook
setmetatable(FailHook, { __index = BaseFeature })

function FailHook.new()
  local self = setmetatable(BaseFeature.new(), FailHook)
  self.name = "failhook"
  self.unexpected = 0
  return self
end

function FailHook:init(_ctx, _options) end
function FailHook:PreSpec(_ctx) error("${entity.name} hook failed") end
function FailHook:PreUnexpected(_ctx) self.unexpected = self.unexpected + 1 end

local function errtext(err)
  if type(err) == "table" then
    return tostring(err.msg or err.message or "")
  end
  return tostring(err)
end
`
}


// A failed operation raises from a stream as it fails the operation: a
// transport failure, and a hook that rejects the call. A raising hook fires
// PreUnexpected, and under throw false the call returns no error. The
// caller's ctrl stays its own.
function failureTests(model: any, entity: ModelEntity): string {
  const Entity = entity.Name
  return `
  it("should report a failed stream", function()
    local offline = { net = { offline = true } }
    local ok, err = pcall(function()
      for _ in sdk.test(offline, nil):${Entity}(nil):stream("list", nil, nil) do end
    end)
    assert.is_false(ok)
    assert.truthy(string.find(errtext(err), "offline", 1, true))

    for _ in sdk.test(offline, nil):${Entity}(nil):stream("list", nil, { ctrl = { throw = false } }) do end

    local config = require("${luaPackage(model)}.config_shared")()
    if type(config.feature) == "table" and config.feature.rbac ~= nil then
      local denied = sdk.test(nil, runner.at_path({ feature = { rbac = { active = true,
        rules = { ["${entity.name}.list"] = "nobody" } } } }))
      local dok, derr = pcall(function()
        for _ in denied:${Entity}(nil):stream("list", nil, nil) do end
      end)
      assert.is_false(dok)
      assert.are.equal("rbac_denied", type(derr) == "table" and derr.code or nil)
    end
  end)

  it("should leave the caller's ctrl", function()
    local explain = {}
    local ctrl = { explain = explain }
    for _ in sdk.test(nil, nil):${Entity}(nil):stream("list", nil, { ctrl = ctrl }) do end
    assert.is_nil(ctrl.stream)
    assert.are.equal(explain, ctrl.explain)
    assert.is_not_nil(next(explain))
  end)

  it("should fire PreUnexpected", function()
    local hook = FailHook.new()
    local client = runner.extended_client({ feature = { test = { active = true } }, extend = { hook } })

    local out, err = client:${Entity}(nil):list(nil, nil)
    assert.is_nil(out)
    assert.truthy(string.find(errtext(err), "hook failed", 1, true))
    assert.is_true(hook.unexpected > 0)

    local fired = hook.unexpected
    out, err = client:${Entity}(nil):list(nil, { throw = false })
    assert.is_nil(err)
    assert.is_true(hook.unexpected > fired)
  end)
`
}


// An invalid request fails with validate's own error, before it is sent.
function validateTest(model: any, entity: ModelEntity): string {
  const bad = invalidRequest(entity)
  if (null == bad) {
    return ''
  }
  const args = Object.entries(bad.args)
    .map(([k, v]) => '[' + JSON.stringify(k) + '] = ' + formatLuaValue(v)).join(', ')
  return `
  it("should refuse an invalid request", function()
    local config = require("${luaPackage(model)}.config_shared")()
    if type(config.feature) ~= "table" or config.feature.validate == nil then
      pending("feature not present in this SDK: validate")
      return
    end
    local client = sdk.test(nil, runner.at_path({ feature = { validate = { active = true } } }))
    local _, err = client:${entity.Name}(nil):${bad.op}({ ${args} }, nil)
    assert.are.equal("validate_failed", type(err) == "table" and err.code or nil)
  end)
`
}


export {
  TestEntity
}
