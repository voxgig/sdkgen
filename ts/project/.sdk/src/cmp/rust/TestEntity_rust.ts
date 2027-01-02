import { flowSteps, leftWrites, opReachable, invalidRequest, flowLoadRoute, flowLoadReadsRecord, fact, fileContentDigest, hasLiveScenarios, entitySlots, linkedSlotOptions, routeCall, routeParams, routeDirectPath } from '@voxgig/sdkgen'
import { flowOwnIdParams, flowRemoveChecked } from '@voxgig/sdkgen'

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
  isAuthActive, entityRecordIdField,
  liveFlowNeeds, liveStrict, liveStrictNote,
  liveGates, liveExcludedLines, liveExcludedSummary, LIVE_GETONLY_ENV,
  liveRouteExamples, liveStepExamples,
  liveEntity, liveIdentity, liveRepeatsId, liveLoadComparesId, liveUnrouted,
} from '@voxgig/sdkgen'


import { rustVarName, rustMethodName } from './utility_rust'


type GenCtx = {
  model: Model
  entity: ModelEntity
  rustcrate: string
  flow: ModelEntityFlow
  PROJUPPER: string
}

type OpGen = (ctx: GenCtx, step: ModelEntityFlowStep, index: number) => void


// The live prologue of a flow built from offline fixtures: blocked without
// the ids it binds, a create-less load reading the first listed record, and
// a lenient run observing its checks rather than failing on them.
function liveFlowGate(entity: any, needs: any, identity: any, entidEnv: string, method: string,
  strict: boolean, hasSteps: boolean): string {
  let out = ''
  for (const [k, ex] of needs.examples || []) {
    out += `    if setup.live && (setup.synthetic_only || getp(&setup.idmap, ${JSON.stringify(k)}).is_noval()) {
        setp(&setup.idmap, ${JSON.stringify(k)}, ${rustLit(ex)});
    }
`
  }
  if (0 < needs.keys.length) {
    out += `    if setup.live {
        for live_key in [${needs.keys.map((k: string) => JSON.stringify(k)).join(', ')}] {
            if setup.synthetic_only || getp(&setup.idmap, live_key).is_noval() {
                live_miss(LIVE_STRICT, &format!("Live entity test blocked: needs {} via ${entidEnv}", live_key));
                return;
            }
        }
    }
`
  }
  if (null != needs.blocked) {
    out += `    if setup.live {
        live_miss(LIVE_STRICT, ${JSON.stringify('Live entity test blocked: ' + needs.blocked)});
        return;
    }
`
  }
  if (!hasSteps) {
    return out
  }
  out += '    let client = setup.client.clone();\n'
  if (null != needs.record) {
    const id = `getp(&setup.idmap, ${JSON.stringify(needs.record)})`
    out += `    if setup.live && !live_existing(&setup.data, LIVE_STRICT, ${JSON.stringify(entity.name)},
        ${JSON.stringify(identity.field)}, ${id}, || Ok(ja(vec![jo(vec![("id", ${id})])])))
    {
        return;
    }
`
  }
  if (null != needs.discover) {
    const match = 'jo(vec![' + Object.entries(needs.discover)
      .map(([k, v]: any) => `(${JSON.stringify(k)}, getp(&setup.idmap, ${JSON.stringify(v)}))`)
      .concat(liveRouteExamples(entity, 'list', Object.keys(needs.discover))
        .map(([k, ex]) => `(${JSON.stringify(k)}, ${rustLit(ex)})`)).join(', ') + '])'
    const omit = needs.unrouted || []
    const given = `if setup.synthetic_only { Value::Noval } else { getp(&setup.idmap, ${JSON.stringify(identity.key)}) }`
    out += `    if setup.live {
${undefined === identity.ex ? `        let live_id = ${given};
` : `        let mut live_id = ${given};
        if live_id.is_noval() || live_id.is_null() {
            live_id = ${rustLit(identity.ex)};
        }
`}${0 === omit.length ? '' : `        let live_match = ${match};
${liveOmit(omit, 'live_match', '        ')}`}        live_pace();
        if !live_existing(&setup.data, LIVE_STRICT, ${JSON.stringify(entity.name)}, ${JSON.stringify(identity.field)}, live_id, || {
            client
                .${method}(Value::Noval)
                .list(${0 === omit.length ? match : 'live_match.clone()'}, Value::Noval)
                .map(|list| ja(list.iter().map(|e| e.data(None)).collect::<Vec<Value>>()))
        }) {
            return;
        }
    }
`
  }
  if (!strict) {
    out += '    let outcome = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {\n'
  }
  return out
}


