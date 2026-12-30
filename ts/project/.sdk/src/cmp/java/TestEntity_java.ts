import { flowSteps, leftWrites, opReachable, invalidRequest, flowLoadRoute, flowLoadReadsRecord, fact, fileContentDigest, hasLiveScenarios, entityClassName, entityCollection, routeCall, routeParams, routeDirectPath } from '@voxgig/sdkgen'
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
  isAuthActive,
  entityRecordIdField,
  liveFlowNeeds, liveStrict, liveStrictNote,
  liveGates, liveExcludedLines, liveExcludedSummary, LIVE_GETONLY_ENV,
  liveRouteExamples, liveStepExamples,
  liveEntity, liveIdentity, liveRepeatsId, liveLoadComparesId, liveUnrouted,
} from '@voxgig/sdkgen'


import { javaAccessor } from './Language_java'


// Convert snake_case to camelCase for Java variable names.
function javaVar(name: string): string {
  return name.replace(/_([a-z0-9])/g, (_: any, c: string) => c.toUpperCase())
}


// GenCtx mirrors the shared shape (see TestEntity_ts.ts) plus the
// javapackage slot used for the generated package statement.
type GenCtx = {
  model: Model
  entity: ModelEntity
  javapackage: string
  flow: ModelEntityFlow
  PROJUPPER: string
  accessor: string
}

type OpGen = (ctx: GenCtx, step: ModelEntityFlowStep, index: number) => void


// The live prologue of a flow built from offline fixtures: blocked without
// the ids it binds, a create-less load reading the first listed record, and
// a lenient run observing its checks rather than failing on them.
function liveFlowGate(entity: any, needs: any, identity: any, entidEnv: string, accessor: string,
  SDK: string, strict: boolean, hasSteps: boolean): string {
  let out = ''
  for (const [k, ex] of needs.examples || []) {
    out += `    if (setup.live && (setup.syntheticOnly || setup.idmap.get(${JSON.stringify(k)}) == null)) {
      setup.idmap.put(${JSON.stringify(k)}, ${javaIdLit(ex)});
    }
`
  }
  if (0 < needs.keys.length) {
    out += `    if (setup.live) {
      for (String liveKey : new String[] { ${needs.keys.map((k: string) => JSON.stringify(k)).join(', ')} }) {
        if (setup.syntheticOnly || setup.idmap.get(liveKey) == null) {
          RunnerSupport.liveMiss(LIVE_STRICT, "Live entity test blocked: needs " + liveKey + " via ${entidEnv}");
        }
      }
    }
`
  }
  if (null != needs.blocked) {
    out += `    if (setup.live) {
      RunnerSupport.liveMiss(LIVE_STRICT, "Live entity test blocked: " + ${JSON.stringify(needs.blocked)});
    }
`
  }
  if (!hasSteps) {
    return out
  }
  out += `    ${SDK} client = setup.client;\n`
  if (null != needs.record) {
    const id = `setup.idmap.get(${JSON.stringify(needs.record)})`
    out += `    if (setup.live) {
      RunnerSupport.liveExisting(setup.data, LIVE_STRICT, ${JSON.stringify(entity.name)},
          ${JSON.stringify(identity.field)}, ${id}, () -> {
        Map<String, Object> record = new LinkedHashMap<>();
        record.put("id", ${id});
        return List.of(record);
      });
    }
`
  }
  if (null != needs.discover) {
    const match = Object.entries(needs.discover)
      .map(([k, v]: any) => `match.put(${JSON.stringify(k)}, setup.idmap.get(${JSON.stringify(v)}));`)
      .concat(liveRouteExamples(entity, 'list', Object.keys(needs.discover))
        .map(([k, ex]) => `match.put(${JSON.stringify(k)}, ${javaLit(ex)});`))
      .concat((needs.unrouted || []).map(([name, key]: [string, string]) =>
        `if (${unsupplied(key)}) match.remove(${JSON.stringify(name)});`)).join(' ')
    out += `    if (setup.live) {
      Object liveId = setup.syntheticOnly ? null : setup.idmap.get(${JSON.stringify(identity.key)});
${undefined === identity.ex ? '' : `      if (liveId == null) {
        liveId = ${javaIdLit(identity.ex)};
      }
`}      RunnerSupport.livePace();
      RunnerSupport.liveExisting(setup.data, LIVE_STRICT, ${JSON.stringify(entity.name)},
          ${JSON.stringify(identity.field)}, liveId, () -> {
        Map<String, Object> match = new LinkedHashMap<>();${match ? ' ' + match : ''}
        return client.${accessor}(null).list(match, null);
      });
    }
`
  }
  if (!strict) {
    out += '    try {\n'
  }
  return out + '\n'
}


