import { stringLiteral, flowSteps, leftWrites, opReachable, opRequestShape, validateSeeds, fact, fileContentDigest, routeCall, routeParams, routeDirectPath } from '@voxgig/sdkgen'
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

import { formatPhpValue, phpNamespace } from './utility_php'

import { LANG, phpEntityAccessor } from './Language_php'


const lit = (text: any): string => stringLiteral(LANG, String(text))


// The live prologue of a flow built from offline fixtures: blocked without
// the ids it binds, a create-less load reading the first listed record, and
// a lenient run observing its checks rather than failing on them.
function liveFlowGate(entity: any, needs: any, identity: any, entidEnv: string, accessor: string,
  strict: boolean): string {
  let out = ''
  if (null != needs.examples) {
    out += `        if (!empty($setup["live"])) {
            foreach ([${needs.examples
      .map(([k, ex]: any) => lit(k) + ' => ' + formatPhpValue(ex)).join(', ')}] as $_liveKey => $_liveEx) {
                if (!empty($setup["synthetic_only"]) || null === ($setup["idmap"][$_liveKey] ?? null)) {
                    $setup["idmap"][$_liveKey] = $_liveEx;
                }
            }
        }
`
  }
  if (0 < needs.keys.length) {
    out += `        if (!empty($setup["live"])) {
            foreach ([${needs.keys.map((k: string) => lit(k)).join(', ')}] as $_liveKey) {
                if (!empty($setup["synthetic_only"]) || null === ($setup["idmap"][$_liveKey] ?? null)) {
                    Runner::live_miss(self::LIVE_STRICT, "Live entity test blocked: needs " . $_liveKey . " via ${entidEnv}");
                }
            }
        }
`
  }
  if (null != needs.blocked) {
    out += `        if (!empty($setup["live"])) {
            Runner::live_miss(self::LIVE_STRICT, "Live entity test blocked: " . ${lit(needs.blocked)});
        }
`
  }
  out += '        $client = $setup["client"];\n'
  if (null != needs.record) {
    const id = `$setup["idmap"][${lit(needs.record)}] ?? null`
    out += `        if (!empty($setup["live"])) {
            Runner::live_existing($setup, self::LIVE_STRICT, ${lit(entity.name)},
                fn() => [["id" => ${id}]], ${lit(identity.field)}, ${id});
        }
`
  }
  if (null != needs.discover) {
    const match = '[' + Object.entries(needs.discover)
      .map(([k, v]: any) => `${lit(k)} => $setup["idmap"][${lit(v)}] ?? null`)
      .concat(liveRouteExamples(entity, 'list', Object.keys(needs.discover))
        .map(([k, ex]) => `${lit(k)} => ${formatPhpValue(ex)}`)).join(', ') + ']'
    const omit = needs.unrouted || []
    out += `        if (!empty($setup["live"])) {
            $_liveId = empty($setup["synthetic_only"]) ? ($setup["idmap"][${lit(identity.key)}] ?? null) : null;
${undefined === identity.ex ? '' : `            $_liveId = $_liveId ?? ${formatPhpValue(identity.ex)};
`}${0 === omit.length ? '' : `            $_liveMatch = ${match};
${liveOmit(omit, '_liveMatch', '            ')}`}            Runner::live_pace();
            Runner::live_existing($setup, self::LIVE_STRICT, ${lit(entity.name)},
                fn() => $client->${accessor}(null)->list(${0 === omit.length ? match : '$_liveMatch'}, null), ${lit(identity.field)}, $_liveId);
        }
`
  }
  if (!strict) {
    out += '        try {\n'
  }
  return out
}


