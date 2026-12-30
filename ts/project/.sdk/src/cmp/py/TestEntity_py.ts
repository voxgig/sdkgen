import { flowSteps, leftWrites, opReachable, validateSeeds, fact, fileContentDigest, hasLiveScenarios, routeCall, routeParams, routeDirectPath } from '@voxgig/sdkgen'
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

import { pyAccessor } from './Language_py'


// The live prologue of a flow built from offline fixtures: blocked without
// the ids it binds, and a create-less load reading the first listed record.
function liveFlowGate(entity: any, needs: any, identity: any, entidEnv: string): string {
  let out = ''
  if (null != needs.examples) {
    out += `        if setup["live"]:
            for _live_key, _live_ex in {${needs.examples
      .map(([k, ex]: any) => JSON.stringify(k) + ': ' + pyLit(ex)).join(', ')}}.items():
                if setup.get("synthetic_only") or setup["idmap"].get(_live_key) is None:
                    setup["idmap"][_live_key] = _live_ex
`
  }
  if (0 < needs.keys.length) {
    out += `        if setup["live"]:
            for _live_key in [${needs.keys.map((k: string) => JSON.stringify(k)).join(', ')}]:
                if setup.get("synthetic_only") or setup["idmap"].get(_live_key) is None:
                    runner.live_miss(LIVE_STRICT, f"Live entity test blocked: needs {_live_key} via ${entidEnv}")
`
  }
  if (null != needs.blocked) {
    out += `        if setup["live"]:
            runner.live_miss(LIVE_STRICT, "Live entity test blocked: " + ${JSON.stringify(needs.blocked)})
`
  }
  out += '        client = setup["client"]\n'
  if (null != needs.record) {
    const id = `setup["idmap"].get(${JSON.stringify(needs.record)})`
    out += `        if setup["live"]:
            runner.live_existing(setup, LIVE_STRICT, ${JSON.stringify(entity.name)},
                                 lambda: [{"id": ${id}}], ${JSON.stringify(identity.field)}, ${id})
`
  }
  if (null != needs.discover) {
    const match = '{' + Object.entries(needs.discover)
      .map(([k, v]: any) => `${JSON.stringify(k)}: setup["idmap"].get(${JSON.stringify(v)})`)
      .concat(liveRouteExamples(entity, 'list', Object.keys(needs.discover))
        .map(([k, ex]) => `${JSON.stringify(k)}: ${pyLit(ex)}`)).join(', ') + '}'
    const omit = needs.unrouted || []
    out += `        if setup["live"]:
            _live_id = None if setup.get("synthetic_only") else setup["idmap"].get(${JSON.stringify(identity.key)})
${undefined === identity.ex ? '' : `            if _live_id is None:
                _live_id = ${pyLit(identity.ex)}
`}${0 === omit.length ? '' : `            _live_match = ${match}
${liveOmit(omit, '_live_match', '            ')}`}            runner.live_pace()
            runner.live_existing(setup, LIVE_STRICT, ${JSON.stringify(entity.name)},
                                 lambda: client.${pyAccessor(entity.Name)}(None).list(${0 === omit.length ? match : '_live_match'}, None),
                                 ${JSON.stringify(identity.field)}, _live_id)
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
    ? `\n        "${ENVVAR.apikey}": "",${authSecret ? `\n        "${ENVVAR.secret}": "",` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `\n                **runner.credential(env.get("${ENVVAR.apikey}")${authSecret ? `, env.get("${ENVVAR.secret}")` : ''}),`
    : ''

  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: make_options raises rather than
  // request a URL with a literal `{account_id}` in it. Taken from the
  // environment, the same way the apikey is.
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n        "${ENVVAR.server[v.name]}": ${JSON.stringify(v.dflt)},`).join('')
  const serverLiveField = 0 === svars.length ? '' :
    `\n                "server": {"variable": {` +
    svars.map((v: any) =>
      `\n                    "${v.name}": env.get("${ENVVAR.server[v.name]}"),`).join('') +
    `\n                }},`


  const idnames = [...new Set([...(dobasic ? buildIdNames(entity, basicflow) : []),
    ...(dofile ? buildIdNames(entity, fileflow) : [])])]
  const idnamesStr = idnames.map(n => `"${n}"`).join(', ')

  const allSteps = (dobasic ? Object.values(flowSteps(basicflow)) : []) as any[]
  const updateData = Object.entries(Object.assign({}, ...allSteps
    .filter((s: any) => 'update' === s.o || 'patch' === s.o).map((s: any) => s.d || {})))
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  const aliases = updateData.map(([k, v]: any) => [k, v])

  const genCtx: GenCtx = { model, entity, flow: basicflow as ModelEntityFlow, PROJUPPER }

  const strict = liveStrict(model, target.name)
  const entidEnv = ENVVAR.entid[entity.name]

  // The stream test streams the "list" op with no match and asserts a 3-item
  // collection, so it only applies to an entity whose list a bare call can
  // reach: not one without a list (e.g. Batch = create/load), not a nested
  // list needing its parent's id, and not one whose routes all need an action.
  const hasList = opReachable((entity.op as any)?.list, [])

  File({ name: 'test_' + entity.name + '_entity.' + target.ext }, () => {

    Content(`# ${entity.Name} entity test

import json
import os
import time
${dofile ? 'import hashlib\n' : ''}
import pytest

from ${model.const.Name.toLowerCase()}_sdk.utility.voxgig_struct import voxgig_struct as vs
from ${model.const.Name.toLowerCase()}_sdk import ${model.const.Name}SDK
from ${model.const.Name.toLowerCase()}_sdk.core import helpers
from ${model.const.Name.toLowerCase()}_sdk.config import shared_config
from ${model.const.Name.toLowerCase()}_sdk.feature.base_feature import ${model.const.Name}BaseFeature

_TEST_DIR = os.path.dirname(os.path.abspath(__file__))
from test import runner
${hasList ? failHookClass(model, entity) : ''}


${liveStrictNote(strict, '#')}
LIVE_STRICT = ${strict ? 'True' : 'False'}


class Test${entity.Name}Entity:

    def test_should_create_instance(self):
        testsdk = ${model.const.Name}SDK.test(None, None)
        ent = testsdk.${pyAccessor(entity.Name)}(None)
        assert ent is not None
${hasList ? `
    def test_should_stream(self):
        # The entity stream(action, ...) method runs the op
        # pipeline and yields result items. With the streaming feature active
        # it yields the feature's incremental output; otherwise it falls back
        # to the materialised list so stream always yields.
        seed = {
            "entity": {
                "${entity.name}": {
                    "s1": {"id": "s1"},
                    "s2": {"id": "s2"},
                    "s3": {"id": "s3"},
                }
            }
        }

        # Fallback: streaming inactive -> yields the materialised list items.
        base = ${model.const.Name}SDK.test(seed, None)
        seen = list(base.${pyAccessor(entity.Name)}(None).stream("list", None, None))
        assert len(seen) == 3

        # Inbound: streaming active -> yields each item from the feature.
        from ${model.const.Name.toLowerCase()}_sdk.config import shared_config
        cfg = shared_config()
        if isinstance(cfg.get("feature"), dict) and "streaming" in cfg["feature"]:
            sdk = ${model.const.Name}SDK.test(
                seed, runner.at_path({"feature": {"streaming": {"active": True}}}))
            got = []
            for item in sdk.${pyAccessor(entity.Name)}(None).stream("list", None, None):
                if isinstance(item, list):
                    got.extend(item)
                else:
                    got.append(item)
            assert len(got) == 3
${failureTests(model, entity)}${validateListTest(model, entity)}` : ''}${validateTest(model, props.entity)}${routeTest(model, entity)}${dofile ? fileFlowTest(model, entity, fileflow, ENVVAR) : ''}`)

    if (dobasic) {
    Content(`
${strict ? '' : `    @runner.live_observe("${ENVVAR.live}", LIVE_STRICT)\n`}    def test_should_run_basic_flow(self):
        setup = _${entity.name}_basic_setup(None)
        # Per-op sdk-test-control.json skip — basic test exercises a flow with
        # multiple ops; skipping any one skips the whole flow (steps depend
        # on each other).
        _live = setup.get("live", False)
        for _op in [${(Array.from(new Set((flowSteps(basicflow) as any[]).map((s: any) => s.o).filter(Boolean)))).map(o => `"${o}"`).join(', ')}]:
            _skip, _reason = runner.is_control_skipped("entityOp", "${entity.name}." + _op, "live" if _live else "unit")
            if _skip:
                pytest.skip(_reason or "skipped via sdk-test-control.json")
                return
`)

    const flowBody = (flow: any) => {
      const steps = flowSteps(flow) as any[]
      Content(liveFlowGate(entity, liveFlowNeeds(entity, flow), liveIdentity(entity, flow), entidEnv) + '\n')

      // Check if the flow has a create step
      const flowHasCreate = steps.some((s: any) => s.o === 'create')
      if (!flowHasCreate) {
        Content(`        # Bootstrap entity data from existing test data.
        ${entity.name}_ref01_data_raw = vs.items(helpers.to_map(
            vs.getpath(setup["data"], "existing.${entity.name}")))
        ${entity.name}_ref01_data = None
        if len(${entity.name}_ref01_data_raw) > 0:
            ${entity.name}_ref01_data = helpers.to_map(${entity.name}_ref01_data_raw[0][1])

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

    // A python block cannot hold steps emitted at the method's own indent,
    // so the steps a live run keeps go in a method of their own.
    const gates = liveGates(entity, basicflow)
    const method = (getOnly: boolean) => getOnly ? '_run_get_only_flow' : '_run_live_flow'
    for (const { getOnly, plan, runs } of gates) {
      Content(`        if setup["live"]${getOnly ? ` and os.environ.get(${JSON.stringify(LIVE_GETONLY_ENV)}) == "TRUE"` : ''}:
${liveExcludedLines(plan).map((line) => '            print(' + pyLit(line) + ')\n').join('')}${runs ?
  '            return self.' + method(getOnly) + '(setup)\n' :
  '            pytest.skip(' + pyLit(liveExcludedSummary(plan)) + ')\n'}
`)
    }

    flowBody(basicflow)

    for (const { getOnly, plan } of gates.filter((gate) => gate.runs)) {
      Content(`
    def ${method(getOnly)}(self, setup):
`)
      flowBody(plan.flow)
    }
    }

    Content(`

def _${entity.name}_basic_setup(extra):
    runner.load_env_local()
    # Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
    extra = extra or {"feature": {"rbac": {"permissions": ["*"]}, "validate": {"active": False}}}

    entity_data_file = os.path.join(_TEST_DIR, "../${ctx$.stdrep.SDKREL}/.sdk/test/entity/${entity.name}/${entity.Name}TestData.json")
    with open(entity_data_file, "r", encoding="utf-8") as f:
        entity_data_source = f.read()

    entity_data = json.loads(entity_data_source)
${fixtureIdentity(entity)}
    options = {}
    options["entity"] = entity_data.get("existing")

    client = ${model.const.Name}SDK.test(options, runner.at_path(extra))

`)

    // Generate idmap via vs.transform
    Content(`    # Generate idmap via transform.
    idmap = vs.transform(
        [${idnamesStr}],
        {
            "\`$PACK\`": ["", {
                "\`$KEY\`": "\`$COPY\`",
                "\`$VAL\`": ["\`$FORMAT\`", "upper", "\`$COPY\`"],
            }],
        }
    )

`)

    Content(`    # Whether *_ENTID supplied the idmap, read before env_override consumes
    # it: without it, the ids a live flow binds are the fixture's synthetic ones.
    _entid_env_raw = os.environ.get(
        "${ENVVAR.entid[entity.name]}")
    _idmap_overridden = _entid_env_raw is not None and _entid_env_raw.strip().startswith("{")

    env = runner.env_override({
        "${ENVVAR.entid[entity.name]}": idmap,
        "${ENVVAR.live}": "FALSE",
        "${PROJUPPER}_TEST_EXPLAIN": "FALSE",${apikeyEnvEntry}${serverEnvEntry}
    })

    idmap_resolved = helpers.to_map(
        env.get("${ENVVAR.entid[entity.name]}"))
    if idmap_resolved is None:
        idmap_resolved = helpers.to_map(idmap)
`)

    // Add aliases
    for (const [key, val] of aliases) {
      Content(`    if idmap_resolved.get("${key}") is None:
        idmap_resolved["${key}"] = idmap_resolved.get("${val}")
`)
    }

    Content(`
    if env.get("${ENVVAR.live}") == "TRUE":
        merged_opts = vs.merge([
            # FIRST, so the generated fields below win: sdk-test-control.json's
            # test.client.options adds to the live client, it does not
            # redirect it.
            runner.live_client_options(),
            {${apikeyLiveField}${serverLiveField}
            },
            extra or {},
        ])
        client = ${model.const.Name}SDK(runner.at_path(helpers.to_map(merged_opts)))

    _live = env.get("${ENVVAR.live}") == "TRUE"
    return {
        "client": client,
        "data": entity_data,
        "idmap": idmap_resolved,
        "env": env,
        "explain": env.get("${PROJUPPER}_TEST_EXPLAIN") == "TRUE",
        "live": _live,
        "synthetic_only": _live and not _idmap_overridden,
        "now": int(time.time() * 1000),
    }
`)
  })
})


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

  Content(`        # CREATE
`)
  if (needsEnt) {
    Content(`        ${entvar} = client.${pyAccessor(entity.Name)}(None)
`)
  }

  if (hasDatvar) {
    Content(`        ${datavar} = helpers.to_map(vs.getprop(
            vs.getpath(setup["data"], "new.${entity.name}"), "${ref}"))
`)
  } else {
    Content(`        ${datavar} = helpers.to_map(vs.getprop(
            vs.getpath(setup["data"], "new.${entity.name}"), "${ref}"))
`)
  }

  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`        ${datavar}["${key}"] = setup["idmap"]["${val}"]
`)
  }

  const hasEntIdC = null != ctx.entity.id

  Content(`
        ${datavar} = helpers.to_map(runner.entity_data(${entvar}.create(${datavar}, None)))
        assert ${datavar} is not None
`)
  if (hasEntIdC) {
    Content(`        assert ${datavar}[${rid(ctx.entity)}] is not None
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

  Content(`        # LIST
`)
  if (needsEnt) {
    Content(`        ${entvar} = client.${pyAccessor(entity.Name)}(None)
`)
  }

  const matchEntries = getMatchEntries(step)
  if (matchEntries.length === 0) {
    Content(`        ${matchvar} = {}
`)
  } else {
    Content(`        ${matchvar} = {
`)
    // *_ENTID may not give a binding the live route does not take.
    const unrouted = liveUnrouted(entity, step, flow).map(([name]) => name)
    for (const [key, val] of matchEntries) {
      Content(unrouted.includes(key) ? `            "${key}": setup["idmap"].get("${val}"),
` : `            "${key}": setup["idmap"]["${val}"],
`)
    }
    Content(`        }
`)
  }
  Content(liveFill(entity, step, matchvar, flow))

  Content(`
        ${listvar}_result = ${entvar}.list(${matchvar}, None)
        assert isinstance(${listvar}_result, list)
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
        found_item = vs.select(
            runner.entity_list_to_data(${listvar}_result),
            {${rid(entity)}: ${refDataVar}[${rid(entity)}]})
        assert not vs.isempty(found_item)
`)
      } else if ('ItemNotExists' === validator.apply && hasRefData && hasDataId) {
        const refDataVar = validRef + '_data'
        Content(`
        not_found_item = vs.select(
            runner.entity_list_to_data(${listvar}_result),
            {${rid(entity)}: ${refDataVar}[${rid(entity)}]})
        assert vs.isempty(not_found_item)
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

  Content(`        # ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`        ${entvar} = client.${pyAccessor(entity.Name)}(None)
`)
  }
  Content(`        ${datavar}_up = {
`)
  if (hasEntIdU) {
    Content(`            "id": ${srcdatavar}[${rid(entity)}],
`)
  }

  if (step.d) {
    const dataEntries = Object.entries(step.d).filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    for (const [key] of dataEntries) {
      Content(`            "${key}": setup["idmap"]["${key}"],
`)
    }
  }

  Content(`        }
`)
  Content(parentMatch(step, `${datavar}_up`, entity, hasEntIdU ? srcdatavar : undefined))

  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        const fieldname = step.i.textfield
        const fieldvalue = spec.def?.mark ?? `Mark01-${ref}`
        Content(`
        ${markdefvar}_name = "${fieldname}"
        ${markdefvar}_value = "${fieldvalue}_" + str(setup["now"])
        ${datavar}_up[${markdefvar}_name] = ${markdefvar}_value
`)
      }
    }
  }

  Content(`
        ${resdatavar} = helpers.to_map(runner.entity_data(${entvar}.${step.o}(${datavar}_up, None)))
        assert ${resdatavar} is not None
`)
  if (hasEntIdU) {
    Content(sameId(liveRepeatsId(entity), `${resdatavar}.get(${rid(entity)})`, `${datavar}_up["id"]`))
  }

  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        Content(`        assert ${resdatavar}[${markdefvar}_name] == ${markdefvar}_value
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

  Content(`        # LOAD
`)
  if (!hasEntVar) {
    Content(`        ${entvar} = client.${pyAccessor(entity.Name)}(None)
`)
  }
  if (!hasSrcData && (hasEntId || flowLoadReadsRecord(entity, step))) {
    Content(`        ${srcdatavar}_raw = vs.items(helpers.to_map(
            vs.getpath(setup["data"], "existing.${entity.name}")))
        ${srcdatavar} = None
        if len(${srcdatavar}_raw) > 0:
            ${srcdatavar} = helpers.to_map(${srcdatavar}_raw[0][1])
`)
  }
  if (hasEntId) {
    Content(`        ${matchvar} = {
            "id": ${srcdatavar}[${rid(entity)}],
        }
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}        ${datavar}_loaded = ${entvar}.load(${matchvar}, None)
        ${datavar}_load_result = helpers.to_map(runner.entity_data(${datavar}_loaded))
        assert ${datavar}_load_result is not None
${sameId(liveLoadComparesId(entity, flow), `${datavar}_load_result.get(${rid(entity)})`, `${srcdatavar}[${rid(entity)}]`)}`)
  }
  else {
    Content(`        ${matchvar} = {}
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}        ${datavar}_loaded = ${entvar}.load(${matchvar}, None)
        assert ${datavar}_loaded is not None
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

  Content(`        # REMOVE
`)
  if (needsEnt) {
    Content(`        ${entvar} = client.${pyAccessor(entity.Name)}(None)
`)
  }
  // Always match the prior-created entity by id to avoid mock-order flakes.
  Content(`        ${matchvar} = {
            "id": ${srcdatavar}[${rid(entity)}],
        }
${parentMatch(step, matchvar, entity, srcdatavar)}`)
  const checked = flowRemoveChecked(entity, step)
  if (checked) {
    Content(`        if not setup["live"]:
            assert helpers.to_map(runner.entity_data(${entvar}.load(${matchvar}, None)))[${rid(entity)}] == ${srcdatavar}[${rid(entity)}]
`)
  }
  Content(`        ${entvar}.remove(${matchvar}, None)
`)
  if (checked) {
    Content(`        if not setup["live"]:
            try:
                ${entvar}.load(${matchvar}, None)
                ${matchvar}_gone = False
            except Exception as err:
                ${matchvar}_gone = True is getattr(err, "not_found", False)
            assert ${matchvar}_gone, "the removed record must not load"
`)
  }
}



// The record field the entity's identity is read from, as a Python string.
function rid(entity: any): string {
  return JSON.stringify(entityRecordIdField(entity))
}


const LIVE_PACE = `        if setup["live"]:
            runner.live_pace()
`


// A result's identity matches the one asked for, live only as the live
// entity harness compares it.
function sameId(compares: boolean, result: string, expected: string): string {
  const check = `assert runner.live_same_id(${result}, ${expected})`
  return !compares ? `        if not setup["live"]:
            ${check}
` : `        ${check}
`
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  const field = entityRecordIdField(entity)
  return 'id' === field ? '' : `
    for rec in ((entity_data.get("existing") or {}).get(${JSON.stringify(entity.name)}) or {}).values():
        if isinstance(rec, dict) and rec.get("id") is not None:
            rec[${JSON.stringify(field)}] = rec["id"]
`
}


// A child's route names its parents, and an entity no earlier step has
// filled knows none of them, so the call itself gives each parent id. A live
// ENTID may key a parent by its field name, the fixture by its own name.
// A live step sends each example its route requires and the step leaves unbound.
function liveFill(entity: any, step: any, matchvar: string, flow: any): string {
  const fills = liveStepExamples(entity, step, flow)
  const omit = liveUnrouted(entity, step, flow)
  return 0 === fills.length + omit.length ? '' : `        if setup["live"]:
${fills.map(([k, ex]) => `            ${matchvar}[${JSON.stringify(k)}] = ${pyLit(ex)}\n`).join('')}${liveOmit(omit, matchvar, '            ')}`
}


// A binding the live route does not take is sent only as *_ENTID gives it.
function liveOmit(omit: [string, string][], matchvar: string, indent: string): string {
  return omit.map(([name, key]) => `${indent}if setup.get("synthetic_only") or setup["idmap"].get(${JSON.stringify(key)}) is None:
${indent}    ${matchvar}.pop(${JSON.stringify(name)}, None)
`).join('')
}


function parentMatch(step: any, matchvar: string, entity?: any, srcdatavar?: string): string {
  const own = null == srcdatavar ? [] : flowOwnIdParams(entity, step)
  return Object.entries(step.m || {})
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    .map(([key, val]: any) => own.includes(key) ?
      `        ${matchvar}["${key}"] = ${srcdatavar}.get("${key}", ${srcdatavar}[${rid(entity)}])
` : `        ${matchvar}["${key}"] = setup["idmap"].get("${key}") or setup["idmap"].get("${val}")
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
    return parentMatch(step, matchvar) + (0 === own.length ? '' : `        if not setup["live"]:
${own.map((arg) => `            if isinstance(${srcdatavar}.get("${arg.field}"), (str, int, float)):
                ${matchvar}["${arg.name}"] = ${srcdatavar}["${arg.field}"]
`).join('')}`)
  }
  return route.args.map((arg) => {
    const bound = arg.idmap.map((key) => `setup["idmap"].get("${key}")`).join(' or ')
    const own = `${srcdatavar}.get("${arg.field}")`
    return `        ${matchvar}["${arg.name}"] = ${null == arg.field ? bound :
      `${own} if isinstance(${own}, (str, int, float)) else ${bound}`}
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
function failHookClass(model: Model, entity: ModelEntity): string {
  return `

class _FailHook(${model.const.Name}BaseFeature):
    def __init__(self):
        super().__init__()
        self.name = "failhook"
        self.unexpected = 0

    def init(self, ctx, options):
        pass

    def PreSpec(self, ctx):
        raise RuntimeError("${entity.name} hook failed")

    def PreUnexpected(self, ctx):
        self.unexpected += 1
`
}


// A failed operation raises from a stream as it does from the operation: a
// transport failure, and a hook that rejects the call. A raising hook fires
// PreUnexpected. The caller's ctrl stays its own.
function failureTests(model: Model, entity: ModelEntity): string {
  const Name = model.const.Name
  const Entity = entity.Name
  return `
    def test_should_report_a_failed_stream(self):
        offline = {"net": {"offline": True}}
        with pytest.raises(Exception, match="offline"):
            list(${Name}SDK.test(offline, None).${pyAccessor(Entity)}(None).stream("list", None, None))

        quiet = {"ctrl": {"throw": False}}
        list(${Name}SDK.test(offline, None).${pyAccessor(Entity)}(None).stream("list", None, quiet))

        if "rbac" in (shared_config().get("feature") or {}):
            denied = ${Name}SDK.test(
                None, runner.at_path({"feature": {"rbac": {"active": True, "rules": {"${entity.name}.list": "nobody"}}}}))
            with pytest.raises(Exception) as err:
                list(denied.${pyAccessor(Entity)}(None).stream("list", None, None))
            assert "rbac_denied" == getattr(err.value, "code", None)

    def test_should_leave_the_callers_ctrl(self):
        explain = {}
        ctrl = {"explain": explain}
        list(${Name}SDK.test(None, None).${pyAccessor(Entity)}(None).stream("list", None, {"ctrl": ctrl}))
        assert ["explain"] == list(ctrl.keys())
        assert explain is ctrl["explain"] and 0 < len(explain)

    def test_should_fire_pre_unexpected(self):
        hook = _FailHook()
        client = runner.extended_client({"feature": {"test": {"active": True}}, "extend": [hook]})
        with pytest.raises(Exception, match="hook failed"):
            client.${pyAccessor(Entity)}(None).list(None, None)
        assert 0 < hook.unexpected

        fired = hook.unexpected
        assert client.${pyAccessor(Entity)}(None).list(None, {"throw": False}) is None
        assert fired < hook.unexpected
`
}


// An invalid request fails with validate's own error, before it is sent.
function validateTest(model: Model, entity: ModelEntity): string {
  const bad = invalidRequest(entity)
  if (null == bad) {
    return ''
  }
  const args = Object.entries(bad.args)
    .map(([k, v]) => JSON.stringify(k) + ': ' + pyLit(v)).join(', ')
  return `
    def test_should_refuse_an_invalid_request(self):
        if "validate" not in (shared_config().get("feature") or {}):
            pytest.skip("feature not present in this SDK: validate")
        client = ${model.const.Name}SDK.test(
            None, runner.at_path({"feature": {"validate": {"active": True}}}))
        with pytest.raises(Exception) as err:
            client.${pyAccessor(entity.Name)}(None).${bad.op}({${args}}, None)
        assert "validate_failed" == getattr(err.value, "code", None)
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
  const literal = (args: { name: string, value: string | number }[]) =>
    '{' + args.map((p) => JSON.stringify(p.name) + ': ' + pyLit(p.value)).join(', ') + '}'
  const SDK = model.const.Name + 'SDK'
  const E = pyAccessor(entity.Name)
  const open = 0 === rivals.length
  return `
    def test_should_take_create_route_params(self):
        clean = {"active": False}
        given = ${literal(params)}
        rest = ${literal(rest)}
        client = ${SDK}.test(None, runner.at_path({"clean": clean}))
${open ? `        dflt = ${SDK}.test(None, runner.at_path({"clean": clean, "params": given}))` :
      `        print("create-route: ${entity.name}.create takes its route parameters from the data alone, as another route takes ${rivals.join(' and ')}")`}
        for ent, data in [(client.${E}(None), {**given, **rest})${
      open ? `, (client.${E}(given), rest),\n                          (dflt.${E}(None), rest)` : ''}]:
            explain = {}
            assert ent.create(dict(data), {"explain": explain}) is ent
            for val in given.values():
                assert str(val) in explain["fetchdef"]["url"], explain["fetchdef"]["url"]
${directRouteTest(model, entity)}`
}


// A direct() call of the create's route, written as the API names its
// placeholders, takes them from the params option under the model's names.
function directRouteTest(model: Model, entity: ModelEntity): string {
  const path = routeDirectPath(model, (entity.op as any)?.create)
  if ('' === path) {
    return ''
  }
  const given = '{' + routeParams((entity.op as any)?.create)
    .map((p) => JSON.stringify(p.name) + ': ' + pyLit(p.value)).join(', ') + '}'
  return `
    def test_should_take_direct_route_params(self):
        given = ${given}
        fetchdef = ${model.const.Name}SDK.test(None, runner.at_path({"params": given})).prepare(
            {"path": ${JSON.stringify(path)}, "method": "GET"})
        for val in given.values():
            assert str(val) in fetchdef["url"], fetchdef["url"]
`
}


// A list response is checked record by record, not entity by entity.
function validateListTest(model: Model, entity: ModelEntity): string {
  const seeds = validateSeeds(entity)
  if (null == seeds) {
    return ''
  }
  const SDK = model.const.Name + 'SDK'
  const seed = (rec: Record<string, any>) =>
    '{"entity": {' + JSON.stringify(entity.name) + ': {"v1": {' +
    Object.entries(rec).map(([k, v]) => JSON.stringify(k) + ': ' + pyLit(v)).join(', ') + '}}}}'
  return `
    def test_should_validate_each_listed_record(self):
        if "validate" not in (shared_config().get("feature") or {}):
            pytest.skip("feature not present in this SDK: validate")
        opts = runner.at_path({"feature": {"validate": {"active": True, "request": False, "response": True}}})
        listed = ${SDK}.test(${seed(seeds.valid)}, opts).${pyAccessor(entity.Name)}(None).list(None, None)
        assert ["v1"] == [ent.data_get().get("id") for ent in listed]
${null == seeds.invalid ? '' : `        with pytest.raises(Exception) as err:
            ${SDK}.test(${seed(seeds.invalid)}, opts).${pyAccessor(entity.Name)}(None).list(None, None)
        assert "validate_failed" == getattr(err.value, "code", None)
`}`
}


function pyLit(v: any): string {
  return true === v ? 'True' : false === v ? 'False' : JSON.stringify(v)
}


// The entity's file flow: each step moves content the model describes by
// size and seed, through the slot's handle, a binary field, or the raw body,
// and a read compares with what the flow wrote and with the digest the
// generator computed. Steps switched off are left out, as in a basic flow, and a
// write among them is named.
function fileFlowTest(model: any, entity: any, flow: any, ENVVAR: any): string {
  const Name = entity.Name
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const writes = steps.some((step: any) => 'create' === step.o ||
    (step.f || []).some((file: any) => 'put' === file.dir))
  const ops = [...new Set(steps.map((step: any) => step.o))]
  const created = steps.some((step: any) => 'create' === step.o)
  const rec = null == entity.id ? '"id"' : rid(entity)
  const content = (file: any) =>
    `runner.file_content(${JSON.stringify(file.content)}, ${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ?
    `client.binary.bytes(${content(file)})` : `${content(file)}.decode("utf-8")`
  const handle = (file: any) => '' === (file.action ?? '') ? 'binary()' :
    `binary(${JSON.stringify(file.action)})`
  const unsized = steps.some((step: any) => (step.f || []).some((file: any) =>
    'get' === file.dir && 'slot' === file.via && null == file.size))
  const digest = (file: any) => JSON.stringify(fileContentDigest(file.content, file.size, file.seed))

  const lines: string[] = []
  each(steps, (step: any) => {
    const files: any[] = step.f || []
    const sfx = step.i?.suffix ?? ''
    const match = '{' + Object.entries(step.m || {})
      .filter(([k]) => !k.endsWith('$'))
      .map(([k, v]) => `${JSON.stringify(k)}: ` + ('id' === k && created ? `record.get(${rec})` :
        '*' === v ? JSON.stringify(v) : `id_of(${JSON.stringify(v)}, ${JSON.stringify(k)})`))
      .join(', ') + '}'
    const args = (file: any, key: string, value: string) => `{**${match}, ` +
      ('' === (file.action ?? '') ? '' : `"$action": ${JSON.stringify(file.action)}, `) +
      `${JSON.stringify(key)}: ${value}}`

    lines.push(`
        # ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}`)

    if ('create' === step.o) {
      const create = 'create' + sfx
      lines.push(`        ${create} = dict(vs.getpath(setup["data"], ["new", ${JSON.stringify(entity.name)}, ${JSON.stringify(step.i?.ref ?? entity.name + '_ref01')}]) or {})`)
      for (const [k, v] of Object.entries(step.m || {})) {
        if (!k.endsWith('$')) lines.push(`        ${create}[${JSON.stringify(k)}] = setup["idmap"].get(${JSON.stringify(v)})`)
      }
      for (const file of files) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`        ${create}[${JSON.stringify(key)}] = ${source(file)}`)
        if ('' !== (file.action ?? '')) lines.push(`        ${create}["$action"] = ${JSON.stringify(file.action)}`)
      }
      lines.push(`        record = client.${pyAccessor(Name)}(None).create(${create}).data_get()
        assert record.get(${rec}) is not None${unsized ? `
        own.append(record.get("id"))` : ''}
        moved += ${files.length}`)
      return
    }

    if ('remove' === step.o) {
      lines.push(`        at(${match}).remove(${match})`)
      return
    }

    for (const file of files) {
      const got = 'got' + sfx
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`        at(${match}).${handle(file)}.put(${source(file)})`)
      }
      else if ('put' === file.dir && 'text' === file.content) {
        lines.push(`        if setup["live"]:
            at(${match}).${step.o}(${args(file, '$body', source(file))})`)
      }
      else if ('put' === file.dir) {
        lines.push(`        at(${match}).${step.o}(${args(file, 'field' === file.via ? file.field : '$body', source(file))})`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`        if not setup["live"]:
            seed(${true === file.first ? '{}' : match}, ${JSON.stringify(file.action ?? '')})`)
        }
        lines.push(`        ${got} = at(${match}).${handle(file)}.bytes()`)
        lines.push(null == file.size ? `        assert 0 < len(${got})` :
          `        assert ${got} == ${content(file)}
        assert ${digest(file)} == hashlib.sha256(${got}).hexdigest()`)
      }
      else {
        const select = '' === (file.action ?? '') ? '' : `, "$action": ${JSON.stringify(file.action)}`
        lines.push(`        if setup["live"]:
            ${got} = at(${match}).load({**${match}${select}}).data_get().get("$body")
            ${null == file.size ? `assert isinstance(${got}, str) and 0 < len(${got})` :
          `assert ${got} == ${content(file)}.decode("utf-8")
            assert ${digest(file)} == hashlib.sha256(${got}.encode("utf-8")).hexdigest()`}`)
      }
      // The mock keeps no text body: a text step runs live only.
      lines.push('text' === file.content ? `        if setup["live"]:
            moved += 1
        else:
            offline += 1` : '        moved += 1')
    }
  })

  return `

    def test_file_flow(self):
        live = os.environ.get(${JSON.stringify(ENVVAR.live)}) == "TRUE"
        if not live:
            for _op in ${JSON.stringify(ops)}:
                _skip, _reason = runner.is_control_skipped("entityOp", "${entity.name}." + _op, "unit")
                if _skip:
                    pytest.skip(_reason or "skipped via sdk-test-control.json")
${writes ? `        if live and os.environ.get(${JSON.stringify(LIVE_GETONLY_ENV)}) == "TRUE":
            pytest.skip("GET-only live run: the ${flow.name} flow writes")