const TestEntity = cmp(function TestEntity(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)
  const rustcrate: string = props.rustcrate

  const basicflowAny: ModelEntityFlow | undefined =
    getModelPath(model, `main.${KIT}.flow.Basic${nom(entity, 'Name')}Flow`)
  const fileflow: any = getModelPath(model, `main.${KIT}.flow.File${nom(entity, 'Name')}Flow`,
    { required: false })
  const dobasic = null != basicflowAny && true === basicflowAny.active
  const dofile = null != fileflow && true === fileflow.active && 'file' === fileflow.kind &&
    (null == (entity as any).session || false === (entity as any).session.active)
  if (!dobasic && !dofile) {
    return
  }
  // The setup reads the basic flow where there is one, else the file flow.
  const basicflow: ModelEntityFlow = (dobasic ? basicflowAny : fileflow) as ModelEntityFlow

  const ENVVAR = fact(model.main[KIT], 'env')
  const PROJUPPER = ENVVAR.prefix

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n        ("${ENVVAR.apikey}", Value::str("")),${authSecret ? `\n        ("${ENVVAR.secret}", Value::str("")),` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `credential(getp(&env, "${ENVVAR.apikey}"), ${authSecret ? `getp(&env, "${ENVVAR.secret}")` : 'Value::Noval'}, None)`
    : ''

  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n        ("${ENVVAR.server[v.name]}", Value::str(${JSON.stringify(v.dflt)})),`).join('')
  const serverLiveEntry = 0 === svars.length ? '' :
    `jo(vec![("server", jo(vec![("variable", jo(vec![${svars
      .map((v: any) => `("${v.name}", getp(&env, "${ENVVAR.server[v.name]}"))`).join(', ')}]))]))])`
  const serverLiveField = '' === serverLiveEntry ? '' : ',\n                ' + serverLiveEntry

  const idnames = [...new Set([...buildIdNames(entity, basicflow),
    ...(dofile ? buildIdNames(entity, fileflow) : [])])]
  const idnamesStr = idnames.map(n => `Value::str("${n}")`).join(', ')

  // All update data entries for alias generation.
  const allSteps = Object.values(flowSteps(basicflow)) as any[]
  const updateData = Object.entries(Object.assign({}, ...allSteps
    .filter((s: any) => 'update' === s.o || 'patch' === s.o).map((s: any) => s.d || {})))
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  const aliases = updateData.map(([k, v]: any) => [k, v])

  const genCtx: GenCtx = { model, entity, rustcrate, flow: basicflow, PROJUPPER }

  const strict = liveStrict(model, target.name)

  const opNames = Array.from(new Set(allSteps.map((s: any) => s.o).filter(Boolean)))
  const opsList = opNames.map(o => `"${o}"`).join(', ')

  // Same hazard as the csharp target: an entity whose basic flow has no ops
  // would emit `for op in []`, and rustc cannot infer the element type of an
  // empty array literal — E0282, type annotations needed. The loop is dead
  // code in that case, and so is the `mode` binding only it reads (which
  // would then warn as unused). Emit neither.
  const skipBlock = 0 === opNames.length ? '' : `    // Per-op sdk-test-control.json skip — the basic test exercises a flow
    // with multiple ops; skipping any op skips the whole flow.
    let mode = if setup.live { "live" } else { "unit" };
    for op in [${opsList}] {
        let (skip, reason) = is_control_skipped("entityOp", &format!("${entity.name}.{}", op), mode);
        if skip {
            let reason = if reason.is_empty() {
                "skipped via sdk-test-control.json".to_string()
            } else {
                reason
            };
            eprintln!("skip: {}", reason);
            return;
        }
    }
`

  const method = rustMethodName(entity.name)
  const evar = rustVarName(entity.name)

  const stem = entity.name + '_entity_test'

  File({ name: stem + '.' + target.ext }, () => {

    Content(`// Generated basic-flow test for the ${entity.name} entity (model-driven;
// mirrors the go TestEntity generator).

#![allow(unused_variables, unused_mut, unused_imports)]

use std::rc::Rc;

use crate::common::*;

use ${rustcrate}::core::helpers::{getp, getpath, ja, jo, now_ms, setp, to_map};
use ${rustcrate}::utility::voxgigstruct as vs;
use ${rustcrate}::{test_sdk, Entity, OpWith, ${model.const.Name}EntityBase, ${model.const.Name}SDK, Value};

${liveStrictNote(strict, '//')}
#[allow(dead_code)]
const LIVE_STRICT: bool = ${strict};

#[test]
fn ${evar}_entity_instance() {
    let testsdk = test_sdk(Value::Noval, Value::Noval);
    let ent = testsdk.${method}(Value::Noval);
    assert_eq!(ent.get_name(), "${entity.name}");
}
${freedTest(entity, evar, method, rustcrate)}`)

    // The stream test drives the list op with no match; only emit it when a
    // bare call can reach a list route (see helpers/opShape opReachable).
    const flowHasList = allSteps.some((s: any) => 'list' === s.o) &&
      opReachable((entity.op as any)?.list, [])
    if (flowHasList) {
      Content(`
#[test]
fn ${evar}_entity_stream() {
    // stream() runs the list op through the full pipeline and yields each
    // result item. Seed two entities via test mode; with the \`streaming\`
    // feature active it yields the feature's incremental items, else it
    // falls back to the materialised items — either way every item yields.
    let seed = jo(vec![(
        "entity",
        jo(vec![(
            "${entity.name}",
            jo(vec![
                ("strm01", jo(vec![("id", Value::str("strm01"))])),
                ("strm02", jo(vec![("id", Value::str("strm02"))])),
            ]),
        )]),
    )]);

    if !getp(&getp(&${rustcrate}::make_config(), "feature"), "streaming").is_noval() {
        let sdkopts = jo(vec![(
            "feature",
            jo(vec![("streaming", jo(vec![("active", Value::Bool(true))]))]),
        )]);

        let testsdk = test_sdk(seed.clone(), at_path(&sdkopts));
        let ent = testsdk.${method}(Value::Noval);
        let items: Vec<Value> = ent
            .stream("list", Value::empty_map(), Value::empty_map())
            .expect("stream failed")
            .collect();
        assert_eq!(items.len(), 2, "stream should yield both seeded items");
    }

    // Fallback: streaming inactive still yields both materialised items.
    let plainsdk = test_sdk(seed, Value::Noval);
    let plainent = plainsdk.${method}(Value::Noval);
    let plain_items: Vec<Value> = plainent
        .stream("list", Value::empty_map(), Value::empty_map())
        .expect("stream failed")
        .collect();
    assert_eq!(plain_items.len(), 2, "fallback stream should yield both items");
}
`)
    }

    if (dofile) {
      Content(fileFlowTest(model, target, entity, fileflow, ENVVAR, method, evar, rustcrate))
    }

    if (dobasic) {
    Content(failureTests(rustcrate, props.entity, evar, method))
    Content(routeTest(entity, evar, method))
    Content(directRouteTest(model, entity, evar))

    Content(`
#[test]
fn ${evar}_entity_basic() {
    let setup = ${evar}_basic_setup(Value::Noval);
${skipBlock}`)

    const flowBody = (flow: any) => {
      const steps = flowSteps(flow) as any[]
      Content(liveFlowGate(entity, liveFlowNeeds(entity, flow), liveIdentity(entity, flow),
        ENVVAR.entid[entity.name], method, strict, steps.length > 0))

      // No create step: bootstrap entity data from existing fixture data.
      const flowHasCreate = steps.some((s: any) => s.o === 'create')
      if (!flowHasCreate) {
        const preambleVar = rustVarName(entity.name + '_ref01')
        Content(`
    // Bootstrap entity data from existing test data (no create step in flow).
    let ${preambleVar}_data_raw = vs::items(&to_map(&getpath(&["existing", "${entity.name}"], &setup.data)));
    let ${preambleVar}_data = to_map(&vs::get_elem(
        &vs::get_elem(&${preambleVar}_data_raw, &Value::Num(0.0), Value::Noval),
        &Value::Num(1.0),
        Value::Noval,
    ));
`)
      }

      // Model-driven step iteration.
      each(steps, (step: any, index: any) => {
        const opgen: OpGen = GENERATE_OP[step.o]
        if (opgen) {
          Content(LIVE_PACE)
          opgen({ ...genCtx, flow }, step, index)
          Content('\n')
        }
      })

      Content(strict || 0 === steps.length ? '' : `    }));
    if let Err(err) = outcome {
        live_observe(err, setup.live, LIVE_STRICT);
    }