const TestEntity = cmp(function TestEntity(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)
  const javapackage: string = props.javapackage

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
  const setupflow: ModelEntityFlow = dobasic ? basicflow as ModelEntityFlow : fileflow

  const ENVVAR = fact(model.main[KIT], 'env')
  const PROJUPPER = ENVVAR.prefix
  const entidEnvVar = ENVVAR.entid[entity.name]

  const SDK = model.const.Name + 'SDK'
  const accessor = javaAccessor(entity.name)

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret


  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: MakeOptions throws rather than
  // request a URL with a literal `{account_id}` in it. Taken from the
  // environment, the same way the apikey is.
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `    envm.put("${ENVVAR.server[v.name]}", ${JSON.stringify(v.dflt)});\n`).join('')
  const serverLiveField = 0 === svars.length ? '' :
    `      Map<String, Object> serveropt = new LinkedHashMap<>();\n` +
    svars.map((v: any) =>
      `      serveropt.put("${v.name}", env.get("${ENVVAR.server[v.name]}"));\n`).join('') +
    `      Map<String, Object> serverwrap = new LinkedHashMap<>();\n` +
    `      serverwrap.put("variable", serveropt);\n` +
    `      liveOpts.put("server", serverwrap);\n`

  const idnames = [...new Set([...buildIdNames(entity, setupflow),
    ...(dofile ? buildIdNames(entity, fileflow) : [])])]

  // Get all update data entries for alias generation
  const allSteps = Object.values(flowSteps(setupflow)) as any[]
  const updateData = Object.entries(Object.assign({}, ...allSteps
    .filter((s: any) => 'update' === s.o || 'patch' === s.o).map((s: any) => s.d || {})))
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  const aliases = updateData.map(([k, v]: any) => [k, v])

  const genCtx: GenCtx = { model, entity, javapackage, flow: setupflow, PROJUPPER, accessor }

  const strict = liveStrict(model, target.name)

  const stepOps = Array.from(new Set(
    (allSteps as any[]).map((s: any) => s.o).filter(Boolean)))

  File({ name: entity.Name + 'EntityTest.' + target.ext }, () => {

    Content(`package ${javapackage}.sdktest;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;

import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.Test;

import ${javapackage}.core.Config;
import ${javapackage}.core.Context;
import ${javapackage}.core.Helpers;
import ${javapackage}.core.SdkEntity;
import ${javapackage}.core.SdkError;
import ${javapackage}.core.${SDK};
import ${javapackage}.feature.BaseFeature;
import ${javapackage}.utility.Json;
import ${javapackage}.utility.struct.Struct;

@SuppressWarnings({"unchecked", "unused"})
public class ${entity.Name}EntityTest {

${liveStrictNote(strict, '//', '  ')}
  static final boolean LIVE_STRICT = ${strict};

  @Test
  public void instance() {
    ${SDK} testsdk = ${SDK}.testSDK();
    SdkEntity ent = testsdk.${accessor}(null);
    assertNotNull(ent, "expected non-null ${entity.name} entity");
  }
${dofile ? fileFlowTest(model, entity, fileflow, javapackage, accessor, SDK, ENVVAR) : ''}`)

    if (dobasic) {
    Content(`
  @Test
  public void basic() {
    RunnerSupport.EntityTestSetup setup = ${accessor}BasicSetup(null);
    // Per-op sdk-test-control.json skip — basic test exercises a flow
    // with multiple ops; skipping any op skips the whole flow.
    String mode = setup.live ? "live" : "unit";
    for (String op : new String[] { ${stepOps.map(o => `"${o}"`).join(', ')} }) {
      String reason = RunnerSupport.skipReason("entityOp", "${entity.name}." + op, mode);
      Assumptions.assumeTrue(reason == null,
          reason == null || "".equals(reason)
              ? "skipped via sdk-test-control.json" : reason);
    }
`)

    const flowBody = (flow: any) => {
      const steps = flowSteps(flow) as any[]
      Content(liveFlowGate(entity, liveFlowNeeds(entity, flow), liveIdentity(entity, flow), entidEnvVar,
        accessor, SDK, strict, steps.length > 0))

      // Check if the flow has a create step; if not, bootstrap entity data
      const flowHasCreate = steps.some((s: any) => s.o === 'create')
      if (!flowHasCreate) {
        const preambleRef = entity.name + '_ref01'
        const preambleVar = javaVar(preambleRef)
        Content(`    // Bootstrap entity data from existing test data (no create step in flow).
    List<List<Object>> ${preambleVar}DataRaw = Struct.items(Helpers.toMapAny(
        Struct.getpath(setup.data, "existing.${entity.name}")));
    Map<String, Object> ${preambleVar}Data = ${preambleVar}DataRaw.isEmpty()
        ? null : Helpers.toMapAny(${preambleVar}DataRaw.get(0).get(1));

`)
      }

      // Model-driven step iteration
      each(steps, (step: any, index: any) => {
        const opgen: OpGen = GENERATE_OP[step.o]
        if (opgen) {
          Content(LIVE_PACE)
          opgen({ ...genCtx, flow }, step, index)
          Content('\n')
        }
      })

      Content(strict || 0 === steps.length ? '' : `    }
    catch (Throwable err) {
      RunnerSupport.liveObserve(err, setup.live, LIVE_STRICT);
    }
`)
    }

    for (const { getOnly, plan, runs } of liveGates(entity, basicflow as ModelEntityFlow)) {
      Content(`    if (setup.live${getOnly ? ` && "TRUE".equals(System.getenv(${javaLit(LIVE_GETONLY_ENV)}))` : ''}) {
${liveExcludedLines(plan).map((line) => '      System.out.println(' + javaLit(line) + ');\n').join('')}`)
      if (!runs) {
        Content(`      Assumptions.abort(${javaLit(liveExcludedSummary(plan))});
      return;
    }

`)
      }
      else {
        flowBody(plan.flow)
        Content(`      return;
    }

`)
      }
    }

    flowBody(basicflow as ModelEntityFlow)

    Content(`  }

`)
    }

    // The stream test lists with no match, so a bare call must reach a route.
    const flowHasList = dobasic && allSteps.some((s: any) => s.o === 'list') &&
      opReachable((entity.op as any)?.list, [])
    if (flowHasList) {
      Content(`  @Test
  public void stream() {
    Map<String, Object> streamingActive = new LinkedHashMap<>();
    Map<String, Object> streamingOpts = new LinkedHashMap<>();
    streamingOpts.put("active", true);
    Map<String, Object> featureOpts = new LinkedHashMap<>();
    featureOpts.put("streaming", streamingOpts);
    streamingActive.put("feature", featureOpts);

    RunnerSupport.EntityTestSetup setup =
        ${accessor}BasicSetup(hasFeature("streaming") ? streamingActive : null);
    Assumptions.assumeFalse(setup.live,
        "stream test streams the seeded fixture data (unit mode only)");

    SdkEntity ent = setup.client.${accessor}(null);
    Map<String, Object> match = new LinkedHashMap<>();

    // Materialised list result for the same op.
    Object listedResult = ent.list(match, null);
    List<Object> listed = listedResult instanceof List
        ? (List<Object>) listedResult : new ArrayList<>();

    // stream("list") yields items via the streaming feature's iterator.
    List<Object> streamed = ent.stream("list", match, null)
        .collect(Collectors.toList());
    assertTrue(streamed.size() > 0, "expected stream to yield items");
    assertEquals(listed.size(), streamed.size(),
        "expected stream to yield the same item count as list");

    // Fallback: with streaming inactive, stream still yields the
    // materialised items.
    RunnerSupport.EntityTestSetup setup2 = ${accessor}BasicSetup(null);
    SdkEntity ent2 = setup2.client.${accessor}(null);
    List<Object> streamed2 = ent2.stream("list", match, null)
        .collect(Collectors.toList());
    assertEquals(listed.size(), streamed2.size(),
        "expected fallback stream to yield the materialised items");
  }

`)
    }

    const hasList = opReachable((entity.op as any)?.list, [])
    if (dobasic) {
      Content(failureTests(SDK, props.entity, accessor, hasList))
    }
    Content(routeTest(SDK, entity, accessor))
    Content(directRouteTest(SDK, model, entity))

    // Generate setup function
    Content(`  static RunnerSupport.EntityTestSetup ${accessor}BasicSetup(Map<String, Object> extra) {
    RunnerSupport.loadEnvLocal();
    // Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
    if (null == extra) {
      extra = Struct.jm("feature", Struct.jm(
          "rbac", Struct.jm("permissions", Struct.jt("*")), "validate", Struct.jm("active", false)));
    }

    Map<String, Object> entityData;
    try {
      String entityDataSource = Files.readString(Path.of(
          "${ctx$.stdrep.SDKREL}", ".sdk", "test", "entity", "${entity.name}", "${entity.Name}TestData.json"));
      entityData = Helpers.toMapAny(Json.parse(entityDataSource));
    }
    catch (Exception e) {
      throw new AssertionError("failed to read ${entity.name} test data: " + e.getMessage(), e);
    }
${fixtureIdentity(entity)}
    Map<String, Object> options = new LinkedHashMap<>();
    options.put("entity", entityData.get("existing"));

    ${SDK} client = ${SDK}.testSDK(options, RunnerSupport.atPath(extra));

    // Generate idmap via transform, matching TS pattern.
    List<Object> idnames = new ArrayList<>();
`)

    for (const n of idnames) {
      Content(`    idnames.add("${n}");
`)
    }

    Content(`    Object idmap = Struct.transform(idnames, Json.parse(
        "{\\"\`$PACK\`\\": [\\"\\", {"
        + "\\"\`$KEY\`\\": \\"\`$COPY\`\\","
        + "\\"\`$VAL\`\\": [\\"\`$FORMAT\`\\", \\"upper\\", \\"\`$COPY\`\\"]"
        + "}]}"));

    // Whether *_ENTID supplied the idmap, read before envOverride consumes
    // it: without it, the ids a live flow binds are the fixture's synthetic ones.
    String entidEnvRaw = RunnerSupport.getenv("${entidEnvVar}");
    boolean idmapOverridden = entidEnvRaw != null
        && entidEnvRaw.trim().startsWith("{");

    Map<String, Object> envm = new LinkedHashMap<>();
    envm.put("${entidEnvVar}", idmap);
    envm.put("${ENVVAR.live}", "FALSE");
    envm.put("${PROJUPPER}_TEST_EXPLAIN", "FALSE");
${authActive ? `    envm.put("${ENVVAR.apikey}", "");\n` : ''}${authSecret ? `    envm.put("${ENVVAR.secret}", "");\n` : ''}${serverEnvEntry}    Map<String, Object> env = RunnerSupport.envOverride(envm);

    Map<String, Object> idmapResolved = Helpers.toMapAny(env.get("${entidEnvVar}"));
    if (idmapResolved == null) {
      idmapResolved = Helpers.toMapAny(idmap);
    }
`)

    // Add aliases for ancestor field names
    for (const [key, val] of aliases) {
      Content(`    // Add ${key} alias for update test.
    if (idmapResolved.get("${key}") == null) {
      idmapResolved.put("${key}", idmapResolved.get("${val}"));
    }
`)
    }

    Content(`
    boolean live = "TRUE".equals(env.get("${ENVVAR.live}"));
    if (live) {
      // sdk-test-control.json's test.client.options seeds the live
      // client; the generated fields below overwrite anything they name.
      Map<String, Object> liveOpts =
          new LinkedHashMap<>(RunnerSupport.liveClientOptions());
${authActive ? `      liveOpts.putAll(RunnerSupport.credential(env.get("${ENVVAR.apikey}")${authSecret ? `, env.get("${ENVVAR.secret}")` : ''}));\n` : ''}${serverLiveField}      // An empty map, not a null one: merge answers null when its last
      // entry is null, and basicSetup is normally called with no extras -
      // so a bare null silently discarded the credential and server values
      // above.
      Map<String, Object> extraOpts =
          extra == null ? new LinkedHashMap<>() : extra;
      Object mergedOpts = Struct.merge(Struct.jt(liveOpts, extraOpts));
      client = new ${SDK}(RunnerSupport.atPath(Helpers.toMapAny(mergedOpts)));
    }

    RunnerSupport.EntityTestSetup setup = new RunnerSupport.EntityTestSetup();
    setup.client = client;
    setup.data = entityData;
    setup.idmap = idmapResolved;
    setup.env = env;
    setup.explain = "TRUE".equals(env.get("${PROJUPPER}_TEST_EXPLAIN"));
    setup.live = live;
    setup.syntheticOnly = live && !idmapOverridden;
    setup.now = System.currentTimeMillis();
    return setup;
  }
}
`)
  })
})