type GenCtx = {
  model: Model
  entity: ModelEntity
  flow: ModelEntityFlow
  PROJUPPER: string
  accessor: string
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

  const entName = nom(entity, 'Name')
  const accessor = phpEntityAccessor(entName)

  const ENVVAR = fact(model.main[KIT], 'env')
  const PROJUPPER = ENVVAR.prefix

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n        ${lit(ENVVAR.apikey)} => "",${authSecret ? `\n        ${lit(ENVVAR.secret)} => "",` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `\n                ...Runner::credential($env[${lit(ENVVAR.apikey)}]${authSecret ? `, $env[${lit(ENVVAR.secret)}]` : ''}),`
    : ''

  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: makeOptions raises rather than
  // request a URL with a literal `{account_id}` in it. So the live suite
  // takes them from the environment the same way it takes the apikey.
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n        ${lit(ENVVAR.server[v.name])} => ${formatPhpValue(v.dflt)},`).join('')
  const serverLiveField = 0 === svars.length ? '' : `
                "server" => ["variable" => [${svars
      .map((v: any) => `
                    ${lit(v.name)} => $env[${lit(ENVVAR.server[v.name])}],`).join('')}
                ]],`

  const idnames = [...new Set([...(dobasic ? buildIdNames(entity, basicflow as any) : []),
    ...(dofile ? buildIdNames(entity, fileflow) : [])])]
  const idnamesStr = idnames.map(n => `${lit(n)}`).join(', ')

  const allSteps = (dobasic ? Object.values(flowSteps(basicflow as any)) : []) as any[]
  const updateData = Object.entries(Object.assign({}, ...allSteps
    .filter((s: any) => 'update' === s.o || 'patch' === s.o).map((s: any) => s.d || {})))
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  const aliases = updateData.map(([k, v]: any) => [k, v])

  const genCtx: GenCtx = { model, entity, flow: basicflow as any, PROJUPPER, accessor }
  const filetest = dofile ? fileFlowTest(model, entity, fileflow, accessor) : ''

  const strict = liveStrict(model, target.name)
  const entidEnv = ENVVAR.entid[entity.name]

  File({ name: entity.Name + 'EntityTest.' + target.ext }, () => {

    Content(`<?php
declare(strict_types=1);

// ${entity.Name} entity test

require_once __DIR__ . '/../${model.const.Name.toLowerCase()}_sdk.php';
require_once __DIR__ . '/Runner.php';

use PHPUnit\\Framework\\TestCase;
use ${phpNamespace(model)}\\Struct\\Struct as Vs;
${hasList && dobasic ? failHookClass(model, entity) : ''}
class ${entity.Name}EntityTest extends TestCase
{
${liveStrictNote(strict, '//', '    ')}
    private const LIVE_STRICT = ${strict};
${dobasic ? '' : filetest + '}\n\n'}`)

    if (dobasic) {
      Content(`
    public function test_create_instance(): void
    {
        $testsdk = ${model.const.Name}SDK::test(null, null);
        $ent = $testsdk->${accessor}(null);
        $this->assertNotNull($ent);
    }
${hasList ? `
    // The entity stream(action, ...) method runs the op pipeline
    // and yields result items. With the streaming feature active it yields the
    // feature's incremental output; otherwise it falls back to the materialised
    // list so stream always yields.
    public function test_stream(): void
    {
        $seed = [
            "entity" => [
                ${lit(entity.name)} => [
                    "s1" => ["id" => "s1"],
                    "s2" => ["id" => "s2"],
                    "s3" => ["id" => "s3"],
                ],
            ],
        ];

        // Fallback: streaming inactive -> yields the materialised list items.
        $base = ${model.const.Name}SDK::test($seed, null);
        $seen = iterator_to_array($base->${accessor}(null)->stream("list", null, null), false);
        $this->assertCount(3, $seen);

        // Inbound: streaming active -> yields each item from the feature.
        $cfg = ${model.const.Name}Config::shared_config();
        if (isset($cfg["feature"]) && is_array($cfg["feature"]) && isset($cfg["feature"]["streaming"])) {
            $sdk = ${model.const.Name}SDK::test($seed, Runner::atPath(["feature" => ["streaming" => ["active" => true]]]));
            $got = [];
            foreach ($sdk->${accessor}(null)->stream("list", null, null) as $item) {
                if (is_array($item) && array_is_list($item)) {
                    foreach ($item as $sub) {
                        $got[] = $sub;
                    }
                } else {
                    $got[] = $item;
                }
            }
            $this->assertCount(3, $got);
        }
    }
${failureTests(model, entity, accessor)}${validateListTest(model, entity, accessor)}` : ''}${validateTest(model, props.entity, accessor)}${validateBareListTest(model, entity, accessor)}${routeTest(model, entity, accessor)}${filetest}
    public function test_basic_flow(): void
    {
        $setup = ${entity.name}_basic_setup(null);
        // Per-op sdk-test-control.json skip.
        $_live = !empty($setup["live"]);
        foreach ([${(Array.from(new Set((allSteps as any[]).map((s: any) => s.o).filter(Boolean)))).map(o => `${lit(o)}`).join(', ')}] as $_op) {
            [$_shouldSkip, $_reason] = Runner::is_control_skipped("entityOp", "${entity.name}." . $_op, $_live ? "live" : "unit");
            if ($_shouldSkip) {
                $this->markTestSkipped($_reason ?? "skipped via sdk-test-control.json");
                return;
            }
        }
`)

    const flowBody = (flow: any) => {
      const steps = flowSteps(flow) as any[]
      const flowHasCreate = steps.some((s: any) => s.o === 'create')

      // Never emit a REMOVE (or its removed-item verify LIST) without a
      // preceding CREATE: a coherent CRUD flow only removes what it created,
      // so a create-less remove would mutate pre-existing (live) data.
      const emits = (step: any) => null != GENERATE_OP[step.o] && (flowHasCreate ||
        ('remove' !== step.o &&
          !('list' === step.o && (step.v || []).some((v: any) => 'ItemNotExists' === v.apply))))
      const runs = steps.some(emits)

      Content(liveFlowGate(entity, liveFlowNeeds(entity, flow), liveIdentity(entity, flow), entidEnv, accessor,
        strict || !runs) + '\n')

      if (!flowHasCreate) {
        Content(`        // Bootstrap entity data from existing test data.
        $${entity.name}_ref01_data_raw = Vs::items(Helpers::to_map(
            Vs::getpath($setup["data"], "existing.${entity.name}")));
        $${entity.name}_ref01_data = null;
        if (count($${entity.name}_ref01_data_raw) > 0) {
            $${entity.name}_ref01_data = Helpers::to_map($${entity.name}_ref01_data_raw[0][1]);
        }

`)
      }

      each(steps, (step: any, index: any) => {
        if (emits(step)) {
          Content(LIVE_PACE)
          GENERATE_OP[step.o]({ ...genCtx, flow }, step, index)
          Content('\n')
        }
      })

      // PHPUnit reports a test that asserts nothing as risky, neither a pass nor a skip.
      Content(!runs ? `        $this->markTestSkipped(${formatPhpValue(entity.name + ': the basic flow has no step to run')});
` : strict ? '' : `        } catch (\\Throwable $e) {
            Runner::live_observe($e, $setup, self::LIVE_STRICT);
        }
`)
    }

    for (const { getOnly, plan, runs } of liveGates(entity, basicflow!)) {
      Content(`        if (!empty($setup["live"])${getOnly ? ` && getenv(${formatPhpValue(LIVE_GETONLY_ENV)}) === "TRUE"` : ''}) {
${liveExcludedLines(plan).map((line) =>
  '            fwrite(STDOUT, ' + formatPhpValue(line) + ' . "\\n");\n').join('')}`)
      if (!runs) {
        Content(`            $this->markTestSkipped(${formatPhpValue(liveExcludedSummary(plan))});
        }

`)
      }
      else {
        flowBody(plan.flow)
        Content(`            return;
        }

`)
      }
    }

    flowBody(basicflow!)

    Content(`    }
}