`)
    }

    for (const { getOnly, plan, runs } of liveGates(entity, basicflow)) {
      Content(`    if setup.live${getOnly ? ` && std::env::var(${JSON.stringify(LIVE_GETONLY_ENV)}).map(|v| v == "TRUE").unwrap_or(false)` : ''} {
${liveExcludedLines(plan).map((line) => '        println!("{}", ' + JSON.stringify(line) + ');\n').join('')}`)
      if (!runs) {
        Content(`        eprintln!("skip: {}", ${JSON.stringify(liveExcludedSummary(plan))});
        return;
    }

`)
      }
      else {
        flowBody(plan.flow)
        Content(`        return;
    }

`)
      }
    }

    flowBody(basicflow)

    Content(`}

`)
    }

    // Setup function.
    Content(`fn ${evar}_basic_setup(extra: Value) -> EntityTestSetup {
    load_env_local();
    // Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
    let extra = match extra {
        Value::Map(_) => extra,
        _ => jo(vec![("feature", jo(vec![
            ("rbac", jo(vec![("permissions", ja(vec![Value::str("*")]))])),
            ("validate", jo(vec![("active", Value::Bool(false))])),
        ]))]),
    };

    let mut entity_data_file = manifest_dir();
    entity_data_file.push("${ctx$.stdrep.SDKREL}");
    entity_data_file.push(".sdk");
    entity_data_file.push("test");
    entity_data_file.push("entity");
    entity_data_file.push("${entity.name}");
    entity_data_file.push("${entity.Name}TestData.json");

    let entity_data = read_json(&entity_data_file);
${fixtureIdentity(entity)}
    let options = jo(vec![("entity", getp(&entity_data, "existing"))]);

    let client = test_sdk(options, at_path(&extra));

    // Generate idmap via transform, matching the TS pattern.
    let idmap = vs::transform(
        &ja(vec![${idnamesStr}]),
        &jo(vec![(
            "\`$PACK\`",
            ja(vec![
                Value::str(""),
                jo(vec![
                    ("\`$KEY\`", Value::str("\`$COPY\`")),
                    (
                        "\`$VAL\`",
                        ja(vec![
                            Value::str("\`$FORMAT\`"),
                            Value::str("upper"),
                            Value::str("\`$COPY\`"),
                        ]),
                    ),
                ]),
            ]),
        )]),
        None,
    )
    .unwrap_or_else(|_| Value::empty_map());

    // Whether *_ENTID supplied the idmap, read before env_override consumes
    // it: without it, the ids a live flow binds are the fixture's synthetic ones.
    let entid_env_raw = std::env::var("${ENVVAR.entid[entity.name]}").unwrap_or_default();
    let idmap_overridden =
        !entid_env_raw.trim().is_empty() && entid_env_raw.trim().starts_with('{');

    let env = env_override(jo(vec![
        ("${ENVVAR.entid[entity.name]}", idmap.clone()),
        ("${ENVVAR.live}", Value::str("FALSE")),
        ("${PROJUPPER}_TEST_EXPLAIN", Value::str("FALSE")),${apikeyEnvEntry}${serverEnvEntry}
    ]));

    let idmap_resolved = match to_map(&getp(&env, "${ENVVAR.entid[entity.name]}")) {
        Value::Map(m) => Value::Map(m),
        _ => to_map(&idmap),
    };
`)

    // Aliases for ancestor field names.
    for (const [key, val] of aliases) {
      Content(`
    // Add ${key} alias for the update test.
    if getp(&idmap_resolved, "${key}").is_noval() {
        let aliased = getp(&idmap_resolved, "${val}");
        setp(&idmap_resolved, "${key}", aliased);
    }
`)
    }

    Content(`
    let live = getp(&env, "${ENVVAR.live}") == Value::str("TRUE");

    let client = if live {
        let merged = vs::merge(
            // live_client_options() FIRST, so the generated entries below win:
            // sdk-test-control.json's test.client.options adds to the live
            // client, it does not redirect it.
            &ja(vec![
                live_client_options(),
                ${'' === apikeyLiveField ? 'Value::empty_map()' : apikeyLiveField}${serverLiveField},
                // A NON-NODE later entry REPLACES the accumulated map in
                // vs::merge, and the normal call passes Value::Noval - so a
                // a bare extra discarded live_client_options() and the
                // apikey/server map above it, and the live client was
                // constructed with nothing.
                match extra {
                    Value::Map(m) => Value::Map(m),
                    _ => Value::empty_map(),
                },
            ]),
            None,
        );
        ${model.const.Name}SDK::new(at_path(&to_map(&merged))).unwrap()
    } else {
        client
    };

    EntityTestSetup {
        client,
        data: entity_data,
        idmap: idmap_resolved,
        env: env.clone(),
        explain: getp(&env, "${PROJUPPER}_TEST_EXPLAIN") == Value::str("TRUE"),
        live,
        synthetic_only: live && !idmap_overridden,
        now: now_ms(),
    }
}
`)
  })

  props.stems?.push(stem)
})


const generateCreate: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = rustVarName(step.i.entvar ?? ref + '_ent')
  const datavar = rustVarName(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`    // CREATE
`)
  if (needsEnt) {
    Content(`    let ${entvar} = client.${rustMethodName(entity.name)}(Value::Noval);
`)
  }

  Content(`    let ${datavar} = to_map(&getp(
        &getpath(&["new", "${entity.name}"], &setup.data),
        "${ref}",
    ));
`)

  // Match entries from the flow step.
  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`    setp(&${datavar}, "${key}", getp(&setup.idmap, "${val}"));
`)
  }

  Content(`
    let ${datavar}_result = ${entvar}
        .create(${datavar}.clone(), Value::Noval)
        .expect("create failed");
    let ${datavar} = to_map(&${datavar}_result.data(None));
    assert!(
        matches!(${datavar}, Value::Map(_)),
        "expected create result to be a map"
    );
`)
  if (null != ctx.entity.id) {
    Content(`    assert!(
        !getp(&${datavar}, ${rid(ctx.entity)}).is_noval(),
        "expected created entity to have an id"
    );
`)
  }
}


const generateList: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = rustVarName(step.i.entvar ?? ref + '_ent')
  const matchvar = rustVarName(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const listvar = rustVarName(step.i.listvar ?? (ref + '_list' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`    // LIST
`)
  if (needsEnt) {
    Content(`    let ${entvar} = client.${rustMethodName(entity.name)}(Value::Noval);