// The entity's file flow: each step moves content the model describes by
// size and seed, through the slot's handle, a binary field, or the raw body,
// and a read compares with what the flow wrote. Steps switched off are left
// out, as in a basic flow, and a write among them is named.
function fileFlowTest(model: any, entity: any, flow: any, pkg: string, accessor: string,
  SDK: string, ENVVAR: any): string {
  const cls = pkg + '.entity.' + entityClassName(entity, entityCollection(model))
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const writes = steps.some((step: any) => 'create' === step.o ||
    (step.f || []).some((file: any) => 'put' === file.dir))
  const ops = [...new Set(steps.map((step: any) => step.o))]
  const created = steps.some((step: any) => 'create' === step.o)
  const idfield = entityRecordIdField(entity)
  const lit = (v: any) => JSON.stringify(v)
  const content = (file: any) =>
    `RunnerSupport.fileContent(${lit(file.content)}, ${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ?
    `client.binary.bytes((byte[]) ${content(file)})` : `(String) ${content(file)}`
  const handle = (file: any) => '' === (file.action ?? '') ? 'binary()' :
    `binary(${lit(file.action)})`
  const action = (file: any) => '' === (file.action ?? '') ? '' : `, "$action", ${lit(file.action)}`

  const lines: string[] = []
  for (const step of steps) {
    const files: any[] = step.f || []
    const suffix = javaVar('x' + (step.i?.suffix ?? '')).slice(1)
    const match = 'fileMap(' + Object.entries(step.m || {})
      .filter(([k]) => !k.endsWith('$'))
      .map(([k, v]) => lit(k) + ', ' + ('id' === k && created ? `record.get(${lit(idfield)})` :
        '*' === v ? lit(v) : `fileId(setup.idmap, ${lit(v)}, ${lit(k)})`))
      .join(', ') + ')'
    const merged = (extra: string) => `fileMerge(${match}, fileMap(${extra}))`

    lines.push(`
    // ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}`)

    if ('create' === step.o) {
      const create = 'create' + suffix
      lines.push(`    Map<String, Object> ${create} = fileMerge(Helpers.toMapAny(Struct.getprop(
        Struct.getpath(setup.data, ${lit('new.' + entity.name)}), ${lit(step.i?.ref ?? entity.name + '_ref01')})),
        fileMap());`)
      for (const [k, v] of Object.entries(step.m || {})) {
        if (!k.endsWith('$')) lines.push(`    ${create}.put(${lit(k)}, setup.idmap.get(${lit(v)}));`)
      }
      for (const file of files) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`    ${create}.put(${lit(key)}, ${source(file)});`)
        if ('' !== (file.action ?? '')) lines.push(`    ${create}.put("$action", ${lit(file.action)});`)
      }
      lines.push(`    record.clear();
    record.putAll(Helpers.toMapAny(((SdkEntity) client.${accessor}(null).create(${create}, null)).data()));
    assertNotNull(record.get(${lit(idfield)}), "expected the created record to have its identity");
    own.add(record.get("id"));
    moved += ${files.length};`)
      continue
    }

    if ('remove' === step.o) {
      lines.push(`    at.apply(${match}).remove(${match}, null);`)
      continue
    }

    for (const file of files) {
      const got = 'got' + suffix
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`    at.apply(${match}).${handle(file)}.put(${source(file)});`)
      }
      else if ('put' === file.dir && 'text' === file.content) {
        lines.push(`    if (setup.live) {
      at.apply(${match}).${step.o}(${merged(`"$body", ${source(file)}${action(file)}`)}, null);
    }`)
      }
      else if ('put' === file.dir) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`    at.apply(${match}).${step.o}(${merged(`${lit(key)}, ${source(file)}${action(file)}`)}, null);`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`    if (!setup.live) {
      fileSeed(client, setup.data, ${lit(entity.name)}, ${true === file.first ? 'null' : match + '.get("id")'}, own,
          ${lit(file.action ?? '')});
    }`)
        }
        lines.push(`    byte[] ${got} = at.apply(${match}).${handle(file)}.bytes();`)
        lines.push(null == file.size ? `    assertTrue(0 < ${got}.length, "the read moved no byte");` :
          `    org.junit.jupiter.api.Assertions.assertArrayEquals((byte[]) ${content(file)}, ${got});
    assertEquals(${lit(fileContentDigest(file.content, file.size, file.seed))}, fileSha256(${got}));`)
      }
      else {
        lines.push(`    if (setup.live) {
      String ${got} = (String) Helpers.toMapAny(((SdkEntity) at.apply(${match}).load(${merged(action(file).replace(/^, /, ''))}, null)).data()).get("$body");
      ${null == file.size ? `assertTrue(${got} != null && !${got}.isEmpty(), "the read moved no text");` :
          `assertEquals((String) ${content(file)}, ${got});
      assertEquals(${lit(fileContentDigest(file.content, file.size, file.seed))},
          fileSha256(${got}.getBytes(java.nio.charset.StandardCharsets.ISO_8859_1)));`}
    }`)
      }
      // The mock keeps no text body: a text step runs live only.
      lines.push('text' === file.content ? `    if (setup.live) {
      moved++;
    }
    else {
      offline++;
    }` : '    moved++;')
    }
  }

  return `
  // The ${flow.name}: each step moves content by the model's rule; a read
  // compares with what was written and with the model's own digest of it.
  @Test
  public void file() throws Exception {
    RunnerSupport.EntityTestSetup setup = ${accessor}BasicSetup(null);
    String fmode = setup.live ? "live" : "unit";
    for (String op : new String[] { ${ops.map(lit).join(', ')} }) {
      String reason = RunnerSupport.skipReason("entityOp", "${entity.name}." + op, fmode);
      Assumptions.assumeTrue(reason == null,
          reason == null || "".equals(reason)
              ? "skipped via sdk-test-control.json" : reason);
    }
${writes ? `    Assumptions.assumeFalse(setup.live && "TRUE".equals(System.getenv(${lit(LIVE_GETONLY_ENV)})),
        ${lit('GET-only live run: the ' + flow.name + ' flow writes')});