`)
    }

    // Generate setup function
    Content(`function ${entity.name}_basic_setup($extra)
{
    Runner::load_env_local();
    // Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
    $extra ??= ["feature" => ["rbac" => ["permissions" => ["*"]], "validate" => ["active" => false]]];

    $entity_data_file = __DIR__ . '/../${ctx$.stdrep.SDKREL}/.sdk/test/entity/${entity.name}/${entity.Name}TestData.json';
    $entity_data_source = file_get_contents($entity_data_file);
    $entity_data = json_decode($entity_data_source, true);
${fixtureIdentity(entity)}
    $options = [];
    $options["entity"] = $entity_data["existing"];

    $client = ${model.const.Name}SDK::test($options, Runner::atPath($extra));

`)

    // Generate idmap: key => UPPER(key)
    Content(`    // Generate idmap.
    $idmap = [];
    foreach ([${idnamesStr}] as $k) {
        $idmap[$k] = strtoupper($k);
    }

`)

    Content(`    // Whether *_ENTID supplied the idmap, read before env_override consumes
    // it: without it, the ids a live flow binds are the fixture's synthetic ones.
    $entid_env_raw = getenv(${lit(ENVVAR.entid[entity.name])});
    $idmap_overridden = $entid_env_raw !== false && str_starts_with(trim($entid_env_raw), "{");

    $env = Runner::env_override([
        ${lit(ENVVAR.entid[entity.name])} => $idmap,
        ${lit(ENVVAR.live)} => "FALSE",
        "${PROJUPPER}_TEST_EXPLAIN" => "FALSE",${apikeyEnvEntry}${serverEnvEntry}
    ]);

    $idmap_resolved = Helpers::to_map(
        $env[${lit(ENVVAR.entid[entity.name])}]);
    if ($idmap_resolved === null) {
        $idmap_resolved = Helpers::to_map($idmap);
    }
`)

    // Add aliases
    for (const [key, val] of aliases) {
      Content(`    if (!isset($idmap_resolved[${lit(key)}])) {
        $idmap_resolved[${lit(key)}] = $idmap_resolved[${lit(val)}];
    }
`)
    }

    Content(`
    if ($env[${lit(ENVVAR.live)}] === "TRUE") {
        $merged_opts = Vs::merge([
            // FIRST, so the generated fields below win: sdk-test-control.json's
            // test.client.options adds to the live client, it does not redirect it.
            Runner::live_client_options(),
            [${apikeyLiveField}${serverLiveField}
            ],
            // ismap, not a plain "?? []" default: an empty PHP array is a
            // LIST, and a non-map later entry REPLACES the accumulated map in
            // merge - so the no-extras call discarded live_client_options()
            // and the apikey/server map above it.
            Vs::ismap($extra) ? $extra : new \\stdClass(),
        ]);
        // "?? []" because merge legitimately answers with a stdClass when every
        // contributing entry is an EMPTY map - an SDK with no apikey and no
        // server variables generates an empty middle entry, so that is the
        // common case, not the edge one. to_map returns null for a non-array by
        // design, and the constructor takes a non-nullable array, so without the
        // fallback every such SDK died on "must be of type array, null given"
        // the moment live mode was switched on. Offline mode never reaches this
        // branch, which is why the offline suite stayed green.
        $client = new ${model.const.Name}SDK(Runner::atPath(Helpers::to_map($merged_opts) ?? []));
    }

    $live = $env[${lit(ENVVAR.live)}] === "TRUE";
    return [
        "client" => $client,
        "data" => $entity_data,
        "idmap" => $idmap_resolved,
        "env" => $env,
        "explain" => $env["${PROJUPPER}_TEST_EXPLAIN"] === "TRUE",
        "live" => $live,
        "synthetic_only" => $live && !$idmap_overridden,
        "now" => (int)(microtime(true) * 1000),
    ];
}
`)
  })
})


// The entity's file flow: each step moves content the model describes by
// size and seed, through the slot's handle, a binary field, or the raw body,
// and a read compares with what the flow wrote. Steps switched off are left
// out, as in a basic flow, and a write among them is named. See
// TestEntity_ts.ts for the reference.
function fileFlowTest(model: any, entity: any, flow: any, accessor: string): string {
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const writes = steps.some((step: any) => 'create' === step.o ||
    (step.f || []).some((file: any) => 'put' === file.dir))
  const ops = [...new Set(steps.map((step: any) => step.o))]
  const created = steps.some((step: any) => 'create' === step.o)
  const recid = `$record[${null == entity.id ? '"id"' : rid(entity)}]`
  const content = (file: any) =>
    `Runner::file_content(${lit(file.content)}, ${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ?
    `$client->binary()->bytes(${content(file)})` : content(file)
  const select = (file: any) => '' === (file.action ?? '') ? '' :
    `'$action' => ${lit(file.action)}, `
  const phpStr = (v: string) => "'" + v.replace(/[\\']/g, '\\$&') + "'"
  const handle = (file: any) => '' === (file.action ?? '') ? 'binary()' :
    `binary(${lit(file.action)})`

  const lines: string[] = []
  for (const step of steps) {
    const files: any[] = step.f || []
    const suffix = step.i?.suffix ?? ''
    const match = '[' + Object.entries(step.m || {})
      .filter(([k]) => !k.endsWith('$'))
      .map(([k, v]) => `${lit(k)} => ` + ('id' === k && created ? recid :
        '*' === v ? lit(v) : `($setup["idmap"][${lit(v)}] ?? $setup["idmap"][${lit(k)}] ?? null)`))
      .join(', ') + ']'

    lines.push(`
        // ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}`)

    if ('create' === step.o) {
      const data = '$create' + suffix
      lines.push(`        ${data} = Helpers::to_map(Vs::getprop(Vs::getpath($setup["data"], "new.${entity.name}"), ${lit(step.i?.ref ?? entity.name + '_ref01')})) ?? [];`)
      for (const [k, v] of Object.entries(step.m || {})) {
        if (!k.endsWith('$')) lines.push(`        ${data}[${lit(k)}] = $setup["idmap"][${lit(v)}] ?? null;`)
      }
      for (const file of files) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`        ${data}[${phpStr(key)}] = ${source(file)};`)
        if ('' !== (file.action ?? '')) lines.push(`        ${data}['$action'] = ${lit(file.action)};`)
      }
      lines.push(`        $record = Helpers::to_map($client->${accessor}(null)->create(${data}, null)->data_get()) ?? [];
        $this->assertNotNull(${recid} ?? null);
        $own[] = $record["id"] ?? null;
        $moved += ${files.length};`)
      continue
    }

    if ('remove' === step.o) {
      lines.push(`        $at(${match})->remove(${match}, null);`)
      continue
    }

    for (const file of files) {
      const got = '$got' + suffix
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`        $at(${match})->${handle(file)}->put(${source(file)});`)
      }
      else if ('put' === file.dir && 'text' === file.content) {
        lines.push(`        if (!empty($setup["live"])) {
            $at(${match})->${step.o}(array_merge(${match}, [${select(file)}'$body' => ${source(file)}]), null);
        }`)
      }
      else if ('put' === file.dir) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`        $at(${match})->${step.o}(array_merge(${match}, [${select(file)}${phpStr(key)} => ${source(file)}]), null);`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`        if (empty($setup["live"])) {
            $seed(${true === file.first ? '[]' : match}, ${lit(file.action ?? '')});
        }`)
        }
        lines.push(`        ${got} = $at(${match})->${handle(file)}->bytes();`)
        lines.push(null == file.size ? `        $this->assertGreaterThan(0, strlen(${got}));` :
          `        $this->assertSame(${content(file)}, ${got});
        $this->assertSame(${lit(fileContentDigest(file.content, file.size, file.seed))}, hash("sha256", ${got}));`)
      }
      else {
        lines.push(`        if (!empty($setup["live"])) {
            ${got} = Helpers::to_map($at(${match})->load(array_merge(${match}, [${select(file)}]), null)->data_get())['$body'] ?? null;
            ${null == file.size ? `$this->assertTrue(is_string(${got}) && '' !== ${got});` :
          `$this->assertSame(${content(file)}, ${got});
            $this->assertSame(${lit(fileContentDigest(file.content, file.size, file.seed))}, hash("sha256", (string)${got}));`}
        }`)
      }
      // The mock keeps no text body: a text step runs live only.
      lines.push('text' === file.content ? `        if (!empty($setup["live"])) {
            $moved++;
        } else {
            $offline++;
        }` : '        $moved++;')
    }
  }

  return `
    public function test_file(): void
    {
        $setup = ${entity.name}_basic_setup(null);
        $_live = !empty($setup["live"]);
        foreach ([${ops.map((o) => lit(o)).join(', ')}] as $_op) {
            [$_shouldSkip, $_reason] = Runner::is_control_skipped("entityOp", "${entity.name}." . $_op, $_live ? "live" : "unit");
            if ($_shouldSkip) {
                $this->markTestSkipped($_reason ?? "skipped via sdk-test-control.json");
                return;
            }
        }
${writes ? `        if ($_live && getenv(${lit(LIVE_GETONLY_ENV)}) === "TRUE") {
            $this->markTestSkipped("GET-only live run: the ${flow.name} flow writes");
            return;
        }