`)
  }

  // Match map.
  const matchEntries = getMatchEntries(step)
  if (matchEntries.length === 0) {
    Content(`    let ${matchvar} = Value::empty_map();
`)
  } else {
    Content(`    let ${matchvar} = Value::empty_map();
`)
    for (const [key, val] of matchEntries) {
      Content(`    setp(&${matchvar}, "${key}", getp(&setup.idmap, "${val}"));
`)
    }
  }
  Content(liveFill(entity, step, matchvar, flow))

  Content(`
    let ${listvar} = ${entvar}
        .list(${matchvar}.clone(), Value::Noval)
        .expect("list failed");
    // list resolves to one ENTITY per record; the flow asserts on the
    // records, so map each through data().
    let ${listvar} = ja(${listvar}.iter().map(|e| e.data(None)).collect::<Vec<Value>>());
`)

  // Validators from step.v.
  const allSteps = Object.values(flowSteps(flow)) as any[]
  if (step.v) {
    for (const validator of (step as any).v) {
      const validRef = validator.def?.ref
      const hasRefData = validRef && allSteps.some((s: any) => 'create' === s.o &&
        ((s.i.ref ?? entity.name + '_ref01') === validRef))

      if ('ItemExists' === validator.apply && hasRefData) {
        const refDataVar = rustVarName(validRef + '_data')
        Content(`
    let found_item = vs::select(
        &entity_list_to_data(&${listvar}),
        &jo(vec![(${rid(entity)}, getp(&${refDataVar}, ${rid(entity)}))]),
    );
    assert!(
        !vs::is_empty(&found_item),
        "expected to find created entity in list"
    );
`)
      } else if ('ItemNotExists' === validator.apply && hasRefData) {
        const refDataVar = rustVarName(validRef + '_data')
        Content(`
    let not_found_item = vs::select(
        &entity_list_to_data(&${listvar}),
        &jo(vec![(${rid(entity)}, getp(&${refDataVar}, ${rid(entity)}))]),
    );
    assert!(
        vs::is_empty(&not_found_item),
        "expected removed entity to not be in list"
    );
`)
      }
    }
  }
}


const generateUpdate: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = rustVarName(step.i.entvar ?? ref + '_ent')
  const datavar = rustVarName(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))
  const resdatavar = rustVarName(step.i.resdatavar ?? (ref + '_resdata' + (step.i.suffix ?? '')))
  const markdefvar = rustVarName(step.i.markdefvar ?? (ref + '_markdef' + (step.i.suffix ?? '')))
  const srcdatavar = rustVarName(step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasEntIdU = null != entity.id

  Content(`    // ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`    let ${entvar} = client.${rustMethodName(entity.name)}(Value::Noval);
`)
  }
  Content(`    let ${datavar}_up = Value::empty_map();
`)
  if (hasEntIdU) {
    Content(`    setp(&${datavar}_up, "id", getp(&${srcdatavar}, ${rid(entity)}));
`)
  }

  // Data entries from step.d.
  if (step.d) {
    const dataEntries = Object.entries(step.d).filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    for (const [key] of dataEntries) {
      Content(`    setp(&${datavar}_up, "${key}", getp(&setup.idmap, "${key}"));
`)
    }
  }
  Content(parentMatch(step, `${datavar}_up`, entity, hasEntIdU ? srcdatavar : undefined))

  // TextFieldMark spec.
  if (step.s) {
    for (const spec of (step as any).s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        const fieldname = step.i.textfield
        const fieldvalue = spec.def?.mark ?? `Mark01-${ref}`
        Content(`
    let ${markdefvar}_name = "${fieldname}";
    let ${markdefvar}_value = format!("${fieldvalue}_{}", setup.now);
    setp(
        &${datavar}_up,
        ${markdefvar}_name,
        Value::str(${markdefvar}_value.clone()),
    );
`)
      }
    }
  }

  Content(`
    let ${resdatavar}_result = ${entvar}
        .${step.o}(${datavar}_up.clone(), Value::Noval)
        .expect("${step.o} failed");
    let ${resdatavar} = to_map(&${resdatavar}_result.data(None));
    assert!(
        matches!(${resdatavar}, Value::Map(_)),
        "expected ${step.o} result to be a map"
    );
`)
  if (hasEntIdU) {
    Content(sameId(liveRepeatsId(entity), `getp(&${resdatavar}, ${rid(entity)})`, `getp(&${datavar}_up, "id")`,
      'expected ' + step.o + ' result id to match'))
  }

  // Assert TextFieldMark.
  if (step.s) {
    for (const spec of (step as any).s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        Content(`    assert_eq!(
        getp(&${resdatavar}, ${markdefvar}_name),
        Value::str(${markdefvar}_value.clone()),
        "expected {} to be updated",
        ${markdefvar}_name
    );
`)
      }
    }
  }
}


const generateLoad: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = rustVarName(step.i.entvar ?? ref + '_ent')
  const matchvar = rustVarName(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const datavar = rustVarName(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))
  const srcdatavar = rustVarName(step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const hasEntVar = priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  // Was srcdatavar declared by a prior create step or the preamble?
  const flowHasCreate = Object.values(flowSteps(flow)).some((s: any) => (s as any).o === 'create')
  const preambleRef = entity.name + '_ref01'
  const hasSrcData = (!flowHasCreate && srcdatavar === rustVarName(preambleRef + '_data')) ||
    priorSteps.some((s: any) => {
      if ('create' === s.o) {
        const priorRef = s.i.ref ?? entity.name + '_ref01'
        const priorDatvar = rustVarName(s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? '')))
        return priorDatvar === srcdatavar
      }
      return false
    })

  const hasEntId = null != entity.id

  Content(`    // LOAD
`)
  if (!hasEntVar) {
    Content(`    let ${entvar} = client.${rustMethodName(entity.name)}(Value::Noval);
`)
  }
  if (!hasSrcData && (hasEntId || flowLoadReadsRecord(entity, step))) {
    Content(`    let ${srcdatavar}_raw = vs::items(&to_map(&getpath(&["existing", "${entity.name}"], &setup.data)));
    let ${srcdatavar} = to_map(&vs::get_elem(
        &vs::get_elem(&${srcdatavar}_raw, &Value::Num(0.0), Value::Noval),
        &Value::Num(1.0),
        Value::Noval,
    ));
`)
  }
  if (hasEntId) {
    Content(`    let ${matchvar} = jo(vec![("id", getp(&${srcdatavar}, ${rid(entity)}))]);
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}    let ${datavar}_loaded = ${entvar}
        .load(${matchvar}.clone(), Value::Noval)
        .expect("load failed");
    let ${datavar}_load_result = to_map(&${datavar}_loaded.data(None));
    assert!(
        matches!(${datavar}_load_result, Value::Map(_)),
        "expected load result to be a map"
    );
