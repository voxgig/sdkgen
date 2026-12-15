import {
  flowSteps, opReachable, fact, fileContentDigest, hasLiveScenarios, entityClassName,
  entityCollection, routeParams, routeDirectPath,
} from '@voxgig/sdkgen'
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


// Convert snake_case to camelCase for Go variable names.
function goVar(name: string): string {
  return name.replace(/_([a-z0-9])/g, (_: any, c: string) => c.toUpperCase())
}


type GenCtx = {
  model: Model
  entity: ModelEntity
  gomodule: string
  flow: ModelEntityFlow
  PROJUPPER: string
}

type OpGen = (ctx: GenCtx, step: ModelEntityFlowStep, index: number) => void


const TestEntity = cmp(function TestEntity(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)
  const gomodule: string = props.gomodule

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
    ? `\n\t\t"${ENVVAR.apikey}":         "",${authSecret ? `\n\t\t"${ENVVAR.secret}":         "",` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `\n\t\t\t\t"apikey": env["${ENVVAR.apikey}"],${authSecret ? `\n\t\t\t\t"secret": env["${ENVVAR.secret}"],` : ''}`
    : ''


  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: makeOptions refuses rather than
  // request a URL with a literal `{account_id}` in it. Taken from the
  // environment, the same way the apikey is.
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n\t\t"${ENVVAR.server[v.name]}": ${JSON.stringify(v.dflt)},`).join('')
  const serverLiveField = 0 === svars.length ? '' :
    `\n\t\t\t\t"server": map[string]any{` +
    svars.map((v: any) =>
      `\n\t\t\t\t\t"${v.name}": env["${ENVVAR.server[v.name]}"],`).join('') +
    `\n\t\t\t\t},`

  const idnames = [...new Set([...(dobasic ? buildIdNames(entity, basicflow) : []),
    ...(dofile ? buildIdNames(entity, fileflow) : [])])]
  const idnamesStr = idnames.map(n => `"${n}"`).join(', ')

  // Get all update data entries for alias generation
  const allSteps = (dobasic ? Object.values(flowSteps(basicflow)) : []) as any[]
  const updateData = Object.entries(Object.assign({}, ...allSteps
    .filter((s: any) => 'update' === s.o || 'patch' === s.o).map((s: any) => s.d || {})))
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  const aliases = updateData.map(([k, v]: any) => [k, v])

  const genCtx: GenCtx = { model, entity, gomodule, flow: basicflow as ModelEntityFlow, PROJUPPER }

  const strict = liveStrict(model, target.name)
  const strictConst = entity.name + 'EntityLiveStrict'

  // fmt is only used by the TextFieldMark Update branch — omit the import
  // when no step needs it, otherwise Go's strict unused-import check fails.
  const needsFmt = allSteps.some((s: any) =>
    ('update' === s.o || 'patch' === s.o) &&
    s.i.textfield &&
    Array.isArray(s.s) &&
    s.s.some((sp: any) => sp.apply === 'TextFieldMark'))

  const filetest = dofile ? fileFlowTest(model, entity, fileflow, ENVVAR) : ''

  File({ name: entity.name + '_entity_test.' + target.ext }, () => {

    Content(`package sdktest

import (${dofile ? '\n\t"context"' : ''}
	"encoding/json"${needsFmt || dofile ? '\n\t"fmt"' : ''}
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	sdk "${gomodule}"
	"${gomodule}/core"${dofile ? `\n\tsdkentity "${gomodule}/entity"` : ''}

	vs "${gomodule}/utility/struct"
)

${liveStrictNote(strict, '//')}
const ${strictConst} = ${strict}

${hasList ? failHookType(entity) : ''}
func Test${entity.Name}Entity(t *testing.T) {
	t.Run("instance", func(t *testing.T) {
		testsdk := sdk.TestSDK(nil, nil)
		ent := testsdk.${entity.Name}(nil)
		if ent == nil {
			t.Fatal("expected non-nil ${entity.Name}Entity")
		}
	})
${hasList ? `
	// The entity Stream(action, ...) method runs the op pipeline and
	// returns a channel over result items. With the streaming feature active it
	// yields the feature's incremental output; otherwise it falls back to the
	// materialised list so Stream always yields.
	t.Run("stream", func(t *testing.T) {
		seed := map[string]any{
			"entity": map[string]any{
				"${entity.name}": map[string]any{
					"s1": map[string]any{"id": "s1"},
					"s2": map[string]any{"id": "s2"},
					"s3": map[string]any{"id": "s3"},
				},
			},
		}

		// Fallback: streaming inactive -> yields the materialised list items.
		base := sdk.TestSDK(seed, nil)
		var seen []any
		for si := range base.${entity.Name}(nil).Stream("list", nil, nil) {
			if si.Err != nil {
				t.Fatalf("stream failed: %v", si.Err)
			}
			seen = append(seen, si.Item)
		}
		if len(seen) != 3 {
			t.Fatalf("expected 3 streamed items, got %d", len(seen))
		}

		// Inbound: streaming active -> yields each item from the feature iterator.
		hasStreaming := false
		if fm, ok := core.SharedConfig()["feature"].(map[string]any); ok {
			_, hasStreaming = fm["streaming"]
		}
		if hasStreaming {
			streamSdk := sdk.TestSDK(seed, atPath(map[string]any{
				"feature": map[string]any{"streaming": map[string]any{"active": true}},
			}))
			var got []any
			for si := range streamSdk.${entity.Name}(nil).Stream("list", nil, nil) {
				if si.Err != nil {
					t.Fatalf("stream failed: %v", si.Err)
				}
				if sub, ok := si.Item.([]any); ok {
					got = append(got, sub...)
				} else {
					got = append(got, si.Item)
				}
			}
			if len(got) != 3 {
				t.Fatalf("expected 3 items via streaming feature, got %d", len(got))
			}
		}
	})
${failureTests(model, entity)}` : ''}${validateTest(model, entity)}${routeTest(model, entity)}${filetest}`)

    if (dobasic) {
      Content(`
	t.Run("basic", func(tt *testing.T) {
		var t testing.TB = tt
		setup := ${entity.name}BasicSetup(nil)
		// Per-op sdk-test-control.json skip — basic test exercises a flow
		// with multiple ops; skipping any op skips the whole flow.
		_mode := "unit"
		if setup.live {
			_mode = "live"
		}
		for _, _op := range []string{${(Array.from(new Set((allSteps as any[]).map((s: any) => s.o).filter(Boolean)))).map(o => `"${o}"`).join(', ')}} {
			if _shouldSkip, _reason := isControlSkipped("entityOp", "${entity.name}." + _op, _mode); _shouldSkip {
				if _reason == "" {
					_reason = "skipped via sdk-test-control.json"
				}
				t.Skip(_reason)
				return
			}
		}
`)

    const flowBody = (flow: any) => {
      const steps = flowSteps(flow) as any[]
      Content(liveFlowGate(entity, liveFlowNeeds(entity, flow), liveIdentity(entity, flow), strict,
        strictConst, ENVVAR.entid[entity.name], steps.length > 0))

      // Check if the flow has a create step; if not, bootstrap entity data
      const flowHasCreate = steps.some((s: any) => s.o === 'create')
      if (!flowHasCreate) {
        const preambleRef = entity.name + '_ref01'
        const preambleVar = goVar(preambleRef)
        Content(`		// Bootstrap entity data from existing test data (no create step in flow).
		${preambleVar}DataRaw := vs.Items(core.ToMapAny(vs.GetPath(setup.data, "existing.${entity.name}")))
		var ${preambleVar}Data map[string]any
		if len(${preambleVar}DataRaw) > 0 {
			${preambleVar}Data = core.ToMapAny(${preambleVar}DataRaw[0][1])
		}
		// Discard guards against Go's unused-var check when the flow's steps
		// happen not to consume the bootstrap data (e.g. list-only flows).
		_ = ${preambleVar}Data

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

    for (const { getOnly, plan, runs } of liveGates(entity, basicflow)) {
      Content(`		if setup.live${getOnly ? ` && os.Getenv(${JSON.stringify(LIVE_GETONLY_ENV)}) == "TRUE"` : ''} {
${liveExcludedLines(plan).map((line) => '\t\t\tt.Log(' + JSON.stringify(line) + ')\n').join('')}`)
      if (!runs) {
        Content(`			t.Skip(${JSON.stringify(liveExcludedSummary(plan))})
			return
		}

`)
      }
      else {
        flowBody(plan.flow)
        Content(`		return
		}

`)
      }
    }

    flowBody(basicflow)

    Content(`	})
`)
    }

    Content(`}

`)

    // Generate setup function
    Content(`func ${entity.name}BasicSetup(extra map[string]any) *entityTestSetup {
	loadEnvLocal()

	_, filename, _, _ := runtime.Caller(0)
	dir := filepath.Dir(filename)

	entityDataFile := filepath.Join(dir, "..", "${ctx$.stdrep.SDKREL}", ".sdk", "test", "entity", "${entity.name}", "${entity.Name}TestData.json")

	entityDataSource, err := os.ReadFile(entityDataFile)
	if err != nil {
		panic("failed to read ${entity.name} test data: " + err.Error())
	}

	var entityData map[string]any
	if err := json.Unmarshal(entityDataSource, &entityData); err != nil {
		panic("failed to parse ${entity.name} test data: " + err.Error())
	}
${fixtureIdentity(entity)}
	options := map[string]any{}
	options["entity"] = entityData["existing"]

	client := sdk.TestSDK(options, atPath(extra))

`)

    Content('\t// Generate idmap via transform, matching TS pattern.\n')
    Content('\tidmap, _ := vs.Transform(\n')
    Content('\t\t[]any{' + idnamesStr + '},\n')
    Content('\t\tmap[string]any{\n')
    Content('\t\t\t"`$PACK`": []any{"", map[string]any{\n')
    Content('\t\t\t\t"`$KEY`": "`$COPY`",\n')
    Content('\t\t\t\t"`$VAL`": []any{"`$FORMAT`", "upper", "`$COPY`"},\n')
    Content('\t\t\t}},\n')
    Content('\t\t},\n')
    Content('\t)\n')

    Content(`
	// Whether *_ENTID supplied the idmap, read before envOverride consumes it:
	// without it, the ids a live flow binds are the fixture's synthetic ones.
	entidEnvRaw := os.Getenv("${ENVVAR.entid[entity.name]}")
	idmapOverridden := entidEnvRaw != "" && strings.HasPrefix(strings.TrimSpace(entidEnvRaw), "{")

	env := envOverride(map[string]any{
		"${ENVVAR.entid[entity.name]}": idmap,
		"${ENVVAR.live}":      "FALSE",
		"${PROJUPPER}_TEST_EXPLAIN":   "FALSE",${apikeyEnvEntry}${serverEnvEntry}
	})

	idmapResolved := core.ToMapAny(env["${ENVVAR.entid[entity.name]}"])
	if idmapResolved == nil {
		idmapResolved = core.ToMapAny(idmap)
	}
`)

    // Add aliases for ancestor field names
    for (const [key, val] of aliases) {
      Content(`	// Add ${key} alias for update test.
	if idmapResolved["${key}"] == nil {
		idmapResolved["${key}"] = idmapResolved["${val}"]
	}
`)
    }

    Content(`
	if env["${ENVVAR.live}"] == "TRUE" {
		// An empty map, not a nil one: Merge returns nil when its last entry
		// is nil, and BasicSetup is normally called with no extras - so a
		// bare nil silently discarded the apikey and server values below.
		extraOpts := extra
		if extraOpts == nil {
			extraOpts = map[string]any{}
		}

		mergedOpts := vs.Merge([]any{
			// liveClientOptions() FIRST, so the generated fields below win:
			// sdk-test-control.json's test.client.options adds to the live
			// client, it does not redirect it.
			liveClientOptions(),
			map[string]any{${apikeyLiveField}${serverLiveField}
			},
			extraOpts,
		})
		client = newClient(atPath(core.ToMapAny(mergedOpts)))
	}

	live := env["${ENVVAR.live}"] == "TRUE"
	return &entityTestSetup{
		client:        client,
		data:          entityData,
		idmap:         idmapResolved,
		env:           env,
		explain:       env["${PROJUPPER}_TEST_EXPLAIN"] == "TRUE",
		live:          live,
		syntheticOnly: live && !idmapOverridden,
		now:           time.Now().UnixMilli(),
	}
}
`)
  })
})


const LIVE_PACE = `		if setup.live {
			livePace()
		}
`


// The live prologue of a flow built from offline fixtures: blocked without
// the ids it binds, a create-less load reading the first listed record, and
// a lenient run observing its checks rather than failing on them.
function liveFlowGate(entity: any, needs: any, identity: any, strict: boolean, strictConst: string,
  entidEnv: string, hasSteps: boolean): string {
  let out = ''
  if (null != needs.examples) {
    out += `		if setup.live {
			for _liveKey, _liveEx := range map[string]any{${needs.examples
      .map(([k, ex]: any) => JSON.stringify(k) + ': ' + goIdLit(ex)).join(', ')}} {
				if setup.syntheticOnly || setup.idmap[_liveKey] == nil {
					setup.idmap[_liveKey] = _liveEx
				}
			}
		}
`
  }
  if (0 < needs.keys.length) {
    out += `		if setup.live {
			for _, _liveKey := range []string{${needs.keys.map((k: string) => JSON.stringify(k)).join(', ')}} {
				if setup.syntheticOnly || setup.idmap[_liveKey] == nil {
					liveMiss(t, ${strictConst}, "Live entity test blocked: needs %s via ${entidEnv}", _liveKey)
				}
			}
		}
`
  }
  if (null != needs.blocked) {
    out += `		if setup.live {
			liveMiss(t, ${strictConst}, "Live entity test blocked: %s", ${JSON.stringify(needs.blocked)})
		}
`
  }
  if (hasSteps) {
    // A flow whose every step is skipped (a remove with no data id) uses none.
    out += '\t\tclient := setup.client\n\t\t_ = client\n'
  }
  if (null != needs.record) {
    const id = `setup.idmap[${JSON.stringify(needs.record)}]`
    out += `		if setup.live {
			liveExisting(t, ${strictConst}, setup.data, ${JSON.stringify(entity.name)}, ${JSON.stringify(identity.field)}, ${id},
				func() (any, error) {
					return []any{map[string]any{"id": ${id}}}, nil
				})
		}
`
  }
  if (null != needs.discover) {
    const match = 'map[string]any{' + Object.entries(needs.discover)
      .map(([k, v]: any) => `${JSON.stringify(k)}: setup.idmap[${JSON.stringify(v)}]`)
      .concat(liveRouteExamples(entity, 'list', Object.keys(needs.discover))
        .map(([k, ex]) => `${JSON.stringify(k)}: ${JSON.stringify(ex)}`)).join(', ') + '}'
    const omit = needs.unrouted || []
    out += `		if setup.live {
			var _liveId any
			if !setup.syntheticOnly {
				_liveId = setup.idmap[${JSON.stringify(identity.key)}]
			}
${undefined === identity.ex ? '' : `			if _liveId == nil {
				_liveId = ${goIdLit(identity.ex)}
			}
`}${0 === omit.length ? '' : `			_liveMatch := ${match}
${liveOmit(omit, '_liveMatch', '\t\t\t')}`}			livePace()
			liveExisting(t, ${strictConst}, setup.data, ${JSON.stringify(entity.name)}, ${JSON.stringify(identity.field)}, _liveId,
				func() (any, error) {
					return client.${entity.Name}(nil).List(${0 === omit.length ? match : '_liveMatch'}, nil)
				})
		}
`
  }
  if (!strict) {
    out += `		if setup.live {
			t = liveObserver{tt}
		}
`
  }
  return out + (hasSteps ? '\n' : '')
}


const generateCreate: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = goVar(step.i.entvar ?? ref + '_ent')
  const datavar = goVar(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasDatvar = priorSteps.some((s: any) => {
    if ('create' === s.o) {
      const priorRef = s.i.ref ?? entity.name + '_ref01'
      const priorDatvar = goVar(s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? '')))
      return priorDatvar === datavar
    }
    return false
  })

  Content(`		// CREATE
`)
  if (needsEnt) {
    Content(`		${entvar} := client.${entity.Name}(nil)
`)
  }

  // Load data from test data file
  if (hasDatvar) {
    Content(`		${datavar} = core.ToMapAny(vs.GetProp(
			vs.GetPath(setup.data, []any{"new", "${entity.name}"}), "${ref}"))
`)
  } else {
    Content(`		${datavar} := core.ToMapAny(vs.GetProp(
			vs.GetPath(setup.data, []any{"new", "${entity.name}"}), "${ref}"))
`)
  }

  // Add match entries
  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`		${datavar}["${key}"] = setup.idmap["${val}"]
`)
  }

  Content(`
		${datavar}Result, err := ${entvar}.Create(${datavar}, nil)
		if err != nil {
			t.Fatalf("create failed: %v", err)
		}
		${datavar} = core.ToMapAny(entityData(${datavar}Result))
		if ${datavar} == nil {
			t.Fatal("expected create result to be a map")
		}
`)
  if (null != ctx.entity.id) {
    Content(`		if ${datavar}[${rid(ctx.entity)}] == nil {
			t.Fatal("expected created entity to have an id")
		}
`)
  }
}


const generateList: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const hasDataId = null != entityDataIdField(entity)
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = goVar(step.i.entvar ?? ref + '_ent')
  const matchvar = goVar(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const listvar = goVar(step.i.listvar ?? (ref + '_list' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`		// LIST
`)
  if (needsEnt) {
    Content(`		${entvar} := client.${entity.Name}(nil)
`)
  }

  // Generate match map
  const matchEntries = getMatchEntries(step)
  if (matchEntries.length === 0) {
    Content(`		${matchvar} := map[string]any{}
`)
  } else {
    Content(`		${matchvar} := map[string]any{
`)
    for (const [key, val] of matchEntries) {
      Content(`			"${key}": setup.idmap["${val}"],
`)
    }
    Content(`		}
`)
  }
  liveFill(entity, step, matchvar, flow)

  // Only declare ${listvar} as a real var when a downstream validator
  // actually uses it; otherwise `_` to satisfy Go's unused-var check.
  const allSteps = Object.values(flowSteps(flow)) as any[]
  // hasDataId: the ItemExists/ItemNotExists asserts (the only listvar users) are
  // now gated on a real DATA id field, so without one the list result is unused.
  const listvarUsed = hasDataId && !!step.v?.some((v: any) => {
    if ('ItemExists' !== v.apply && 'ItemNotExists' !== v.apply) return false
    const validRef = v.def?.ref
    return validRef && allSteps.some((s: any) => 'create' === s.o &&
      ((s.i.ref ?? entity.name + '_ref01') === validRef))
  })
  const listvarBind = listvarUsed ? listvar : '_'

  // Use a list-step-unique `ok` name; if a prior list emitted plain `ok`,
  // a second `_, ok :=` would be "no new variables on left side of :=".
  const okvar = listvar + 'Ok'
  Content(`
		${listvar}Result, err := ${entvar}.List(${matchvar}, nil)
		if err != nil {
			t.Fatalf("list failed: %v", err)
		}
		${listvarBind}, ${okvar} := ${listvar}Result.([]any)
		if !${okvar} {
			t.Fatalf("expected list result to be an array, got %T", ${listvar}Result)
		}
`)

  // Handle validators from step.v
  if (step.v) {
    for (const validator of step.v) {
      const validRef = validator.def?.ref
      const hasRefData = validRef && allSteps.some((s: any) => 'create' === s.o &&
        ((s.i.ref ?? entity.name + '_ref01') === validRef))

      if ('ItemExists' === validator.apply && hasRefData && hasDataId) {
        const refDataVar = goVar(validRef + '_data')
        Content(`
		foundItem := vs.Select(entityListToData(${listvar}), map[string]any{${rid(entity)}: ${refDataVar}[${rid(entity)}]})
		if vs.IsEmpty(foundItem) {
			t.Fatal("expected to find created entity in list")
		}
`)
      } else if ('ItemNotExists' === validator.apply && hasRefData && hasDataId) {
        const refDataVar = goVar(validRef + '_data')
        Content(`
		notFoundItem := vs.Select(entityListToData(${listvar}), map[string]any{${rid(entity)}: ${refDataVar}[${rid(entity)}]})
		if !vs.IsEmpty(notFoundItem) {
			t.Fatal("expected removed entity to not be in list")
		}
`)
      }
    }
  }
}


const generateUpdate: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = goVar(step.i.entvar ?? ref + '_ent')
  const datavar = goVar(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))
  const resdatavar = goVar(step.i.resdatavar ?? (ref + '_resdata' + (step.i.suffix ?? '')))
  const markdefvar = goVar(step.i.markdefvar ?? (ref + '_markdef' + (step.i.suffix ?? '')))
  const srcdatavar = goVar(step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasEntIdU = null != entity.id

  Content(`		// ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`		${entvar} := client.${entity.Name}(nil)
`)
  }
  Content(`		${datavar}Up := map[string]any{
`)
  if (hasEntIdU) {
    Content(`			"id": ${srcdatavar}[${rid(entity)}],
`)
  }

  // Add data entries from step.d
  if (step.d) {
    const dataEntries = Object.entries(step.d).filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    for (const [key] of dataEntries) {
      Content(`			"${key}": setup.idmap["${key}"],
`)
    }
  }

  Content(`		}
`)

  // Handle TextFieldMark spec
  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        const fieldname = step.i.textfield
        const fieldvalue = spec.def?.mark ?? `Mark01-${ref}`
        Content(`
		${markdefvar}Name := "${fieldname}"
		${markdefvar}Value := fmt.Sprintf("${fieldvalue}_%d", setup.now)
		${datavar}Up[${markdefvar}Name] = ${markdefvar}Value
`)
      }
    }
  }

  Content(`
		${resdatavar}Result, err := ${entvar}.${step.o[0].toUpperCase() + step.o.slice(1)}(${datavar}Up, nil)
		if err != nil {
			t.Fatalf("${step.o} failed: %v", err)
		}
		${resdatavar} := core.ToMapAny(entityData(${resdatavar}Result))
		if ${resdatavar} == nil {
			t.Fatal("expected ${step.o} result to be a map")
		}
`)
  if (hasEntIdU) {
    Content(`		if ${liveDeclared(liveRepeatsId(entity))}!liveSameId(${resdatavar}[${rid(entity)}], ${datavar}Up["id"]) {
			t.Fatal("expected ${step.o} result id to match")
		}
`)
  }

  // Assert TextFieldMark
  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        Content(`		if ${resdatavar}[${markdefvar}Name] != ${markdefvar}Value {
			t.Fatalf("expected %s to be updated, got %v", ${markdefvar}Name, ${resdatavar}[${markdefvar}Name])
		}
`)
      }
    }
  }
}


const generateLoad: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = goVar(step.i.entvar ?? ref + '_ent')
  const matchvar = goVar(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const datavar = goVar(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))
  const srcdatavar = goVar(step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const hasEntVar = priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  // Check if srcdatavar was declared by a prior create step or preamble
  const flowHasCreate = Object.values(flowSteps(flow)).some((s: any) => (s as any).o === 'create')
  const preambleRef = entity.name + '_ref01'
  const hasSrcData = (!flowHasCreate && srcdatavar === goVar(preambleRef + '_data')) ||
    priorSteps.some((s: any) => {
      if ('create' === s.o) {
        const priorRef = s.i.ref ?? entity.name + '_ref01'
        const priorDatvar = goVar(s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? '')))
        return priorDatvar === srcdatavar
      }
      return false
    })

  const hasEntId = null != entity.id

  Content(`		// LOAD
`)
  if (!hasEntVar) {
    Content(`		${entvar} := client.${entity.Name}(nil)
`)
  }
  if (!hasSrcData && (hasEntId || flowLoadReadsRecord(entity, step))) {
    Content(`		${srcdatavar}Raw := vs.Items(core.ToMapAny(vs.GetPath(setup.data, "existing.${entity.name}")))
		var ${srcdatavar} map[string]any
		if len(${srcdatavar}Raw) > 0 {
			${srcdatavar} = core.ToMapAny(${srcdatavar}Raw[0][1])
		}
`)
  }
  if (hasEntId) {
    Content(`		${matchvar} := map[string]any{
			"id": ${srcdatavar}[${rid(entity)}],
		}
`)
    loadMatch(entity, step, matchvar, srcdatavar)
    liveFill(entity, step, matchvar, flow)
    Content(`		${datavar}Loaded, err := ${entvar}.Load(${matchvar}, nil)
		if err != nil {
			t.Fatalf("load failed: %v", err)
		}
		${datavar}LoadResult := core.ToMapAny(entityData(${datavar}Loaded))
		if ${datavar}LoadResult == nil {
			t.Fatal("expected load result to be a map")
		}
		if ${liveDeclared(liveLoadComparesId(entity, flow))}!liveSameId(${datavar}LoadResult[${rid(entity)}], ${srcdatavar}[${rid(entity)}]) {
			t.Fatal("expected load result id to match")
		}
`)
  }
  else {
    Content(`		${matchvar} := map[string]any{}
`)
    loadMatch(entity, step, matchvar, srcdatavar)
    liveFill(entity, step, matchvar, flow)
    Content(`		${datavar}Loaded, err := ${entvar}.Load(${matchvar}, nil)
		if err != nil {
			t.Fatalf("load failed: %v", err)
		}
		if ${datavar}Loaded == nil {
			t.Fatal("expected load result to be non-nil")
		}
`)
  }
}


const generateRemove: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  if (null == entityDataIdField(entity)) {
    return
  }
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = goVar(step.i.entvar ?? ref + '_ent')
  const matchvar = goVar(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const srcdatavar = goVar(step.i.srcdatavar ?? (ref + '_data'))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  // Use `:=` when this is the first op step (so `err` gets declared);
  // otherwise reuse the `err` from a prior op step.
  const errOp = needsEnt ? ':=' : '='

  Content(`		// REMOVE
`)
  if (needsEnt) {
    Content(`		${entvar} := client.${entity.Name}(nil)
`)
  }
  // Always match the prior-created entity by id to avoid mock-order flakes.
  Content(`		${matchvar} := map[string]any{
			"id": ${srcdatavar}[${rid(entity)}],
		}
`)
  parentMatch(step, matchvar, entity, srcdatavar)
  const checked = flowRemoveChecked(entity, step)
  if (checked) {
    Content(`		if !setup.live {
			${matchvar}Found, err := ${entvar}.Load(${matchvar}, nil)
			if err != nil || !liveSameId(core.ToMapAny(entityData(${matchvar}Found))[${rid(entity)}], ${srcdatavar}[${rid(entity)}]) {
				t.Fatalf("load before remove failed: %v", err)
			}
		}
`)
  }
  Content(`		_, err ${errOp} ${entvar}.Remove(${matchvar}, nil)
		if err != nil {
			t.Fatalf("remove failed: %v", err)
		}
`)
  if (checked) {
    Content(`		if !setup.live {
			_, err = ${entvar}.Load(${matchvar}, nil)
			if nf, ok := err.(interface{ NotFound() bool }); !ok || !nf.NotFound() {
				t.Fatalf("expected the removed record to be not found: %v", err)
			}
		}
`)
  }
}


// The record field the entity's identity is read from, as a Go string literal.
function rid(entity: any): string {
  return JSON.stringify(entityRecordIdField(entity))
}


// A live result is compared on its identity only as the live entity harness does.
function liveDeclared(compares: boolean): string {
  return compares ? '' : '!setup.live && '
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  const field = entityRecordIdField(entity)
  return 'id' === field ? '' : `
	for _, rec := range core.ToMapAny(vs.GetPath(entityData, "existing.${entity.name}")) {
		if recMap := core.ToMapAny(rec); recMap != nil && recMap["id"] != nil {
			recMap[${JSON.stringify(field)}] = recMap["id"]
		}
	}
`
}


// A child's route names its parents, and an entity no earlier step has
// filled knows none of them, so the call itself gives each parent id. A live
// ENTID may key a parent by its field name, the fixture by its own name.
// A live step sends each example its route requires and the step leaves unbound.
function liveFill(entity: any, step: any, matchvar: string, flow: any) {
  const fills = liveStepExamples(entity, step, flow)
  const omit = liveUnrouted(entity, step, flow)
  if (0 < fills.length + omit.length) {
    Content(`		if setup.live {
${fills.map(([k, ex]) => `			${matchvar}[${JSON.stringify(k)}] = ${JSON.stringify(ex)}\n`).join('')}${liveOmit(omit, matchvar, '\t\t\t')}		}
`)
  }
}


// A binding the live route does not take is sent only as *_ENTID gives it.
function liveOmit(omit: [string, string][], matchvar: string, indent: string): string {
  return omit.map(([name, key]) => `${indent}if setup.syntheticOnly || setup.idmap[${JSON.stringify(key)}] == nil {
${indent}	delete(${matchvar}, ${JSON.stringify(name)})
${indent}}
`).join('')
}


// A number as JSON decodes one, so an example compares equal to a record's id.
function goIdLit(value: any): string {
  return 'number' === typeof value ? 'float64(' + value + ')' : JSON.stringify(value)
}


function parentMatch(step: any, matchvar: string, entity?: any, srcdatavar?: string) {
  const own = null == srcdatavar ? [] : flowOwnIdParams(entity, step)
  const parents = Object.entries(step.m || {})
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  for (const [key, val] of parents) {
    Content(own.includes(key) ? `		if v := ${srcdatavar}["${key}"]; v != nil {
			${matchvar}["${key}"] = v
		} else {
			${matchvar}["${key}"] = ${srcdatavar}[${rid(entity)}]
		}
` : boundMatch(matchvar, key, [key, val as string], '\t\t'))
  }
}


function boundMatch(matchvar: string, name: string, keys: string[], indent: string): string {
  return 1 === keys.length ? `${indent}${matchvar}["${name}"] = setup.idmap["${keys[0]}"]
` : `${indent}if v := setup.idmap["${keys[0]}"]; v != nil {
${indent}	${matchvar}["${name}"] = v
${indent}} else {
${indent}	${matchvar}["${name}"] = setup.idmap["${keys[1]}"]
${indent}}
`
}


// A load of a known record fills its route from that record, and from the
// step's binding where the record holds no scalar for it. A record only the
// fixture holds replaces the step's binding offline.
function loadMatch(entity: any, step: any, matchvar: string, srcdatavar: string) {
  const route = flowLoadRoute(entity, step)
  if (null == route) {
    return parentMatch(step, matchvar, entity, null == entity.id ? undefined : srcdatavar)
  }
  if (route.offline) {
    parentMatch(step, matchvar)
    const own = route.args.filter((arg) => null != arg.field)
    return 0 === own.length ? undefined : Content(`		if !setup.live {
${own.map((arg) => `			switch v := ${srcdatavar}["${arg.field}"].(type) {
			case string, bool, float64, int, int64:
				${matchvar}["${arg.name}"] = v
			}
`).join('')}		}
`)
  }
  for (const arg of route.args) {
    Content(null == arg.field ? boundMatch(matchvar, arg.name, arg.idmap, '\t\t') :
      `		switch v := ${srcdatavar}["${arg.field}"].(type) {
		case string, bool, float64, int, int64:
			${matchvar}["${arg.name}"] = v
		default:
${boundMatch(matchvar, arg.name, arg.idmap, '\t\t\t')}		}
`)
  }
}


const GENERATE_OP: Record<string, OpGen> = {
  create: generateCreate,
  list: generateList,
  update: generateUpdate,
  patch: generateUpdate,
  load: generateLoad,
  remove: generateRemove,
}


// A feature whose PreSpec hook panics, counting the PreUnexpected calls it sees.
function failHookType(entity: ModelEntity): string {
  return `
type ${entity.name}FailHook struct {
	sdk.BaseFeature
	unexpected int
}

func (f *${entity.name}FailHook) PreSpec(ctx *sdk.Context) {
	panic("${entity.name} hook failed")
}

func (f *${entity.name}FailHook) PreUnexpected(ctx *sdk.Context) {
	f.unexpected++
}
`
}


// A failed operation ends a stream with its error as the last value: a
// transport failure, and a hook that rejects the call. A panicking hook
// fires PreUnexpected. The caller's ctrl stays its own.
function failureTests(model: Model, entity: ModelEntity): string {
  const Name = entity.Name
  const SdkError = 'core.' + model.const.Name + 'Error'
  return `
	t.Run("stream-error", func(t *testing.T) {
		offline := map[string]any{"net": map[string]any{"offline": true}}
		var streamerr error
		for si := range sdk.TestSDK(offline, nil).${Name}(nil).Stream("list", nil, nil) {
			if si.Err != nil {
				streamerr = si.Err
			}
		}
		if nil == streamerr || !strings.Contains(streamerr.Error(), "offline") {
			t.Fatalf("expected the transport failure as a stream value, got %v", streamerr)
		}

		quiet := map[string]any{"ctrl": map[string]any{"throw": false}}
		for si := range sdk.TestSDK(offline, nil).${Name}(nil).Stream("list", nil, quiet) {
			if si.Err != nil {
				t.Fatalf("throw false: expected no error value, got %v", si.Err)
			}
		}

		if fhHasFeature("rbac") {
			denied := sdk.TestSDK(nil, atPath(map[string]any{
				"feature": map[string]any{"rbac": map[string]any{"active": true, "deny": true}},
			}))
			var denyerr error
			for si := range denied.${Name}(nil).Stream("list", nil, nil) {
				if si.Err != nil {
					denyerr = si.Err
				}
			}
			if sdkerr, ok := denyerr.(*${SdkError}); !ok || "rbac_denied" != sdkerr.Code {
				t.Fatalf("expected the rbac denial as a stream value, got %v", denyerr)
			}
		}
	})

	t.Run("stream-ctrl", func(t *testing.T) {
		explain := map[string]any{}
		ctrl := map[string]any{"explain": explain}
		for range sdk.TestSDK(nil, nil).${Name}(nil).Stream("list", nil, map[string]any{"ctrl": ctrl}) {
		}
		if _, has := ctrl["stream"]; has || 1 != len(ctrl) {
			t.Fatalf("the stream changed the caller's ctrl")
		}
		if 0 == len(explain) {
			t.Fatalf("the caller's explain record was not filled")
		}
	})

	t.Run("unexpected", func(t *testing.T) {
		hook := &${entity.name}FailHook{
			BaseFeature: sdk.BaseFeature{Version: "0.0.1", Name: "failhook", Active: true}}
		client, err := extendedClient(map[string]any{
			"feature": map[string]any{"test": map[string]any{"active": true}},
			"extend":  []any{hook},
		})
		if nil != err {
			t.Fatal(err)
		}

		_, err = client.${Name}(nil).List(nil, nil)
		if nil == err || !strings.Contains(err.Error(), "hook failed") {
			t.Fatalf("expected the hook's failure, got %v", err)
		}
		if 0 == hook.unexpected {
			t.Fatalf("PreUnexpected did not fire")
		}

		fired := hook.unexpected
		if _, err := client.${Name}(nil).List(nil, map[string]any{"throw": false}); nil != err {
			t.Fatalf("throw false: expected no error, got %v", err)
		}
		if fired == hook.unexpected {
			t.Fatalf("throw false: PreUnexpected did not fire")
		}
	})
`
}


// An invalid request fails with validate's own error, before it is sent, and
// an onInvalid that panics leaves that error as it is.
function validateTest(model: Model, entity: ModelEntity): string {
  const bad = invalidRequest(entity)
  if (null == bad) {
    return ''
  }
  const SdkError = 'core.' + model.const.Name + 'Error'
  const args = Object.entries(bad.args)
    .map(([k, v]) => JSON.stringify(k) + ': ' + JSON.stringify(v)).join(', ')
  return `
	t.Run("validate", func(t *testing.T) {
		if !fhHasFeature("validate") {
			t.Skip("feature not present in this SDK: validate")
		}
		called := 0
		onInvalid := func(map[string]any) { called++; panic("onInvalid failure") }
		client := sdk.TestSDK(nil, atPath(map[string]any{
			"feature": map[string]any{"validate": map[string]any{"active": true, "onInvalid": onInvalid}},
		}))
		_, err := client.${entity.Name}(nil).${bad.op[0].toUpperCase() + bad.op.slice(1)}(map[string]any{${args}}, nil)
		if sdkerr, ok := err.(*${SdkError}); !ok || "validate_failed" != sdkerr.Code {
			t.Fatalf("expected validate_failed, got %v", err)
		}
		if 1 != called {
			t.Fatalf("expected onInvalid once, got %d call(s)", called)
		}
	})
`
}


// The entity's file flow: each step moves content the model describes by
// size and seed, through the slot's handle, a binary field, or the raw body,
// and a read compares with what the flow wrote and with the digest the
// generator computed. Steps switched off are left out, as in a basic flow.
function fileFlowTest(model: any, entity: any, flow: any, ENVVAR: any): string {
  const Name = entity.Name
  const cls = entityClassName(entity, entityCollection(model))
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const writes = steps.some((step: any) => 'create' === step.o ||
    (step.f || []).some((file: any) => 'put' === file.dir))
  const ops = [...new Set(steps.map((step: any) => step.o))]
  const created = steps.some((step: any) => 'create' === step.o)
  const rec = null == entity.id ? '"id"' : rid(entity)
  const content = (file: any) =>
    `fileContent(${JSON.stringify(file.content)}, ${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ?
    `client.Binary.Bytes(${content(file)}, nil)` : `string(${content(file)})`
  const handle = (file: any) => '' === (file.action ?? '') ? 'Binary()' :
    `Binary(${JSON.stringify(file.action)})`
  const unsized = steps.some((step: any) => (step.f || []).some((file: any) =>
    'get' === file.dir && 'slot' === file.via && null == file.size))
  const opcall = (op: string) => op.charAt(0).toUpperCase() + op.slice(1)

  const lines: string[] = []
  each(steps, (step: any) => {
    const files: any[] = step.f || []
    const sfx = goVar(step.i?.suffix ?? '')
    const match = 'map[string]any{' + Object.entries(step.m || {})
      .filter(([k]) => !k.endsWith('$'))
      .map(([k, v]) => `${JSON.stringify(k)}: ` + ('id' === k && created ? `record[${rec}]` :
        `idOf(${JSON.stringify(v)}, ${JSON.stringify(k)})`))
      .join(', ') + '}'
    const args = (file: any, key: string, value: string) => `withArgs(${match}, map[string]any{` +
      ('' === (file.action ?? '') ? '' : `"$action": ${JSON.stringify(file.action)}, `) +
      `${JSON.stringify(key)}: ${value}})`

    lines.push(`
		// ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}`)

    if ('create' === step.o) {
      const create = 'create' + sfx
      lines.push(`		${create} := core.ToMapAny(vs.Clone(vs.GetPath(setup.data, []any{"new", ${JSON.stringify(entity.name)}, ${JSON.stringify(step.i?.ref ?? entity.name + '_ref01')}})))
		if ${create} == nil {
			${create} = map[string]any{}
		}`)
      for (const [k, v] of Object.entries(step.m || {})) {
        if (!k.endsWith('$')) lines.push(`		${create}[${JSON.stringify(k)}] = setup.idmap[${JSON.stringify(v)}]`)
      }
      for (const file of files) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`		${create}[${JSON.stringify(key)}] = ${source(file)}`)
        if ('' !== (file.action ?? '')) lines.push(`		${create}["$action"] = ${JSON.stringify(file.action)}`)
      }
      lines.push(`		${create}Result, err := client.${Name}(nil).Create(${create}, nil)
		if err != nil {
			t.Fatalf("create failed: %v", err)
		}
		record = core.ToMapAny(entityData(${create}Result))
		if record == nil || record[${rec}] == nil {
			t.Fatalf("expected the created record to have an identity: %v", record)
		}
		moved += ${files.length}`)
      return
    }

    if ('remove' === step.o) {
      lines.push(`		if _, err := at(${match}).Remove(${match}, nil); err != nil {
			t.Fatalf("remove failed: %v", err)
		}`)
      return
    }

    for (const file of files) {
      const got = 'got' + sfx
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`		if _, err := at(${match}).${handle(file)}.Put(context.Background(), ${source(file)}, nil, nil); err != nil {
			t.Fatalf("${step.o} put failed: %v", err)
		}`)
      }
      else if ('put' === file.dir && 'text' === file.content) {
        lines.push(`		if setup.live {
			if _, err := at(${match}).${opcall(step.o)}(${args(file, '$body', source(file))}, nil); err != nil {
				t.Fatalf("${step.o} failed: %v", err)
			}
		}`)
      }
      else if ('put' === file.dir) {
        lines.push(`		if _, err := at(${match}).${opcall(step.o)}(${args(file, 'field' === file.via ? file.field : '$body', source(file))}, nil); err != nil {
			t.Fatalf("${step.o} failed: %v", err)
		}`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`		if !setup.live {
			seed(${match}, ${JSON.stringify(file.action ?? '')})
		}`)
        }
        lines.push(`		${got}, err := at(${match}).${handle(file)}.Bytes(context.Background(), nil, nil)
		if err != nil {
			t.Fatalf("read failed: %v", err)
		}`)
        lines.push(null == file.size ? `		if 0 == len(${got}) {
			t.Fatal("the read returned no content")
		}` : `		if string(${got}) != string(${content(file)}) {
			t.Fatalf("the read returned %d byte(s) that differ from what the flow wrote", len(${got}))
		}
		if ${JSON.stringify(fileContentDigest(file.content, file.size, file.seed))} != fileDigest(${got}) {
			t.Fatal("the read does not match the model's digest of its content")
		}`)
      }
      else {
        lines.push(`		if setup.live {
			${got}Result, err := at(${match}).Load(withArgs(${match}, map[string]any{${'' === (file.action ?? '') ? '' :
          `"$action": ${JSON.stringify(file.action)}`}}), nil)
			if err != nil {
				t.Fatalf("load failed: %v", err)
			}
			${got}, _ := core.ToMapAny(entityData(${got}Result))["$body"].(string)
			${null == file.size ? `if "" == ${got} {
				t.Fatal("the read returned no text")
			}` : `if ${got} != string(${content(file)}) {
				t.Fatal("the read returned text that differs from what the flow wrote")
			}
			if ${JSON.stringify(fileContentDigest(file.content, file.size, file.seed))} != fileDigest([]byte(${got})) {
				t.Fatal("the read does not match the model's digest of its content")
			}`}
		}`)
      }
      // The mock keeps no text body: a text step runs live only.
      lines.push('text' === file.content ? `		if setup.live {
			moved++
		} else {
			offline++
		}` : '\t\tmoved++')
    }
  })

  return `
	t.Run("file", func(t *testing.T) {
		live := os.Getenv(${JSON.stringify(ENVVAR.live)}) == "TRUE"
		_mode := "unit"
		if live {
			_mode = "live"
		}
		for _, _op := range []string{${ops.map((o) => JSON.stringify(o)).join(', ')}} {
			if _shouldSkip, _reason := isControlSkipped("entityOp", "${entity.name}." + _op, _mode); _shouldSkip && !live {
				t.Skip(_reason)
				return
			}
		}
${writes ? `		if live && os.Getenv(${JSON.stringify(LIVE_GETONLY_ENV)}) == "TRUE" {
			t.Skip("GET-only live run: the ${flow.name} flow writes")
			return
		}