` : ''}        $client = $setup["client"];
        $record = [];
        $own = [];
        $moved = 0;
        $offline = 0;

        // Each step addresses its record afresh: a read of text replaces an entity's data.
        $at = function (array $match) use ($client, &$record) {
            $ent = $client->${accessor}(null);
            $ent->data_set(array_merge($record, $match));
            $ent->match_set($match);
            return $ent;
        };

        // Offline, a read of content the flow did not write reads what the mock is seeded
        // with: under the record it names, or the first by key, and under each the flow made.
        $seed = function (array $match, string $slot) use ($client, $setup, &$own): void {
            $keys = array_map('strval', array_keys(Helpers::to_map(
                Vs::getpath($setup["data"], "existing.${entity.name}")) ?? []));
            sort($keys, SORT_STRING);
            $held = [];
            foreach ([$match["id"] ?? $keys[0] ?? null, ...$own] as $id) {
                if (null !== $id) {
                    $held[(string)$id] = ["" === $slot ? '$body' : $slot => Runner::file_content("bytes", 64, 0)];
                }
            }
            foreach ($client->features as $mock) {
                if ("test" === $mock->get_name()) {
                    $mock->seedSlots([${lit(entity.name)} => $held]);
                }
            }
        };
${lines.join('\n')}

${leftWrites(flow).map((text) => `        fwrite(STDOUT, ${lit('file: ' + flow.name + ' ' + text)} . "\\n");\n`).join('')}        fwrite(STDOUT, "file: ${flow.name} moved {$moved} transfer(s), {$offline} left to a live run\\n");
    }
`
}