${sameId(liveLoadComparesId(entity, flow), `getp(&${datavar}_load_result, ${rid(entity)})`, `getp(&${srcdatavar}, ${rid(entity)})`,
  'expected load result id to match')}`)
  }
  else {
    Content(`    let ${matchvar} = Value::empty_map();
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}    let ${datavar}_loaded = ${entvar}
        .load(${matchvar}.clone(), Value::Noval)
        .expect("load failed");
    // load resolves to the ENTITY; the record is reached through data().
    assert!(
        !${datavar}_loaded.data(None).is_noval(),
        "expected load result to carry data"
    );
`)
  }
}


const generateRemove: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = rustVarName(step.i.entvar ?? ref + '_ent')
  const matchvar = rustVarName(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const srcdatavar = rustVarName(step.i.srcdatavar ?? (ref + '_data'))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`    // REMOVE
`)
  if (needsEnt) {
    Content(`    let ${entvar} = client.${rustMethodName(entity.name)}(Value::Noval);
`)
  }
  // Always match the prior-created entity by id to avoid mock-order flakes.
  Content(`    let ${matchvar} = jo(vec![("id", getp(&${srcdatavar}, ${rid(entity)}))]);
${parentMatch(step, matchvar, entity, srcdatavar)}`)
  const checked = flowRemoveChecked(entity, step)
  if (checked) {
    Content(`    if !setup.live {
        let ${matchvar}_found = to_map(&${entvar}
            .load(${matchvar}.clone(), Value::Noval)
            .expect("load before remove failed")
            .data(None));
        assert!(live_same_id(&getp(&${matchvar}_found, ${rid(entity)}), &getp(&${srcdatavar}, ${rid(entity)})), "the record loads before remove");
    }
`)
  }
  Content(`    ${entvar}
        .remove(${matchvar}.clone(), Value::Noval)
        .expect("remove failed");
`)
  if (checked) {
    Content(`    if !setup.live {
        match ${entvar}.load(${matchvar}.clone(), Value::Noval) {
            Err(err) => assert!(err.not_found(), "the removed record must not load: {}", err),
            Ok(_) => panic!("the removed record must not load"),
        }
    }
`)
  }
}


// The entity's file flow: each step moves content the model describes by
// size and seed, through the slot's handle, a binary field, or the raw body,
// and a read compares with what the flow wrote. A source is a typed argument
// beside the data, so a field or body put passes it in the call's sources. A write
// that is switched off is named.
function fileFlowTest(model: any, target: any, entity: any, flow: any, ENVVAR: any, method: string,
  evar: string, rustcrate: string): string {
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const writes = steps.some((step: any) => 'create' === step.o ||
    (step.f || []).some((file: any) => 'put' === file.dir))
  const ops = [...new Set(steps.map((step: any) => step.o))]
  const created = steps.some((step: any) => 'create' === step.o)
  const only = (() => {
    const slots = entitySlots(entity, linkedSlotOptions(model, target))
    return 1 === slots.length && '' === slots[0].name
  })()
  const handle = (file: any) => only ? 'binary()' : `binary(${JSON.stringify(file.action ?? '')})`
  const bytes = (file: any) => `file_content_bytes(${Number(file.size)}, ${Number(file.seed)})`
  const text = (file: any) => `file_content_text(${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => `client.binary().bytes(${bytes(file)}, None, None)`
  const action = (file: any, v: string) => '' === (file.action ?? '') ? '' :
    `\n        setp(&${v}, "$action", Value::str(${JSON.stringify(file.action)}));`
  const digest = (file: any) => JSON.stringify(fileContentDigest(file.content, file.size, file.seed))

  const lines: string[] = []
  steps.forEach((step: any, index: number) => {
    const files: any[] = step.f || []
    const sfx = String(index)
    const entries = Object.entries(step.m || {}).filter(([k]) => !k.endsWith('$'))
    const match = `m${sfx}`
    lines.push(`
    // ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}
    let ${match} = jo(vec![${entries.map(([k, v]) => `(${JSON.stringify(k)}, ` +
      ('id' === k && created ? `getp(&record, ${rid(entity)})` :
        '*' === v ? `Value::str(${JSON.stringify(v)})` : `first(getp(&setup.idmap, ${JSON.stringify(v)}), getp(&setup.idmap, ${JSON.stringify(k)}))`) + ')').join(', ')}]);`)

    if ('create' === step.o) {
      lines.push(`    let create${sfx} = to_map(&getp(&getpath(&["new", "${entity.name}"], &setup.data), ${JSON.stringify(step.i?.ref ?? entity.name + '_ref01')}));`)
      for (const [k, v] of entries) {
        lines.push(`    setp(&create${sfx}, ${JSON.stringify(k)}, getp(&setup.idmap, ${JSON.stringify(v)}));`)
      }
      const srcs: string[] = []
      for (const file of files) {
        if ('text' === file.content) {
          lines.push(`    setp(&create${sfx}, "$body", Value::str(${text(file)}));`)
        }
        else {
          srcs.push(`(${JSON.stringify('field' === file.via ? file.field : '$body')}.to_string(), ${source(file)})`)
        }
        if ('' !== (file.action ?? '')) {
          lines.push(`    setp(&create${sfx}, "$action", Value::str(${JSON.stringify(file.action)}));`)
        }
      }
      lines.push(`    record = client.${method}(Value::Noval)
        .create_with(create${sfx}, Value::Noval, OpWith::sources(vec![${srcs.join(', ')}]))
        .expect("create")
        .data(None);
    assert!(!getp(&record, ${rid(entity)}).is_noval(), "expected the created record's identity");
    own.push(getp(&record, "id"));
    moved += ${files.length};`)
      return
    }

    if ('remove' === step.o) {
      lines.push(`    at(&record, &${match}).remove(${match}.clone(), Value::Noval).expect("remove");`)
      return
    }

    files.forEach((file: any, fi: number) => {
      const v = `d${sfx}_${fi}`
      const opwith = step.o + '_with'
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`    at(&record, &${match}).${handle(file)}.put(${source(file)}, Value::Noval, Value::Noval).expect("put");`)
      }
      else if ('put' === file.dir && 'text' === file.content) {
        lines.push(`    if setup.live {
        let ${v} = vs::clone(&${match});${action(file, v)}
        setp(&${v}, "$body", Value::str(${text(file)}));
        at(&record, &${match}).${step.o}(${v}, Value::Noval).expect("${step.o}");
    }`)
      }
      else if ('put' === file.dir) {
        const key = 'field' === file.via ? JSON.stringify(file.field) : '"$body"'
        lines.push(`    let ${v} = vs::clone(&${match});${action(file, v)}
    at(&record, &${match}).${opwith}(${v}, Value::Noval, OpWith::sources(vec![(${key}.to_string(), ${source(file)})]))
        .expect("${step.o}");`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`    if !setup.live {
        seed(&own, ${true === file.first ? '&Value::empty_map()' : '&' + match}, ${JSON.stringify(file.action ?? '')});
    }`)
        }
        lines.push(`    let got${sfx} = at(&record, &${match}).${handle(file)}.bytes(Value::Noval, Value::Noval).expect("bytes");`)
        lines.push(null == file.size ? `    assert!(!got${sfx}.is_empty());` :
          `    assert_eq!(got${sfx}, ${bytes(file)});
    assert_eq!(sha256_hex(&got${sfx}), ${digest(file)});`)
      }
      else {
        lines.push(`    if setup.live {
        let ${v} = vs::clone(&${match});${action(file, v)}
        let got${sfx} = at(&record, &${match}).load(${v}, Value::Noval).expect("load").data(None);
        let got${sfx} = getp(&got${sfx}, "$body").as_str().map(|s| s.to_string()).unwrap_or_default();
        ${null == file.size ? `assert!(!got${sfx}.is_empty());` :
          `assert_eq!(got${sfx}, ${text(file)});
        assert_eq!(sha256_hex(got${sfx}.as_bytes()), ${digest(file)});`}
    }`)
      }
      // The mock keeps no text body: a text step runs live only.
      lines.push('text' === file.content ? `    if setup.live {
        moved += 1;
    } else {
        offline += 1;
    }` : '    moved += 1;')
    })
  })

  return `
#[test]
fn ${evar}_entity_file() {
    let setup = ${evar}_basic_setup(Value::Noval);
    let mode = if setup.live { "live" } else { "unit" };
    for op in [${ops.map((o) => JSON.stringify(o)).join(', ')}] {
        let (skip, reason) = is_control_skipped("entityOp", &format!("${entity.name}.{}", op), mode);
        if skip && !setup.live {
            eprintln!("skip: {}", reason);
            return;
        }
    }
${writes ? `    if setup.live && std::env::var(${JSON.stringify(LIVE_GETONLY_ENV)}).map(|v| v == "TRUE").unwrap_or(false) {
        eprintln!("skip: GET-only live run: the ${flow.name} flow writes");
        return;
    }