` : ''}${hasLiveScenarios(model) ? `    Assumptions.assumeFalse(setup.live, "Covered by live operation scenarios");
` : ''}    ${SDK} client = setup.client;
    Map<String, Object> record = new LinkedHashMap<>();
    List<Object> own = new java.util.ArrayList<>();
    int moved = 0;
    int offline = 0;

    // Each step addresses its record afresh: a read of text replaces an entity's data.
    java.util.function.Function<Map<String, Object>, ${cls}> at = (m) -> {
      ${cls} ent = (${cls}) client.${accessor}(null);
      ent.data(fileMerge(record, m));
      ent.match(m);
      return ent;
    };
${lines.join('\n')}

${leftWrites(flow).map((text) => `    System.out.println(${lit('file: ' + flow.name + ' ' + text)});\n`).join('')}    System.out.println("file: ${flow.name} moved " + moved + " transfer(s), " + offline
        + " left to a live run");
  }

  private static Map<String, Object> fileMap(Object... kv) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i + 1 < kv.length; i += 2) {
      out.put((String) kv[i], kv[i + 1]);
    }
    return out;
  }

  private static Map<String, Object> fileMerge(Map<String, Object> a, Map<String, Object> b) {
    Map<String, Object> out = a == null ? new LinkedHashMap<>() : new LinkedHashMap<>(a);
    out.putAll(b);
    return out;
  }

  private static Object fileId(Map<String, Object> idmap, String name, String key) {
    Object id = idmap.get(name);
    return id != null ? id : idmap.get(key);
  }

  // The model's digest of what a read must return, independent of fileContent.
  private static String fileSha256(byte[] data) throws Exception {
    return java.util.HexFormat.of().formatHex(
        java.security.MessageDigest.getInstance("SHA-256").digest(data));
  }

  // Offline, a read of content the flow did not write reads what the mock is seeded
  // with: under the record it names, or the first by key, and under each the flow made.
  private static void fileSeed(${SDK} client, Object data, String entity, Object id, List<Object> own,
      String slot) throws Exception {
    if (null == id) {
      List<String> keys = Struct.keysof(Struct.getpath(data, "existing." + entity));
      id = keys.isEmpty() ? null : keys.get(0);
    }
    List<Object> ids = new java.util.ArrayList<>(own);
    ids.add(id);
    Map<String, Object> held = new LinkedHashMap<>();
    for (Object key : ids) {
      if (null != key) {
        held.put(String.valueOf(key),
            fileMap("".equals(slot) ? "$body" : slot, RunnerSupport.fileContent("bytes", 64, 0)));
      }
    }
    for (Object feature : client.features) {
      if ("test".equals(((${pkg}.core.Feature) feature).getName())) {
        feature.getClass().getMethod("seedSlots", Object.class).invoke(feature, fileMap(entity, held));
      }
    }
  }
`
}