const generateCreate: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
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

  Content(`        // CREATE
`)
  if (needsEnt) {
    Content(`        $${entvar} = $client->${accessor}(null);
`)
  }

  if (hasDatvar) {
    Content(`        $${datavar} = Helpers::to_map(Vs::getprop(
            Vs::getpath($setup["data"], "new.${entity.name}"), ${lit(ref)}));
`)
  } else {
    Content(`        $${datavar} = Helpers::to_map(Vs::getprop(
            Vs::getpath($setup["data"], "new.${entity.name}"), ${lit(ref)}));
`)
  }

  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`        $${datavar}[${lit(key)}] = $setup["idmap"][${lit(val)}];
`)
  }

  Content(`
        $${datavar}_result = $${entvar}->create($${datavar}, null);
        $${datavar} = Helpers::to_map(is_object($${datavar}_result) && method_exists($${datavar}_result, 'data_get') ? $${datavar}_result->data_get() : $${datavar}_result);
        $this->assertNotNull($${datavar});
`)
  if (null != ctx.entity.id) {
    Content(`        $this->assertNotNull($${datavar}[${rid(ctx.entity)}]);
`)
  }
}


const generateList: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
  const hasDataId = null != entityDataIdField(entity)
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const matchvar = step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? ''))
  const listvar = step.i.listvar ?? (ref + '_list' + (step.i.suffix ?? ''))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`        // LIST
`)
  if (needsEnt) {
    Content(`        $${entvar} = $client->${accessor}(null);
`)
  }

  const matchEntries = getMatchEntries(step)
  if (matchEntries.length === 0) {
    Content(`        $${matchvar} = [];
`)
  } else {
    Content(`        $${matchvar} = [
`)
    // *_ENTID may not give a binding the live route does not take.
    const unrouted = liveUnrouted(entity, step, flow).map(([name]) => name)
    for (const [key, val] of matchEntries) {
      Content(`            ${lit(key)} => $setup["idmap"][${lit(val)}]${unrouted.includes(key) ? ' ?? null' : ''},
`)
    }
    Content(`        ];
`)
  }
  Content(liveFill(entity, step, matchvar, flow))

  Content(`
        $${listvar}_result = $${entvar}->list($${matchvar}, null);
        $this->assertIsArray($${listvar}_result);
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
        $found_item = sdk_select(
            Runner::entity_list_to_data($${listvar}_result),
            [${rid(entity)} => $${refDataVar}[${rid(entity)}]]);
        $this->assertNotEmpty($found_item);
`)
      } else if ('ItemNotExists' === validator.apply && hasRefData && hasDataId) {
        const refDataVar = validRef + '_data'
        Content(`
        $not_found_item = sdk_select(
            Runner::entity_list_to_data($${listvar}_result),
            [${rid(entity)} => $${refDataVar}[${rid(entity)}]]);
        $this->assertEmpty($not_found_item);
`)
      }
    }
  }
}


const generateUpdate: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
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

  Content(`        // ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`        $${entvar} = $client->${accessor}(null);
`)
  }
  Content(`        $${datavar}_up = [
`)
  if (hasEntIdU) {
    Content(`            "id" => $${srcdatavar}[${rid(entity)}],
`)
  }

  if (step.d) {
    const dataEntries = Object.entries(step.d).filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    for (const [key] of dataEntries) {
      Content(`            ${lit(key)} => $setup["idmap"][${lit(key)}],
`)
    }
  }

  Content(`        ];
`)
  Content(parentMatch(step, `${datavar}_up`, entity, hasEntIdU ? srcdatavar : undefined))

  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        const fieldname = step.i.textfield
        const fieldvalue = spec.def?.mark ?? `Mark01-${ref}`
        Content(`
        $${markdefvar}_name = ${lit(fieldname)};
        $${markdefvar}_value = "${fieldvalue}_" . $setup["now"];
        $${datavar}_up[$${markdefvar}_name] = $${markdefvar}_value;
`)
      }
    }
  }

  Content(`
        $${resdatavar}_result = $${entvar}->${step.o}($${datavar}_up, null);
        $${resdatavar} = Helpers::to_map(is_object($${resdatavar}_result) && method_exists($${resdatavar}_result, 'data_get') ? $${resdatavar}_result->data_get() : $${resdatavar}_result);
        $this->assertNotNull($${resdatavar});
`)
  if (hasEntIdU) {
    Content(sameId(liveRepeatsId(entity), `$${resdatavar}[${rid(entity)}] ?? null`, `$${datavar}_up["id"]`))
  }

  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        Content(`        $this->assertEquals($${resdatavar}[$${markdefvar}_name], $${markdefvar}_value);
`)
      }
    }
  }
}


const generateLoad: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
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

  Content(`        // LOAD
`)
  if (!hasEntVar) {
    Content(`        $${entvar} = $client->${accessor}(null);
`)
  }
  if (!hasSrcData && (hasEntId || flowLoadReadsRecord(entity, step))) {
    Content(`        $${srcdatavar}_raw = Vs::items(Helpers::to_map(
            Vs::getpath($setup["data"], "existing.${entity.name}")));
        $${srcdatavar} = null;
        if (count($${srcdatavar}_raw) > 0) {
            $${srcdatavar} = Helpers::to_map($${srcdatavar}_raw[0][1]);
        }
`)
  }
  if (hasEntId) {
    Content(`        $${matchvar} = [
            "id" => $${srcdatavar}[${rid(entity)}],
        ];
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}        $${datavar}_loaded = $${entvar}->load($${matchvar}, null);
        $${datavar}_load_result = Helpers::to_map(is_object($${datavar}_loaded) && method_exists($${datavar}_loaded, 'data_get') ? $${datavar}_loaded->data_get() : $${datavar}_loaded);
        $this->assertNotNull($${datavar}_load_result);