` : ''}${hasLiveScenarios(model) ? `    if setup.live {
        eprintln!("skip: Covered by live operation scenarios");
        return;
    }
` : ''}    let client = setup.client.clone();
${created ? '    #[allow(unused_assignments)]\n' : ''}    let mut record = Value::empty_map();
    let mut own: Vec<Value> = Vec::new();
    let mut moved = 0;
    let mut offline = 0;

    // Each step addresses its record afresh: a read of text replaces an entity's data.
    let at = |record: &Value, m: &Value| {
        let ent = client.${method}(Value::Noval);
        let data = vs::merge(&ja(vec![vs::clone(record), vs::clone(m)]), None);
        ent.data(Some(&data));
        ent.matchv(Some(m));
        ent
    };
    let first = |a: Value, b: Value| if a.is_noval() { b } else { a };

    // Offline, a read of content the flow did not write reads what the mock is
    // seeded with, under the record it names, or with no id under each there is.
    let seed = |own: &[Value], m: &Value, slot: &str| {
        let ids = match getp(m, "id") {
            Value::Noval | Value::Null => {
                let mut held = vs::keysof_vec(&getpath(&["existing", "${entity.name}"], &setup.data));
                held.extend(own.iter().map(|id| vs::stringify(id, None, false)));
                held
            }
            id => vec![vs::stringify(&id, None, false)],
        };
        let key = if slot.is_empty() { "$body" } else { slot };
        let content = Value::list(file_content_bytes(64, 0).into_iter().map(|b| Value::Num(b as f64)).collect());
        let held = ids.iter().map(|id| (id.as_str(), jo(vec![(key, content.clone())]))).collect();
        let seeds = jo(vec![("${entity.name}", jo(held))]);
        ${rustcrate}::core::helpers::call_vfn(&getp(&client.get_utility().custom.borrow(), "testSeedSlots"), &seeds);
    };
${lines.join('\n')}

${leftWrites(flow).map((text) => `    println!("{}", ${JSON.stringify('file: ' + flow.name + ' ' + text)});\n`).join('')}    println!("file: ${flow.name} moved {} transfer(s), {} left to a live run", moved, offline);
}
`
}


// The record field the entity's identity is read from, as a Rust string.
function rid(entity: any): string {
  return JSON.stringify(entityRecordIdField(entity))
}


const LIVE_PACE = `    if setup.live {
        live_pace();
    }
`


// A result's identity matches the one asked for, live only as the live
// entity harness compares it.
function sameId(compares: boolean, result: string, expected: string, message: string): string {
  const check = `assert!(live_same_id(&${result}, &${expected}), ${JSON.stringify(message)});`
  return !compares ? `    if !setup.live {
        ${check}
    }
` : `    ${check}
`
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  return 'id' === entityRecordIdField(entity) ? '' : `
    let fixture_map = to_map(&getpath(&["existing", "${entity.name}"], &entity_data));
    for fixture_key in vs::keysof_vec(&fixture_map) {
        let fixture_rec = vs::lookup(&fixture_map, &Value::str(fixture_key));
        if matches!(fixture_rec, Value::Map(_)) && !getp(&fixture_rec, "id").is_noval() {
            setp(&fixture_rec, ${rid(entity)}, getp(&fixture_rec, "id"));
        }
    }
`
}


// A child's route names its parents, and an entity no earlier step has
// filled knows none of them, so the call itself gives each parent id. A live
// ENTID may key a parent by its field name, the fixture by its own name.
function rustLit(value: any): string {
  if ('string' === typeof value) return `Value::str(${JSON.stringify(value)})`
  if ('boolean' === typeof value) return `Value::Bool(${value})`
  return `Value::Num(${Number.isInteger(value) ? value + '.0' : value})`
}