const generateCreate: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = javaVar(step.i.entvar ?? ref + '_ent')
  const datavar = javaVar(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasDatvar = priorSteps.some((s: any) => {
    if ('create' === s.o) {
      const priorRef = s.i.ref ?? entity.name + '_ref01'
      const priorDatvar = javaVar(s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? '')))
      return priorDatvar === datavar
    }
    return false
  })

  Content(`    // CREATE
`)
  if (needsEnt) {
    Content(`    SdkEntity ${entvar} = client.${accessor}(null);
`)
  }

  // Load data from test data file
  const decl = hasDatvar ? '' : 'Map<String, Object> '
  Content(`    ${decl}${datavar} = Helpers.toMapAny(Struct.getprop(
        Struct.getpath(setup.data, "new.${entity.name}"), "${ref}"));
`)

  // Add match entries
  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`    ${datavar}.put("${key}", setup.idmap.get("${val}"));
`)
  }

  Content(`
    Object ${datavar}Result = ${entvar}.create(${datavar}, null);
    ${datavar} = Helpers.toMapAny(${datavar}Result instanceof SdkEntity ? ((SdkEntity) ${datavar}Result).data() : ${datavar}Result);
    assertNotNull(${datavar}, "expected create result to be a map");
`)
  if (null != ctx.entity.id) {
    Content(`    assertNotNull(${datavar}.get(${rid(ctx.entity)}), "expected created entity to have an id");
`)
  }
}