${sameId(liveLoadComparesId(entity, flow), `$${datavar}_load_result[${rid(entity)}] ?? null`, `$${srcdatavar}[${rid(entity)}]`)}`)
  }
  else {
    Content(`        $${matchvar} = [];
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}        $${datavar}_loaded = $${entvar}->load($${matchvar}, null);
        $this->assertNotNull($${datavar}_loaded);
`)
  }
}


const generateRemove: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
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

  Content(`        // REMOVE
`)
  if (needsEnt) {
    Content(`        $${entvar} = $client->${accessor}(null);
`)
  }
  // Always match the prior-created entity by id to avoid mock-order flakes.
  Content(`        $${matchvar} = [
            "id" => $${srcdatavar}[${rid(entity)}],
        ];
${parentMatch(step, matchvar, entity, srcdatavar)}`)
  const checked = flowRemoveChecked(entity, step)
  if (checked) {
    Content(`        if (empty($setup["live"])) {
            $this->assertSame($${srcdatavar}[${rid(entity)}], Helpers::to_map($${entvar}->load($${matchvar}, null)->data_get())[${rid(entity)}] ?? null);
        }
`)
  }
  Content(`        $${entvar}->remove($${matchvar}, null);
`)
  if (checked) {
    Content(`        if (empty($setup["live"])) {
            $${matchvar}_gone = false;
            try {
                $${entvar}->load($${matchvar}, null);
            } catch (\\Throwable $err) {
                $${matchvar}_gone = method_exists($err, 'notFound') && $err->notFound();
            }
            $this->assertTrue($${matchvar}_gone, "the removed record must not load");
        }
`)
  }
}



// The record field the entity's identity is read from, as a PHP string.
function rid(entity: any): string {
  return lit(entityRecordIdField(entity))
}


const LIVE_PACE = `        if (!empty($setup["live"])) {
            Runner::live_pace();
        }
`


// A result's identity matches the one asked for, live only as the live
// entity harness compares it.
function sameId(compares: boolean, result: string, expected: string): string {
  const check = `$this->assertTrue(Runner::live_same_id(${result}, ${expected}));`
  return !compares ? `        if (empty($setup["live"])) {
            ${check}
        }
` : `        ${check}
`
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  const field = entityRecordIdField(entity)
  const name = lit(entity.name)
  return 'id' === field ? '' : `
    foreach (($entity_data["existing"][${name}] ?? []) as $rec_key => $rec) {
        if (is_array($rec) && isset($rec["id"])) {
            $entity_data["existing"][${name}][$rec_key][${lit(field)}] = $rec["id"];
        }
    }
`
}


// A child's route names its parents, and an entity no earlier step has
// filled knows none of them, so the call itself gives each parent id. A live
// ENTID may key a parent by its field name, the fixture by its own name.
// A live step sends each example its route requires and the step leaves unbound.
function liveFill(entity: any, step: any, matchvar: string, flow: any): string {
  const fills = liveStepExamples(entity, step, flow)
  const omit = liveUnrouted(entity, step, flow)
  return 0 === fills.length + omit.length ? '' : `        if (!empty($setup["live"])) {
${fills.map(([k, ex]) => `            $${matchvar}[${lit(k)}] = ${formatPhpValue(ex)};\n`).join('')}${liveOmit(omit, matchvar, '            ')}        }
`
}


// A binding the live route does not take is sent only as *_ENTID gives it.
function liveOmit(omit: [string, string][], matchvar: string, indent: string): string {
  return omit.map(([name, key]) =>
    `${indent}if (!empty($setup["synthetic_only"]) || null === ($setup["idmap"][${lit(key)}] ?? null)) {
${indent}    unset($${matchvar}[${lit(name)}]);
${indent}}
`).join('')
}


function parentMatch(step: any, matchvar: string, entity?: any, srcdatavar?: string): string {
  const own = null == srcdatavar ? [] : flowOwnIdParams(entity, step)
  return Object.entries(step.m || {})
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    .map(([key, val]: any) => own.includes(key) ?
      `        $${matchvar}[${lit(key)}] = $${srcdatavar}[${lit(key)}] ?? $${srcdatavar}[${rid(entity)}];