` : ''}${hasLiveScenarios(model) ? `		if live {
			t.Skip("Covered by live operation scenarios")
			return
		}
` : ''}		setup := ${entity.name}BasicSetup(nil)
		client := setup.client
		record := map[string]any{}
		moved, offline := 0, 0
		_ = record

		// A step's identity: from the created record, else the setup's id map.
		idOf := func(value string, key string) any {
			if id, ok := setup.idmap[value]; ok && nil != id {
				return id
			}
			return setup.idmap[key]
		}
		_ = idOf

		withArgs := func(match map[string]any, extra map[string]any) map[string]any {
			out := map[string]any{}
			for k, v := range match {
				out[k] = v
			}
			for k, v := range extra {
				out[k] = v
			}
			return out
		}
		_ = withArgs

		// Each step addresses its record afresh: a read of text replaces an entity's data.
		at := func(match map[string]any) *sdkentity.${cls} {
			ent := client.${Name}(nil).(*sdkentity.${cls})
			ent.Data(withArgs(record, match))
			ent.Match(match)
			return ent
		}
		_, _ = at, context.Background
${unsized ? `
		// Offline, a read of content the flow did not write reads what the mock is
		// seeded with, under the record it names, or with no id the first by key.
		seed := func(match map[string]any, slot string) {
			if "" == slot {
				slot = "$body"
			}
			id := fmt.Sprint(match["id"])
			if nil == match["id"] {
				if keys := vs.KeysOf(vs.GetPath(setup.data, "existing.${entity.name}")); 0 < len(keys) {
					id = keys[0]
				}
			}
			for _, f := range client.Features {
				if store, ok := f.(interface{ SeedSlots(map[string]any) }); ok {
					store.SeedSlots(map[string]any{${JSON.stringify(entity.name)}: map[string]any{
						id: map[string]any{slot: fileContent("bytes", 64, 0)}}})
				}
			}
		}