const generateList: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = javaVar(step.i.entvar ?? ref + '_ent')
  const matchvar = javaVar(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const listvar = javaVar(step.i.listvar ?? (ref + '_list' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`    // LIST
`)
  if (needsEnt) {
    Content(`    SdkEntity ${entvar} = client.${accessor}(null);
`)
  }

  // Generate match map
  const matchEntries = getMatchEntries(step)
  Content(`    Map<String, Object> ${matchvar} = new LinkedHashMap<>();
`)
  for (const [key, val] of matchEntries) {
    Content(`    ${matchvar}.put("${key}", setup.idmap.get("${val}"));
`)
  }
  Content(liveFill(entity, step, matchvar, flow))

  // Only declare ${listvar} as a real var when a downstream validator
  // actually uses it.
  const allSteps = Object.values(flowSteps(flow)) as any[]
  const listvarUsed = !!step.v?.some((v: any) => {
    if ('ItemExists' !== v.apply && 'ItemNotExists' !== v.apply) return false
    const validRef = v.def?.ref
    return validRef && allSteps.some((s: any) => 'create' === s.o &&
      ((s.i.ref ?? entity.name + '_ref01') === validRef))
  })

  Content(`
    Object ${listvar}Result = ${entvar}.list(${matchvar}, null);
    assertTrue(${listvar}Result instanceof List,
        "expected list result to be an array, got " + ${listvar}Result);
`)
  if (listvarUsed) {
    Content(`    List<Object> ${listvar} = (List<Object>) ${listvar}Result;
`)
  }

  // Handle validators from step.v
  if (step.v) {
    for (const validator of step.v) {
      const validRef = validator.def?.ref
      const hasRefData = validRef && allSteps.some((s: any) => 'create' === s.o &&
        ((s.i.ref ?? entity.name + '_ref01') === validRef))

      if ('ItemExists' === validator.apply && hasRefData) {
        const refDataVar = javaVar(validRef + '_data')
        Content(`
    List<Object> foundItem = Struct.select(
        RunnerSupport.entityListToData(${listvar}),
        Struct.jm(${rid(entity)}, ${refDataVar}.get(${rid(entity)})));
    assertFalse(Struct.isempty(foundItem), "expected to find created entity in list");
`)
      } else if ('ItemNotExists' === validator.apply && hasRefData) {
        const refDataVar = javaVar(validRef + '_data')
        Content(`
    List<Object> notFoundItem = Struct.select(
        RunnerSupport.entityListToData(${listvar}),
        Struct.jm(${rid(entity)}, ${refDataVar}.get(${rid(entity)})));
    assertTrue(Struct.isempty(notFoundItem), "expected removed entity to not be in list");
`)
      }
    }
  }
}


const generateUpdate: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = javaVar(step.i.entvar ?? ref + '_ent')
  const datavar = javaVar(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))
  const resdatavar = javaVar(step.i.resdatavar ?? (ref + '_resdata' + (step.i.suffix ?? '')))
  const markdefvar = javaVar(step.i.markdefvar ?? (ref + '_markdef' + (step.i.suffix ?? '')))
  const srcdatavar = javaVar(step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasEntIdU = null != entity.id

  Content(`    // ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`    SdkEntity ${entvar} = client.${accessor}(null);
`)
  }
  Content(`    Map<String, Object> ${datavar}Up = new LinkedHashMap<>();
`)
  if (hasEntIdU) {
    Content(`    ${datavar}Up.put("id", ${srcdatavar}.get(${rid(entity)}));
`)
  }

  // Add data entries from step.d
  if (step.d) {
    const dataEntries = Object.entries(step.d).filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    for (const [key] of dataEntries) {
      Content(`    ${datavar}Up.put("${key}", setup.idmap.get("${key}"));
`)
    }
  }
  Content(parentMatch(step, `${datavar}Up`, entity, hasEntIdU ? srcdatavar : undefined))

  // Handle TextFieldMark spec
  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        const fieldname = step.i.textfield
        const fieldvalue = spec.def?.mark ?? `Mark01-${ref}`
        Content(`
    String ${markdefvar}Name = "${fieldname}";
    String ${markdefvar}Value = "${fieldvalue}_" + setup.now;
    ${datavar}Up.put(${markdefvar}Name, ${markdefvar}Value);
`)
      }
    }
  }

  Content(`
    Object ${resdatavar}Result = ${entvar}.${step.o}(${datavar}Up, null);
    Map<String, Object> ${resdatavar} = Helpers.toMapAny(${resdatavar}Result instanceof SdkEntity ? ((SdkEntity) ${resdatavar}Result).data() : ${resdatavar}Result);
    assertNotNull(${resdatavar}, "expected ${step.o} result to be a map");
`)
  if (hasEntIdU) {
    Content(sameId(liveRepeatsId(entity), `${resdatavar}.get(${rid(entity)})`, `${datavar}Up.get("id")`,
      'expected ' + step.o + ' result id to match'))
  }

  // Assert TextFieldMark
  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        Content(`    assertEquals(${markdefvar}Value, ${resdatavar}.get(${markdefvar}Name),
        "expected " + ${markdefvar}Name + " to be updated");
`)
      }
    }
  }
}


const generateLoad: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = javaVar(step.i.entvar ?? ref + '_ent')
  const matchvar = javaVar(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const datavar = javaVar(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))
  const srcdatavar = javaVar(step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const hasEntVar = priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  // Check if srcdatavar was declared by a prior create step or preamble
  const flowHasCreate = Object.values(flowSteps(flow)).some((s: any) => (s as any).o === 'create')
  const preambleRef = entity.name + '_ref01'
  const hasSrcData = (!flowHasCreate && srcdatavar === javaVar(preambleRef + '_data')) ||
    priorSteps.some((s: any) => {
      if ('create' === s.o) {
        const priorRef = s.i.ref ?? entity.name + '_ref01'
        const priorDatvar = javaVar(s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? '')))
        return priorDatvar === srcdatavar
      }
      return false
    })

  const hasEntId = null != entity.id

  Content(`    // LOAD
`)
  if (!hasEntVar) {
    Content(`    SdkEntity ${entvar} = client.${accessor}(null);
`)
  }
  if (!hasSrcData && (hasEntId || flowLoadReadsRecord(entity, step))) {
    Content(`    List<List<Object>> ${srcdatavar}Raw = Struct.items(Helpers.toMapAny(
        Struct.getpath(setup.data, "existing.${entity.name}")));
    Map<String, Object> ${srcdatavar} = ${srcdatavar}Raw.isEmpty()
        ? null : Helpers.toMapAny(${srcdatavar}Raw.get(0).get(1));
`)
  }
  Content(`    Map<String, Object> ${matchvar} = new LinkedHashMap<>();
`)
  if (hasEntId) {
    Content(`    ${matchvar}.put("id", ${srcdatavar}.get(${rid(entity)}));
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}    Object ${datavar}Loaded = ${entvar}.load(${matchvar}, null);
    Map<String, Object> ${datavar}LoadResult = Helpers.toMapAny(${datavar}Loaded instanceof SdkEntity ? ((SdkEntity) ${datavar}Loaded).data() : ${datavar}Loaded);
    assertNotNull(${datavar}LoadResult, "expected load result to be a map");
${sameId(liveLoadComparesId(entity, flow), `${datavar}LoadResult.get(${rid(entity)})`, `${srcdatavar}.get(${rid(entity)})`,
  'expected load result id to match')}`)
  }
  else {
    Content(`${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}    Object ${datavar}Loaded = ${entvar}.load(${matchvar}, null);
    assertNotNull(${datavar}Loaded, "expected load result to be non-null");
`)
  }
}


const generateRemove: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = javaVar(step.i.entvar ?? ref + '_ent')
  const matchvar = javaVar(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const srcdatavar = javaVar(step.i.srcdatavar ?? (ref + '_data'))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`    // REMOVE
`)
  if (needsEnt) {
    Content(`    SdkEntity ${entvar} = client.${accessor}(null);
`)
  }
  // Always match the prior-created entity by id to avoid mock-order flakes.
  Content(`    Map<String, Object> ${matchvar} = new LinkedHashMap<>();
    ${matchvar}.put("id", ${srcdatavar}.get(${rid(entity)}));
${parentMatch(step, matchvar, entity, srcdatavar)}`)
  const checked = flowRemoveChecked(entity, step)
  if (checked) {
    Content(`    if (!setup.live) {
      assertTrue(RunnerSupport.liveSameId(Helpers.toMapAny(((SdkEntity) ${entvar}.load(${matchvar}, null)).data()).get(${rid(entity)}), ${srcdatavar}.get(${rid(entity)})), "the record loads before remove");
    }
`)
  }
  Content(`    ${entvar}.remove(${matchvar}, null);
`)
  if (checked) {
    Content(`    if (!setup.live) {
      boolean ${matchvar}Gone = false;
      try {
        ${entvar}.load(${matchvar}, null);
      } catch (RuntimeException err) {
        ${matchvar}Gone = err instanceof SdkError && ((SdkError) err).notFound();
      }
      assertTrue(${matchvar}Gone, "the removed record must not load");
    }
`)
  }
}


// The record field the entity's identity is read from, as a Java string.
function rid(entity: any): string {
  return JSON.stringify(entityRecordIdField(entity))
}


const LIVE_PACE = `    if (setup.live) {
      RunnerSupport.livePace();
    }
`


// A result's identity matches the one asked for, live only as the live
// entity harness compares it.
function sameId(compares: boolean, result: string, expected: string, message: string): string {
  const check = `assertTrue(RunnerSupport.liveSameId(${result}, ${expected}), ${JSON.stringify(message)});`
  return !compares ? `    if (!setup.live) {
      ${check}
    }
` : `    ${check}
`
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  const field = entityRecordIdField(entity)
  return 'id' === field ? '' : `
    Object fixtureEntities = entityData.get("existing");
    Object fixtureRecords = fixtureEntities instanceof Map
        ? ((Map<?, ?>) fixtureEntities).get(${JSON.stringify(entity.name)}) : null;
    if (fixtureRecords instanceof Map) {
      for (Object fixtureRec : ((Map<?, ?>) fixtureRecords).values()) {
        if (fixtureRec instanceof Map && null != ((Map<?, ?>) fixtureRec).get("id")) {
          @SuppressWarnings("unchecked")
          Map<String, Object> fixtureRecMap = (Map<String, Object>) fixtureRec;
          fixtureRecMap.put(${JSON.stringify(field)}, fixtureRecMap.get("id"));
        }
      }
    }
`
}


// A child's route names its parents, and an entity no earlier step has
// filled knows none of them, so the call itself gives each parent id. A live
// ENTID may key a parent by its field name, the fixture by its own name.
function javaLit(value: any): string {
  if ('string' === typeof value) return JSON.stringify(value)
  return Number.isInteger(value) && Math.abs(value) > 2147483647 ? value + 'L' : String(value)
}


// A whole number as Json.parse decodes one, so an example equals a record's id.
function javaIdLit(value: any): string {
  return Number.isSafeInteger(value) ? value + 'L' : javaLit(value)
}


// A live step sends each example its route requires and the step leaves unbound.
function liveFill(entity: any, step: any, matchvar: string, flow: any): string {
  const fills = liveStepExamples(entity, step, flow)
  const omit = liveUnrouted(entity, step, flow)
  return 0 === fills.length + omit.length ? '' : `    if (setup.live) {
${fills.map(([k, ex]) => `      ${matchvar}.put(${JSON.stringify(k)}, ${javaLit(ex)});\n`).join('')}${omit.map(([name, key]) =>
    `      if (${unsupplied(key)}) {\n        ${matchvar}.remove(${JSON.stringify(name)});\n      }\n`).join('')}    }
`
}


// A binding the live route does not take is sent only as *_ENTID gives it.
function unsupplied(key: string): string {
  return `setup.syntheticOnly || setup.idmap.get(${JSON.stringify(key)}) == null`
}


function parentMatch(step: any, matchvar: string, entity?: any, srcdatavar?: string): string {
  const own = null == srcdatavar ? [] : flowOwnIdParams(entity, step)
  return Object.entries(step.m || {})
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    .map(([key, val]: any) => own.includes(key) ?
      `    ${matchvar}.put("${key}", null != ${srcdatavar}.get("${key}")
        ? ${srcdatavar}.get("${key}") : ${srcdatavar}.get(${rid(entity)}));
` : `    ${matchvar}.put("${key}", null != setup.idmap.get("${key}")
        ? setup.idmap.get("${key}") : setup.idmap.get("${val}"));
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
    return parentMatch(step, matchvar) + (0 === own.length ? '' : `    if (!setup.live) {
${own.map((arg, i) => `      Object own${i} = ${srcdatavar}.get("${arg.field}");
      if (own${i} instanceof String || own${i} instanceof Number || own${i} instanceof Boolean) {
        ${matchvar}.put("${arg.name}", own${i});
      }
`).join('')}    }
`)
  }
  return route.args.map((arg) => {
    const get = (key: string) => `setup.idmap.get("${key}")`
    const bound = 1 === arg.idmap.length ? get(arg.idmap[0]) :
      `null != ${get(arg.idmap[0])} ? ${get(arg.idmap[0])} : ${get(arg.idmap[1])}`
    const own = `${srcdatavar}.get("${arg.field}")`
    return null == arg.field ? `    ${matchvar}.put("${arg.name}", ${bound});
` : `    ${matchvar}.put("${arg.name}", ${own} instanceof String || ${own} instanceof Number
        || ${own} instanceof Boolean ? ${own} : (${bound}));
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


// A failed operation throws from a stream as it does from the operation: a
// transport failure, and a hook that rejects the call. A throwing hook fires
// PreUnexpected, under throw false too. The caller's ctrl stays its own. An
// invalid request fails with validate's own error, before it is sent.
function failureTests(SDK: string, entity: ModelEntity, accessor: string, hasList: boolean): string {
  const bad = invalidRequest(entity)
  if (!hasList && null == bad) {
    return ''
  }

  let out = `  static boolean hasFeature(String name) {
    Map<String, Object> fm = Helpers.toMapAny(Config.sharedConfig().get("feature"));
    return fm != null && fm.get(name) != null;
  }

`

  if (hasList) {
    out += `  public static final class FailHook extends BaseFeature {
    int unexpected = 0;

    FailHook() {
      super("failhook", "0.0.1", true);
    }

    @Override
    public void preSpec(Context ctx) {
      throw new RuntimeException("${entity.name} hook failed");
    }

    @Override
    public void preUnexpected(Context ctx) {
      this.unexpected++;
    }
  }

  @Test
  public void streamError() {
    Map<String, Object> offline = Struct.jm("net", Struct.jm("offline", true));
    RuntimeException err = assertThrows(RuntimeException.class, () ->
        ${SDK}.testSDK(offline, null).${accessor}(null).stream("list", null, null)
            .collect(Collectors.toList()));
    assertTrue(err.getMessage().contains("offline"), err.getMessage());

    ${SDK}.testSDK(offline, null).${accessor}(null)
        .stream("list", null, Struct.jm("ctrl", Struct.jm("throw", false)))
        .collect(Collectors.toList());

    if (hasFeature("rbac")) {
      ${SDK} denied = ${SDK}.testSDK(null, RunnerSupport.atPath(
          Struct.jm("feature", Struct.jm("rbac", Struct.jm("active", true,
              "rules", Struct.jm("${entity.name}.list", "nobody"))))));
      SdkError denyerr = assertThrows(SdkError.class, () ->
          denied.${accessor}(null).stream("list", null, null).collect(Collectors.toList()));
      assertEquals("rbac_denied", denyerr.code);
    }
  }

  @Test
  public void streamCtrl() {
    Map<String, Object> explain = new LinkedHashMap<>();
    Map<String, Object> ctrl = new LinkedHashMap<>();
    ctrl.put("explain", explain);
    ${SDK}.testSDK().${accessor}(null).stream("list", null, Struct.jm("ctrl", ctrl))
        .collect(Collectors.toList());
    assertEquals(List.of("explain"), new ArrayList<>(ctrl.keySet()));
    assertTrue(explain == ctrl.get("explain") && !explain.isEmpty());
  }

  @Test
  public void unexpected() {
    FailHook hook = new FailHook();
    ${SDK} client = RunnerSupport.extendedClient(Struct.jm(
        "feature", Struct.jm("test", Struct.jm("active", true)),
        "extend", Struct.jt(hook)));

    RuntimeException err = assertThrows(RuntimeException.class, () ->
        client.${accessor}(null).list(null, null));
    assertTrue(err.getMessage().contains("hook failed"), err.getMessage());
    assertTrue(0 < hook.unexpected);

    int fired = hook.unexpected;
    client.${accessor}(null).list(null, Struct.jm("throw", false));
    assertTrue(fired < hook.unexpected);
  }

`
  }

  if (null != bad) {
    const args = Object.entries(bad.args)
      .map(([k, v]) => JSON.stringify(k) + ', ' + JSON.stringify(v)).join(', ')
    out += `  @Test
  public void validate() {
    Assumptions.assumeTrue(hasFeature("validate"), "feature not present in this SDK: validate");
    ${SDK} client = ${SDK}.testSDK(null, RunnerSupport.atPath(
        Struct.jm("feature", Struct.jm("validate", Struct.jm("active", true)))));
    SdkError err = assertThrows(SdkError.class, () ->
        client.${accessor}(null).${bad.op}(Struct.jm(${args}), null));
    assertEquals("validate_failed", err.code);
  }

`
  }

  return out
}


// A create's path parameters are given on the entity, in the data or by the client's
// params option; in the data alone where the rest of the call names another route's. A
// parameter may have a secret's name, so the URL is read with cleaning off.
function routeTest(SDK: string, entity: ModelEntity, accessor: string): string {
  const params = routeParams((entity.op as any)?.create)
  if (0 === params.length) {
    return ''
  }
  const { rest, rivals } = routeCall((entity.op as any)?.create)
  const literal = (args: { name: string, value: string | number }[]) =>
    'Struct.jm(' + args.map((p) => JSON.stringify(p.name) + ', ' + JSON.stringify(p.value)).join(', ') + ')'
  return `  @Test
  public void createRoute() {
    Map<String, Object> clean = Struct.jm("active", false);
    ${SDK} client = ${SDK}.testSDK(null, RunnerSupport.atPath(Struct.jm("clean", clean)));
    routeReached(client.${accessor}(null), ${literal([...params, ...rest])});
${0 === rivals.length ? `    routeReached(client.${accessor}(${literal(params)}), ${literal(rest)});
    routeReached(${SDK}.testSDK(null, RunnerSupport.atPath(Struct.jm("clean", clean,
        "params", ${literal(params)}))).${accessor}(null), ${literal(rest)});` :
      `    System.out.println("create-route: ${entity.name}.create takes its route parameters from the data alone, as another route takes ${rivals.join(' and ')}");`}
  }

  @SuppressWarnings("unchecked")
  private static void routeReached(SdkEntity ent, Map<String, Object> data) {
    Map<String, Object> explain = new LinkedHashMap<>();
    Map<String, Object> ctrl = new LinkedHashMap<>();
    ctrl.put("explain", explain);
    assertTrue(ent == ent.create(data, ctrl));
    String url = String.valueOf(((Map<String, Object>) explain.get("fetchdef")).get("url"));
    for (Object val : ${literal(params)}.values()) {
      assertTrue(url.contains(String.valueOf(val)), url);
    }
  }

`
}


// A direct() call of the create's route, written as the API names its
// placeholders, takes them from the params option under the model's names.
function directRouteTest(SDK: string, model: Model, entity: ModelEntity): string {
  const path = routeDirectPath(model, (entity.op as any)?.create)
  if ('' === path) {
    return ''
  }
  const given = 'Struct.jm(' + routeParams((entity.op as any)?.create)
    .map((p) => JSON.stringify(p.name) + ', ' + JSON.stringify(p.value)).join(', ') + ')'
  return `  @Test
  public void directRoute() {
    Map<String, Object> given = ${given};
    Map<String, Object> fetchdef = ${SDK}.testSDK(null, RunnerSupport.atPath(Struct.jm("params", given)))
        .prepare(Struct.jm("path", ${JSON.stringify(path)}, "method", "GET"));
    String url = String.valueOf(fetchdef.get("url"));
    for (Object val : given.values()) {
      assertTrue(url.contains(String.valueOf(val)), url);
    }
  }

`
}


export {
  TestEntity
}