` : `        $${matchvar}[${lit(key)}] = $setup["idmap"][${lit(key)}] ?? $setup["idmap"][${lit(val)}] ?? null;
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
    return parentMatch(step, matchvar) + (0 === own.length ? '' : `        if (empty($setup["live"])) {
${own.map((arg) => `            if (is_scalar($${srcdatavar}[${lit(arg.field)}] ?? null)) {
                $${matchvar}[${lit(arg.name)}] = $${srcdatavar}[${lit(arg.field)}];
            }
`).join('')}        }
`)
  }
  return route.args.map((arg) => {
    const bound = arg.idmap.map((key) => `$setup["idmap"][${lit(key)}]`).join(' ?? ') + ' ?? null'
    const own = `$${srcdatavar}[${lit(arg.field)}]`
    return `        $${matchvar}[${lit(arg.name)}] = ${null == arg.field ? bound :
      `is_scalar(${own} ?? null) ? ${own} : (${bound})`};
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


// A feature whose PreSpec hook throws, counting the PreUnexpected calls it sees.
function failHookClass(model: Model, entity: ModelEntity): string {
  const Name = model.const.Name
  return `
class ${entity.Name}EntityTestFailHook extends ${Name}BaseFeature
{
    public int $unexpected = 0;

    public function __construct()
    {
        parent::__construct();
        $this->name = 'failhook';
    }

    public function init(${Name}Context $ctx, array $options): void
    {
    }

    public function PreSpec(${Name}Context $ctx): void
    {
        throw new \\RuntimeException('${entity.name} hook failed');
    }

    public function PreUnexpected(${Name}Context $ctx): void
    {
        $this->unexpected++;
    }
}
`
}


// A failed operation raises from a stream as it does from the operation: a
// transport failure, and a hook that rejects the call. A throwing hook fires
// PreUnexpected, and under throw false the call returns null. The caller's
// ctrl stays its own.
function failureTests(model: Model, entity: ModelEntity, accessor: string): string {
  const Name = model.const.Name
  return `
    public function test_stream_error(): void
    {
        $offline = ["net" => ["offline" => true]];
        $streamerr = null;
        try {
            iterator_to_array(${Name}SDK::test($offline, null)->${accessor}(null)
                ->stream("list", null, null), false);
        } catch (\\Throwable $e) {
            $streamerr = $e;
        }
        $this->assertNotNull($streamerr, 'the stream should raise the transport failure');
        $this->assertStringContainsString('offline', $streamerr->getMessage());

        iterator_to_array(${Name}SDK::test($offline, null)->${accessor}(null)
            ->stream("list", null, ["ctrl" => ["throw" => false]]), false);

        $cfg = ${Name}Config::shared_config();
        if (isset($cfg["feature"]["rbac"])) {
            $denied = ${Name}SDK::test(null, Runner::atPath(["feature" => ["rbac" => ["active" => true,
                "rules" => ["${entity.name}.list" => "nobody"]]]]));
            $denyerr = null;
            try {
                iterator_to_array($denied->${accessor}(null)->stream("list", null, null), false);
            } catch (\\Throwable $e) {
                $denyerr = $e;
            }
            $this->assertSame('rbac_denied', $denyerr->sdk_code ?? null);
        }
    }

    public function test_stream_ctrl(): void
    {
        $ctrl = ["explain" => []];
        iterator_to_array(${Name}SDK::test(null, null)->${accessor}(null)
            ->stream("list", null, ["ctrl" => $ctrl]), false);
        $this->assertSame(["explain"], array_keys($ctrl));
    }

    public function test_unexpected(): void
    {
        $hook = new ${entity.Name}EntityTestFailHook();
        $client = Runner::extendedClient(["feature" => ["test" => ["active" => true]], "extend" => [$hook]]);

        $err = null;
        try {
            $client->${accessor}(null)->list(null, null);
        } catch (\\Throwable $e) {
            $err = $e;
        }
        $this->assertNotNull($err, 'the throwing hook should fail the operation');
        $this->assertStringContainsString('hook failed', $err->getMessage());
        $this->assertGreaterThan(0, $hook->unexpected, 'PreUnexpected did not fire');

        $fired = $hook->unexpected;
        $this->assertNull($client->${accessor}(null)->list(null, ["throw" => false]));
        $this->assertGreaterThan($fired, $hook->unexpected, 'PreUnexpected did not fire');
    }

    public function test_cost_commits_a_throwing_transport(): void
    {
        $cfg = ${Name}Config::shared_config();
        if (!isset($cfg["feature"]["cost"])) {
            $this->markTestSkipped('feature not present in this SDK: cost');
        }
        // Test mode with the mock transport off, so the caller's fetcher answers.
        $client = new ${Name}SDK(Runner::atPath([
            "test" => ["active" => true],
            "feature" => ["test" => ["active" => false], "retry" => ["active" => false],
                "cost" => ["active" => true, "unit" => 1]],
            "utility" => ["fetcher" => function ($ctx, $url, $fetchdef) {
                throw new \\RuntimeException('${entity.name} transport failed');
            }],
        ]));

        $err = null;
        try {
            $client->${accessor}(null)->list(null, null);
        } catch (\\Throwable $e) {
            $err = $e;
        }
        $this->assertInstanceOf(${Name}Error::class, $err);
        $this->assertStringContainsString('transport failed', $err->getMessage());

        $client->${accessor}(null)->list(null, ["throw" => false]);
        $this->assertSame(2, $client->_cost["total"]["calls"]);
        $this->assertSame(2, $client->_cost["total"]["attempts"]);
    }
`
}


// A create's path parameters are given on the entity, in the data or by the client's
// params option; in the data alone where the rest of the call names another route's. A
// parameter may have a secret's name, so the URL is read with cleaning off.
function routeTest(model: Model, entity: ModelEntity, accessor: string): string {
  const params = routeParams((entity.op as any)?.create)
  if (0 === params.length) {
    return ''
  }
  const { rest, rivals } = routeCall((entity.op as any)?.create)
  const literal = (args: { name: string, value: string | number }[]) =>
    '[' + args.map((p) => lit(p.name) + ' => ' + formatPhpValue(p.value)).join(', ') + ']'
  const open = 0 === rivals.length
  const alone = `create-route: ${entity.name}.create takes its route parameters from the data alone, ` +
    `as another route takes ${rivals.join(' and ')}`
  return `
    public function test_create_route(): void
    {
        $given = ${literal(params)};
        $rest = ${literal(rest)};
        // explain is copied into the call, so the record is read off its context.
        $watcher = new class () extends ${model.const.Name}BaseFeature {
            public ?${model.const.Name}Context $last = null;

            public function __construct()
            {
                parent::__construct();
                $this->name = 'watcher';
            }

            public function PrePoint(${model.const.Name}Context $ctx): void
            {
                $this->last = $ctx;
            }
        };
        $opts = ["feature" => ["test" => ["active" => true]], "extend" => [$watcher], "clean" => ["active" => false]];
        $client = Runner::extendedClient($opts);
${open ? `        $dflt = Runner::extendedClient(array_merge($opts, ["params" => $given]));` :
      `        fwrite(STDOUT, ${lit(alone)} . "\\n");`}
        foreach ([[$client->${accessor}(null), $given + $rest]${
      open ? `, [$client->${accessor}($given), $rest],\n            [$dflt->${accessor}(null), $rest]` : ''}] as [$ent, $data]) {
            $this->assertSame($ent, $ent->create($data, ["explain" => ["on" => true]]));
            $url = (string) ($watcher->last?->ctrl->explain["fetchdef"]["url"] ?? "");
            foreach ($given as $val) {
                $this->assertStringContainsString((string) $val, $url);
            }
        }
    }
${directRouteTest(model, entity)}`
}


// A direct() call of the create's route, written as the API names its
// placeholders, takes them from the params option under the model's names.
function directRouteTest(model: Model, entity: ModelEntity): string {
  const path = routeDirectPath(model, (entity.op as any)?.create)
  if ('' === path) {
    return ''
  }
  const given = '[' + routeParams((entity.op as any)?.create)
    .map((p) => lit(p.name) + ' => ' + formatPhpValue(p.value)).join(', ') + ']'
  return `
    public function test_direct_route(): void
    {
        $given = ${given};
        $fetchdef = ${model.const.Name}SDK::test(null, Runner::atPath(["params" => $given]))
            ->prepare(["path" => ${formatPhpValue(path)}, "method" => "GET"]);
        foreach ($given as $val) {
            $this->assertStringContainsString((string) $val, $fetchdef["url"]);
        }
    }
`
}


// An invalid request fails with validate's own error, before it is sent.
function validateTest(model: Model, entity: ModelEntity, accessor: string): string {
  const bad = invalidRequest(entity)
  if (null == bad) {
    return ''
  }
  const Name = model.const.Name
  const args = Object.entries(bad.args)
    .map(([k, v]) => lit(k) + ' => ' + formatPhpValue(v)).join(', ')
  return `
    public function test_validate(): void
    {
        $cfg = ${Name}Config::shared_config();
        if (!isset($cfg["feature"]["validate"])) {
            $this->markTestSkipped('feature not present in this SDK: validate');
        }
        $client = ${Name}SDK::test(null, Runner::atPath(["feature" => ["validate" => ["active" => true]]]));
        $err = null;
        try {
            $client->${accessor}(null)->${bad.op}([${args}], null);
        } catch (\\Throwable $e) {
            $err = $e;
        }
        $this->assertSame('validate_failed', $err->sdk_code ?? null);
    }
`
}


// A list with no arguments sends an empty match, which php writes as [] and
// struct reads as a list: validate must still check it as a map.
function validateBareListTest(model: Model, entity: ModelEntity, accessor: string): string {
  const list: any = entity.op && entity.op.list
  if (null == list || false === list.active) {
    return ''
  }
  const { items } = opRequestShape(entity, 'list')
  if (items.some((it: any) => !it.optional) || !opReachable(list, [])) {
    return ''
  }
  const Name = model.const.Name
  return `
    public function test_validate_bare_list(): void
    {
        $cfg = ${Name}Config::shared_config();
        if (!isset($cfg["feature"]["validate"])) {
            $this->markTestSkipped('feature not present in this SDK: validate');
        }
        $client = ${Name}SDK::test(null, Runner::atPath(["feature" => ["validate" => ["active" => true]]]));
        $this->assertIsArray($client->${accessor}(null)->list(null, null));
    }
`
}

// A list response is checked record by record, not entity by entity.
function validateListTest(model: Model, entity: ModelEntity, accessor: string): string {
  const seeds = validateSeeds(entity)
  if (null == seeds) {
    return ''
  }
  const Name = model.const.Name
  const seed = (rec: Record<string, any>) =>
    "['entity' => [" + formatPhpValue(entity.name) + " => ['v1' => [" +
    Object.entries(rec).map(([k, v]) => formatPhpValue(k) + ' => ' + formatPhpValue(v)).join(', ') +
    ']]]]'
  return `
    public function test_validate_list_response(): void
    {
        $cfg = ${Name}Config::shared_config();
        if (!isset($cfg["feature"]["validate"])) {
            $this->markTestSkipped('feature not present in this SDK: validate');
        }
        $opts = Runner::atPath(["feature" => ["validate" => ["active" => true, "request" => false, "response" => true]]]);
        $listed = ${Name}SDK::test(${seed(seeds.valid)}, $opts)->${accessor}(null)->list(null, null);
        $this->assertSame(['v1'], array_map(fn($ent) => $ent->data_get()['id'] ?? null, $listed));
${null == seeds.invalid ? '' : `        $err = null;
        try {
            ${Name}SDK::test(${seed(seeds.invalid)}, $opts)->${accessor}(null)->list(null, null);
        } catch (\\Throwable $e) {
            $err = $e;
        }
        $this->assertSame('validate_failed', $err->sdk_code ?? null);
`}    }
`
}


export {
  TestEntity
}