` : ''}${lines.join('\n')}

		fmt.Printf("file: ${flow.name} moved %d transfer(s), %d left to a live run\\n", moved, offline)
	})
`
}


// A create's path parameters are given on the entity, in the data, or by the
// client's params option.
function routeTest(model: Model, entity: ModelEntity): string {
  const params = routeParams((entity.op as any)?.create)
  if (0 === params.length) {
    return ''
  }
  const given = params.map((p) => JSON.stringify(p.name) + ': ' + JSON.stringify(p.value)).join(', ')
  const shown = params.map((p) => JSON.stringify(String(p.value))).join(', ')
  return `
	t.Run("create-route", func(t *testing.T) {
		client := sdk.TestSDK(nil, nil)
		given := func() map[string]any { return map[string]any{${given}} }
		dflt := sdk.TestSDK(nil, atPath(map[string]any{"params": given()}))
		for i, call := range []struct {
			ent  core.${model.const.Name}EntityBase
			data map[string]any
		}{{client.${entity.Name}(given()), map[string]any{}}, {client.${entity.Name}(nil), given()},
			{dflt.${entity.Name}(nil), map[string]any{}}} {
			explain := map[string]any{}
			if _, err := call.ent.Create(call.data, map[string]any{"explain": explain}); err != nil {
				t.Fatalf("create %d: %v", i, err)
			}
			fetchdef, _ := explain["fetchdef"].(map[string]any)
			url, _ := fetchdef["url"].(string)
			for _, val := range []string{${shown}} {
				if !strings.Contains(url, val) {
					t.Fatalf("create %d: %q lacks %q", i, url, val)
				}
			}
		}
	})
${directRouteTest(model, entity)}`
}


// A direct() call of the create's route, written as the API names its
// placeholders, takes them from the params option under the model's names.
function directRouteTest(model: Model, entity: ModelEntity): string {
  const path = routeDirectPath(model, (entity.op as any)?.create)
  if ('' === path) {
    return ''
  }
  const params = routeParams((entity.op as any)?.create)
  const given = params.map((p) => JSON.stringify(p.name) + ': ' + JSON.stringify(p.value)).join(', ')
  const shown = params.map((p) => JSON.stringify(String(p.value))).join(', ')
  return `
	t.Run("direct-route", func(t *testing.T) {
		dflt := sdk.TestSDK(nil, atPath(map[string]any{"params": map[string]any{${given}}}))
		fetchdef, err := dflt.Prepare(map[string]any{"path": ${JSON.stringify(path)}, "method": "GET"})
		if err != nil {
			t.Fatalf("prepare: %v", err)
		}
		url, _ := fetchdef["url"].(string)
		for _, val := range []string{${shown}} {
			if !strings.Contains(url, val) {
				t.Fatalf("%q lacks %q", url, val)
			}
		}
	})
`
}


export {
  TestEntity
}