` : ''}${hasLiveScenarios(model) ? `        if live:
            pytest.skip("Covered by live operation scenarios")
` : ''}        setup = _${entity.name}_basic_setup(None)
        client = setup["client"]
        record = {}
        moved = 0
        offline = 0

        # A step's identity: from the created record, else the setup's id map.
        def id_of(value, key):
            found = setup["idmap"].get(value)
            return found if found is not None else setup["idmap"].get(key)

        # Each step addresses its record afresh: a read of text replaces an entity's data.
        def at(match):
            ent = client.${pyAccessor(Name)}(None)
            ent.data_set({**record, **match})
            ent.match_set(match)
            return ent
${unsized ? `
        # Offline, a read of content the flow did not write reads what the mock is seeded
        # with: under the record it names, or the first by key, and under each the flow made.
        own = []

        def seed(match, slot):
            keys = vs.keysof(vs.getpath(setup["data"], "existing.${entity.name}"))
            first = keys[0] if keys else None
            sids = [first if match.get("id") is None else match["id"], *own]
            for feature in client.features:
                if callable(getattr(feature, "seed_slots", None)):
                    feature.seed_slots({${JSON.stringify(entity.name)}: {
                        str(sid): {slot or "$body": runner.file_content("bytes", 64, 0)}
                        for sid in sids if sid is not None}})
` : ''}${lines.join('\n')}

${leftWrites(flow).map((text) => `        print(${JSON.stringify('file: ' + flow.name + ' ' + text)})\n`).join('')}        print("file: ${flow.name} moved " + str(moved) + " transfer(s), " + str(offline) +
              " left to a live run")
`
}


export {
  TestEntity
}