// A live step sends each example its route requires and the step leaves unbound.
function liveFill(entity: any, step: any, matchvar: string, flow: any): string {
  const fills = liveStepExamples(entity, step, flow)
  const omit = liveUnrouted(entity, step, flow)
  return 0 === fills.length + omit.length ? '' : `    if setup.live {
${fills.map(([k, ex]) => `        setp(&${matchvar}, ${JSON.stringify(k)}, ${rustLit(ex)});\n`).join('')}${liveOmit(omit, matchvar, '        ')}    }
`
}


// A binding the live route does not take is sent only as *_ENTID gives it.
function liveOmit(omit: [string, string][], matchvar: string, indent: string): string {
  return omit.map(([name, key]) =>
    `${indent}if setup.synthetic_only || getp(&setup.idmap, ${JSON.stringify(key)}).is_noval() {
${indent}    vs::del_prop(${matchvar}.clone(), &Value::str(${JSON.stringify(name)}));
${indent}}
`).join('')
}


function parentMatch(step: any, matchvar: string, entity?: any, srcdatavar?: string): string {
  const own = null == srcdatavar ? [] : flowOwnIdParams(entity, step)
  return Object.entries(step.m || {})
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    .map(([key, val]: any) => own.includes(key) ? `    setp(&${matchvar}, "${key}", match getp(&${srcdatavar}, "${key}") {
        v if v.is_nullish() => getp(&${srcdatavar}, ${rid(entity)}),
        v => v,
    });
` : `    setp(&${matchvar}, "${key}", match getp(&setup.idmap, "${key}") {
        v if v.is_nullish() => getp(&setup.idmap, "${val}"),
        v => v,
    });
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
    return parentMatch(step, matchvar) + (0 === own.length ? '' : `    if !setup.live {
${own.map((arg) => `        if let v @ (Value::Str(_) | Value::Num(_) | Value::Bool(_)) = getp(&${srcdatavar}, "${arg.field}") {
            setp(&${matchvar}, "${arg.name}", v);
        }
`).join('')}    }
`)
  }
  return route.args.map((arg) => {
    const get = (key: string) => `getp(&setup.idmap, "${key}")`
    const bound = 1 === arg.idmap.length ? get(arg.idmap[0]) : `match ${get(arg.idmap[0])} {
            v if v.is_nullish() => ${get(arg.idmap[1])},
            v => v,
        }`
    return `    setp(&${matchvar}, "${arg.name}", ${null == arg.field ? bound :
      `match getp(&${srcdatavar}, "${arg.field}") {
        v @ (Value::Str(_) | Value::Num(_) | Value::Bool(_)) => v,
        _ => ${bound},
    }`});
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


// A failed operation fails a stream as it fails the operation: a transport
// failure, and a hook that rejects the call. The caller's ctrl stays its own.
// An invalid request fails with validate's own error, before it is sent, and
// a sink that panics leaves that error as it is. A rust hook cannot
// throw, so there is no throwing-hook case.
function failureTests(rustcrate: string, entity: ModelEntity, evar: string, method: string): string {
  const feature = (name: string) =>
    `getp(&getp(&${rustcrate}::make_config(), "feature"), "${name}").is_noval()`
  let out = ''

  if (opReachable((entity.op as any)?.list, [])) {
    out += `
#[test]
fn ${evar}_entity_stream_error() {
    let offline = jo(vec![("net", jo(vec![("offline", Value::Bool(true))]))]);
    let err = test_sdk(offline.clone(), Value::Noval)
        .${method}(Value::Noval)
        .stream("list", Value::empty_map(), Value::empty_map())
        .err()
        .expect("a failed operation should fail the stream");
    assert!(err.msg.contains("offline"), "{}", err.msg);

    let quiet = jo(vec![("ctrl", jo(vec![("throw", Value::Bool(false))]))]);
    assert!(test_sdk(offline, Value::Noval)
        .${method}(Value::Noval)
        .stream("list", Value::empty_map(), quiet)
        .is_ok());

    if !${feature('rbac')} {
        let denied = test_sdk(Value::Noval, at_path(&jo(vec![(
            "feature",
            jo(vec![("rbac", jo(vec![
                ("active", Value::Bool(true)),
                ("rules", jo(vec![("${entity.name}.list", Value::str("nobody"))])),
            ]))]),
        )])));
        let denyerr = denied
            .${method}(Value::Noval)
            .stream("list", Value::empty_map(), Value::empty_map())
            .err()
            .expect("a denied operation should fail the stream");
        assert_eq!(denyerr.code, "rbac_denied");
    }
}

#[test]
fn ${evar}_entity_stream_ctrl() {
    let explain = Value::empty_map();
    let ctrl = jo(vec![("explain", explain.clone())]);
    let items: Vec<Value> = test_sdk(Value::Noval, Value::Noval)
        .${method}(Value::Noval)
        .stream("list", Value::empty_map(), jo(vec![("ctrl", ctrl.clone())]))
        .expect("stream failed")
        .collect();
    assert!(getp(&ctrl, "stream").is_noval(), "the stream changed the caller's ctrl");
    let filled = match &explain {
        Value::Map(m) => !m.borrow().is_empty(),
        _ => false,
    };
    assert!(filled, "the caller's explain record was not filled");
}
`
  }

  const bad = invalidRequest(entity)
  if (null != bad) {
    const args = Object.entries(bad.args)
      .map(([k, v]) => '(' + JSON.stringify(k) + ', ' +
        ('number' === typeof v ? 'Value::Num(' + v + '.0)' :
          'boolean' === typeof v ? 'Value::Bool(' + v + ')' :
            'Value::str(' + JSON.stringify(v) + ')') + ')')
      .join(', ')
    out += `
#[test]
fn ${evar}_entity_validate() {
    if ${feature('validate')} {
        return;
    }
    let called = Rc::new(std::cell::Cell::new(0));
    let seen = called.clone();
    let sink = ${rustcrate}::core::helpers::vfn(move |_: &Value| -> Value {
        seen.set(seen.get() + 1);
        panic!("sink failure")
    });
    let client = test_sdk(Value::Noval, at_path(&jo(vec![(
        "feature",
        jo(vec![("validate", jo(vec![("active", Value::Bool(true)), ("sink", sink)]))]),
    )])));
    let err = client
        .${method}(Value::Noval)
        .${bad.op}(jo(vec![${args}]), Value::Noval)
        .err()
        .expect("an invalid request should fail");
    assert_eq!(err.code, "validate_failed");
    assert_eq!(called.get(), 1, "the sink was not called once");
}
`
  }

  return out
}


// An entity the caller lets go is freed, and so is one that ran the first of
// list and load its route parameters reach, with each entity a list made, under
// the streaming feature where the SDK has it. An entity keeps its client, which
// goes with the last entity.
function freedTest(entity: ModelEntity, evar: string, method: string, rustcrate: string): string {
  const freed = ['list', 'load'].map((op) => ({ op, params: routeParams((entity.op as any)?.[op]) }))
    .find(({ op, params }) => opReachable((entity.op as any)?.[op], params.map((p) => p.name)))
  const given = null == freed || 0 === freed.params.length ? 'Value::empty_map()' : 'jo(vec![' + freed.params
    .map((p) => '(' + JSON.stringify(p.name) + ', ' + ('number' === typeof p.value ?
      'Value::Num(' + p.value + '.0)' : 'Value::str(' + JSON.stringify(p.value) + ')') + ')').join(', ') + '])'

  return `
#[test]
fn ${evar}_entity_freed() {
    let seed = jo(vec![(
        "entity",
        jo(vec![(
            "${entity.name}",
            jo(vec![
                ("f1", jo(vec![("id", Value::str("f1"))])),
                ("f2", jo(vec![("id", Value::str("f2"))])),
            ]),
        )]),
    )]);
    let sdkopts = if getp(&getp(&${rustcrate}::make_config(), "feature"), "streaming").is_noval() {
        Value::Noval
    } else {
        jo(vec![("feature", jo(vec![("streaming", jo(vec![("active", Value::Bool(true))]))]))])
    };
    let client = test_sdk(seed, at_path(&sdkopts));

    let made = {
        let ent = client.${method}(Value::Noval);
        Rc::downgrade(&ent)
    };
    assert!(made.upgrade().is_none(), "an entity the caller let go outlived its scope");
` + (null == freed ? '' : 'list' === freed.op ? `
    let (ran, items) = {
        let ent = client.${method}(Value::Noval);
        let out = ent.list(${given}, Value::Noval).unwrap_or_default();
        (Rc::downgrade(&ent), out.iter().map(Rc::downgrade).collect::<Vec<_>>())
    };
    assert!(ran.upgrade().is_none(), "an entity that ran list outlived its scope");
${0 < freed.params.length ? '' : `    assert!(!items.is_empty(), "list made no entity");
`}    assert!(items.iter().all(|e| e.upgrade().is_none()), "an entity list made outlived its scope");
` : `
    let ran = {
        let ent = client.${method}(Value::Noval);
        let _ = ent.${freed.op}(${given}, Value::Noval);
        Rc::downgrade(&ent)
    };
    assert!(ran.upgrade().is_none(), "an entity that ran ${freed.op} outlived its scope");
`) + `
    let ent = client.${method}(Value::Noval);
    let kept = Rc::downgrade(&client);
    drop(client);
    assert!(kept.upgrade().is_some(), "an entity let its client go");
` + (null == freed ? '' : `    if let Err(err) = ent.${freed.op}(${given}, Value::Noval) {
        assert!(!["client_freed", "fetch_no_client"].contains(&err.code.as_str()), "{}", err.msg);
    }
`) + `    drop(ent);
    assert!(kept.upgrade().is_none(), "a client outlived its last entity");
}
`
}


// A create's path parameters are given on the entity, in the data or by the client's
// params option; in the data alone where the rest of the call names another route's. A
// parameter may have a secret's name, so the URL is read with cleaning off.
function routeTest(entity: ModelEntity, evar: string, method: string): string {
  const params = routeParams((entity.op as any)?.create)
  if (0 === params.length) {
    return ''
  }
  const { rest, rivals } = routeCall((entity.op as any)?.create)
  const literal = (args: { name: string, value: string | number }[]) =>
    'jo(vec![' + args.map((p) => '(' + JSON.stringify(p.name) + ', ' +
      ('number' === typeof p.value ? 'Value::Num(' + p.value + '.0)' : 'Value::str(' + JSON.stringify(p.value) + ')') +
      ')').join(', ') + '])'
  const shown = params.map((p) => JSON.stringify(String(p.value))).join(', ')
  const open = 0 === rivals.length
  return `
#[test]
fn ${evar}_entity_create_route() {
    let clean = || jo(vec![("active", Value::Bool(false))]);
    let client = test_sdk(Value::Noval, at_path(&jo(vec![("clean", clean())])));
${open ? `    let dflt = test_sdk(Value::Noval, at_path(&jo(vec![("clean", clean()), ("params", ${literal(params)})])));` :
      `    println!("create-route: ${entity.name}.create takes its route parameters from the data alone, as another route takes ${rivals.join(' and ')}");`}
    for (ent, data) in [
        (client.${method}(Value::Noval), ${literal([...params, ...rest])}),
${open ? `        (client.${method}(${literal(params)}), ${literal(rest)}),
        (dflt.${method}(Value::Noval), ${literal(rest)}),\n` : ''}    ] {
        let explain = jo(vec![]);
        let out = ent.create(data, jo(vec![("explain", explain.clone())])).expect("create should reach its route");
        assert!(Rc::ptr_eq(&out, &ent));
        let url = match getp(&getp(&explain, "fetchdef"), "url") {
            Value::Str(s) => s,
            _ => String::new(),
        };
        for val in [${shown}] {
            assert!(url.contains(val), "{} lacks {}", url, val);
        }
    }
}
`
}


// A direct() call of the create's route, written as the API names its
// placeholders, takes them from the params option under the model's names.
function directRouteTest(model: Model, entity: ModelEntity, evar: string): string {
  const path = routeDirectPath(model, (entity.op as any)?.create)
  if ('' === path) {
    return ''
  }
  const params = routeParams((entity.op as any)?.create)
  const given = 'jo(vec![' + params.map((p) => '(' + JSON.stringify(p.name) + ', ' +
    ('number' === typeof p.value ? 'Value::Num(' + p.value + '.0)' : 'Value::str(' + JSON.stringify(p.value) + ')') +
    ')').join(', ') + '])'
  const shown = params.map((p) => JSON.stringify(String(p.value))).join(', ')
  return `
#[test]
fn ${evar}_entity_direct_route() {
    let dflt = test_sdk(Value::Noval, at_path(&jo(vec![("params", ${given})])));
    let fetchdef = dflt
        .prepare(jo(vec![("path", Value::str(${JSON.stringify(path)})), ("method", Value::str("GET"))]))
        .expect("prepare should fill its route");
    let url = match getp(&fetchdef, "url") {
        Value::Str(s) => s,
        _ => String::new(),
    };
    for val in [${shown}] {
        assert!(url.contains(val), "{} lacks {}", url, val);
    }
}
`
}


export {
  TestEntity
}
