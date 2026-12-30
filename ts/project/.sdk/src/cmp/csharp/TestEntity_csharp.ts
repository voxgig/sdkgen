import { flowSteps, opReachable, invalidRequest, flowLoadRoute, flowLoadReadsRecord, fact } from '@voxgig/sdkgen'
import { flowOwnIdParams, flowRemoveChecked, optionPath } from '@voxgig/sdkgen'
import { fileContentDigest, entitySlots, entityClassName, entityCollection, leftWrites } from '@voxgig/sdkgen'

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


import { csVarName, formatCsValue } from './utility_csharp'
import { csharpAccessor } from './Language_csharp'


// Convert a model name to a camelCase C# local (planet_ref01 -> planetRef01).
function csVar(name: string): string {
  return csVarName(name)
}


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
function liveFlowGate(entity: any, needs: any, identity: any, entidEnv: string, strict: boolean,
  hasSteps: boolean): string {
  let out = ''
  for (const [k, ex] of needs.examples || []) {
    out += `        if (setup.Live && (setup.SyntheticOnly || StructUtils.GetProp(setup.Idmap, ${JSON.stringify(k)}) == null))
        {
            setup.Idmap[${JSON.stringify(k)}] = ${formatCsValue(ex)};
        }
`
  }
  if (0 < needs.keys.length) {
    out += `        if (setup.Live)
        {
            foreach (var liveKey in new[] { ${needs.keys.map((k: string) => JSON.stringify(k)).join(', ')} })
            {
                if (setup.SyntheticOnly || StructUtils.GetProp(setup.Idmap, liveKey) == null)
                {
                    TestRunner.LiveMiss(LIVE_STRICT, "Live entity test blocked: needs " + liveKey + " via ${entidEnv}");
                    return;
                }
            }
        }
`
  }
  if (null != needs.blocked) {
    out += `        if (setup.Live)
        {
            TestRunner.LiveMiss(LIVE_STRICT, "Live entity test blocked: " + ${JSON.stringify(needs.blocked)});
            return;
        }
`
  }
  if (!hasSteps) {
    return out
  }
  out += '        var client = setup.Client;\n'
  if (null != needs.record) {
    const id = `StructUtils.GetProp(setup.Idmap, ${JSON.stringify(needs.record)})`
    out += `        if (setup.Live && !TestRunner.LiveExisting(setup.Data, LIVE_STRICT, ${JSON.stringify(entity.name)},
            ${JSON.stringify(identity.field)}, ${id},
            () => new List<object?> { new Dictionary<string, object?> { ["id"] = ${id} } }))
        {
            return;
        }
`
  }
  if (null != needs.discover) {
    const match = 'new Dictionary<string, object?> {' + Object.entries(needs.discover)
      .map(([k, v]: any) => (needs.unrouted || []).some(([name]: [string, string]) => k === name) ?
        ` [${JSON.stringify(k)}] = StructUtils.GetProp(setup.Idmap, ${JSON.stringify(v)}),` :
        ` [${JSON.stringify(k)}] = setup.Idmap[${JSON.stringify(v)}],`)
      .concat(liveRouteExamples(entity, 'list', Object.keys(needs.discover))
        .map(([k, ex]) => ` [${JSON.stringify(k)}] = ${formatCsValue(ex)},`)).join('') + ' }'
    const omit = needs.unrouted || []
    out += `        if (setup.Live)
        {
            var liveId = setup.SyntheticOnly ? null : StructUtils.GetProp(setup.Idmap, ${JSON.stringify(identity.key)});
${undefined === identity.ex ? '' : `            liveId ??= ${formatCsValue(identity.ex)};
`}${0 === omit.length ? '' : `            var liveMatch = ${match};
${liveOmit(omit, 'liveMatch', '            ')}`}            TestRunner.LivePace();
            if (!TestRunner.LiveExisting(setup.Data, LIVE_STRICT, ${JSON.stringify(entity.name)},
                ${JSON.stringify(identity.field)}, liveId,
                () => client.${csharpAccessor(entity.Name)}().List(${0 === omit.length ? match : 'liveMatch'}, null)))
            {
                return;
            }
        }
`
  }
  if (!strict) {
    out += '        try\n        {\n'
  }
  return out + '\n'
}


const TestEntity = cmp(function TestEntity(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)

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

  const Name = model.const.Name
  const ENVVAR = fact(model.main[KIT], 'env')
  const PROJUPPER = ENVVAR.prefix

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n            ["${ENVVAR.apikey}"] = "",${authSecret ? `\n            ["${ENVVAR.secret}"] = "",` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `TestRunner.Credential(env["${ENVVAR.apikey}"]${authSecret ? `, env["${ENVVAR.secret}"]` : ''})`
    : 'new Dictionary<string, object?>()'

  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: makeOptions raises rather than
  // request a URL with a literal `{account_id}` in it. So the live suite
  // takes them from the environment the same way it takes the apikey.
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n            ["${ENVVAR.server[v.name]}"] = ${JSON.stringify(v.dflt)},`).join('')
  const serverLiveField = 0 === svars.length ? '' : `
            TestRunner.Place(liveOpts, "${optionPath(model, 'server.variable') ?? 'server.variable'}", new Dictionary<string, object?>
            {${svars
      .map((v: any) => `
                ["${v.name}"] = env["${ENVVAR.server[v.name]}"],`).join('')}
            });`

  const idnames = [...new Set([...buildIdNames(entity, setupflow),
    ...(dofile ? buildIdNames(entity, fileflow) : [])])]
  const idnamesStr = idnames.map(n => `"${n}"`).join(', ')

  // Get all update data entries for alias generation
  const allSteps = Object.values(flowSteps(setupflow)) as any[]
  const updateData = Object.entries(Object.assign({}, ...allSteps
    .filter((s: any) => 'update' === s.o || 'patch' === s.o).map((s: any) => s.d || {})))
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  const aliases = updateData.map(([k, v]: any) => [k, v])

  const genCtx: GenCtx = { model, entity, flow: setupflow, PROJUPPER }

  const strict = liveStrict(model, target.name)
  const entidEnvVar = ENVVAR.entid[entity.name]

  const opNames = Array.from(new Set(
    (allSteps as any[]).map((s: any) => s.o).filter(Boolean)))
  const opsList = opNames.map(o => `"${o}"`).join(', ')

  // An entity whose basic flow has no ops must not emit the per-op skip
  // loop. `new[] { }` is an empty implicitly-typed array and C# cannot infer
  // its element type — CS0826, which fails the whole test project to build.
  // The loop is dead code in that case anyway, and so is the `_mode` local
  // that only it reads (CS0219 unused-variable otherwise).
  const skipBlock = 0 === opNames.length ? '' : `        // Per-op sdk-test-control.json skip - basic test exercises a flow
        // with multiple ops; skipping any op skips the whole flow.
        var _mode = setup.Live ? "live" : "unit";
        foreach (var _op in new[] { ${opsList} })
        {
            var (_shouldSkip, _) = TestRunner.IsControlSkipped(
                "entityOp", "${entity.name}." + _op, _mode);
            if (_shouldSkip)
            {
                return; // skipped via sdk-test-control.json
            }
        }
`

  File({ name: entity.Name + 'EntityTest.' + target.ext }, () => {

    Content(`// ${entity.name} entity test - basic flow (generated from the API model).

using System.Text;
using System.Text.Json;

using ${Name}Sdk.Feature;
using Voxgig.Struct;
using Xunit;
using Xunit.Abstractions;

namespace ${Name}Sdk.Test;

public class ${entity.Name}EntityTest
{
${liveStrictNote(strict, '//', '    ')}
    private const bool LIVE_STRICT = ${strict};

    private readonly ITestOutputHelper _out;

    public ${entity.Name}EntityTest(ITestOutputHelper output)
    {
        _out = output;
    }

    [Fact]
    public void Instance()
    {
        var testsdk = ${Name}SDK.TestSDK(null, null);
        var ent = testsdk.${csharpAccessor(entity.Name)}();
        Assert.NotNull(ent);
    }
${dofile ? fileFlowTest(model, entity, fileflow, ENVVAR) : ''}`)

    if (dobasic) {
    Content(`
    [Fact]
    public void Basic()
    {
        var setup = ${entity.Name}BasicSetup(null);
${skipBlock}`)

    const flowBody = (flow: any) => {
      const steps = flowSteps(flow) as any[]
      Content(liveFlowGate(entity, liveFlowNeeds(entity, flow), liveIdentity(entity, flow), entidEnvVar, strict,
        steps.length > 0))

      // Check if the flow has a create step; if not, bootstrap entity data
      const flowHasCreate = steps.some((s: any) => s.o === 'create')
      if (!flowHasCreate) {
        const preambleRef = entity.name + '_ref01'
        const preambleVar = csVar(preambleRef)
        Content(`        // Bootstrap entity data from existing test data (no create step in flow).
        var ${preambleVar}DataRaw = StructUtils.Items(
            Helpers.ToMapAny(StructUtils.GetPath(setup.Data, "existing.${entity.name}")));
        var ${preambleVar}Data = ${preambleVar}DataRaw.Count > 0
            ? Helpers.ToMapAny(${preambleVar}DataRaw[0][1])
            : null;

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

      Content(strict || 0 === steps.length ? '' : `        }
        catch (Exception liveErr)
        {
            TestRunner.LiveObserve(liveErr, setup.Live, LIVE_STRICT);
        }
`)
    }

    // A C# local is in scope throughout its block, so the steps a live run
    // keeps cannot share the method with the full flow's.
    const gates = liveGates(entity, basicflow as ModelEntityFlow)
    const method = (getOnly: boolean) => getOnly ? 'BasicGetOnly' : 'BasicLive'
    for (const { getOnly, plan, runs } of gates) {
      Content(`        if (setup.Live${getOnly ? ` && Environment.GetEnvironmentVariable(${formatCsValue(LIVE_GETONLY_ENV)}) == "TRUE"` : ''})
        {
${liveExcludedLines(plan).map((line) => '            Console.WriteLine(' + formatCsValue(line) + ');\n').join('')}${runs ?
  '            ' + method(getOnly) + '(setup);\n' :
  '            Console.WriteLine(' + formatCsValue('skip: ' + liveExcludedSummary(plan)) + ');\n'}            return;
        }

`)
    }

    flowBody(basicflow as ModelEntityFlow)

    Content(`    }

`)

    for (const { getOnly, plan } of gates.filter((gate) => gate.runs)) {
      Content(`    private static void ${method(getOnly)}(EntityTestSetup setup)
    {
`)
      flowBody(plan.flow)
      Content(`    }

`)
    }

    // The stream test lists with no match, so a bare call must reach a route.
    const flowHasList = allSteps.some((s: any) => s.o === 'list') &&
      opReachable((entity.op as any)?.list, [])
    if (flowHasList) {
      Content(`    [Fact]
    public async Task Stream()
    {
        var setup = ${entity.Name}BasicSetup(!Fh.HasFeature("streaming") ? null : new Dictionary<string, object?>
        {
            ["feature"] = new Dictionary<string, object?>
            {
                ["streaming"] = new Dictionary<string, object?> { ["active"] = true },
            },
        });
        if (setup.Live)
        {
            return; // unit mode only - streams the seeded fixture data
        }

        var ent = setup.Client.${csharpAccessor(entity.Name)}();
        var match = new Dictionary<string, object?>();

        // Materialised list result for the same op.
        var listed = ent.List(match, null) as List<object?> ?? new List<object?>();

        // stream("list") yields items via the streaming feature's iterator.
        var streamed = new List<object?>();
        await foreach (var item in ent.Stream("list", match, null))
        {
            streamed.Add(item);
        }
        Assert.True(streamed.Count > 0, "expected stream to yield items");
        Assert.Equal(listed.Count, streamed.Count);

        // Fallback: with streaming inactive, stream still yields the
        // materialised items.
        var setup2 = ${entity.Name}BasicSetup(null);
        var ent2 = setup2.Client.${csharpAccessor(entity.Name)}();
        var streamed2 = new List<object?>();
        await foreach (var item in ent2.Stream("list", match, null))
        {
            streamed2.Add(item);
        }
        Assert.Equal(listed.Count, streamed2.Count);
    }

`)
    }

    Content(failureTests(Name, props.entity, opReachable((entity.op as any)?.list, [])))
    }

    // Generate setup function
    Content(`    private static EntityTestSetup ${entity.Name}BasicSetup(
        Dictionary<string, object?>? extra)
    {
        TestRunner.LoadEnvLocal();
        // Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
        extra ??= new Dictionary<string, object?>
        {
            ["feature"] = new Dictionary<string, object?>
            {
                ["rbac"] = new Dictionary<string, object?> { ["permissions"] = new List<object?> { "*" } },
                ["validate"] = new Dictionary<string, object?> { ["active"] = false },
            },
        };

        var entityDataFile = Path.Combine(TestRunner.TestDir(),
            "..", "${ctx$.stdrep.SDKREL}", ".sdk", "test", "entity", "${entity.name}",
            "${entity.Name}TestData.json");

        var entityDataEl = JsonSerializer.Deserialize<JsonElement>(
            File.ReadAllText(entityDataFile));
        var entityData = StructRunner.ConvertElement(entityDataEl)
            as Dictionary<string, object?>
            ?? throw new InvalidOperationException(
                "failed to parse ${entity.name} test data");
${fixtureIdentity(entity)}
        var options = new Dictionary<string, object?>
        {
            ["entity"] = entityData["existing"],
        };

        var client = ${Name}SDK.TestSDK(options, TestRunner.AtPath(extra));

        // Generate idmap via transform, matching the TS pattern.
        var idmap = StructUtils.Transform(
            new List<object?> { ${idnamesStr} },
            new Dictionary<string, object?>
            {
                ["\`$PACK\`"] = new List<object?>
                {
                    "",
                    new Dictionary<string, object?>
                    {
                        ["\`$KEY\`"] = "\`$COPY\`",
                        ["\`$VAL\`"] = new List<object?> { "\`$FORMAT\`", "upper", "\`$COPY\`" },
                    },
                },
            });

        // Whether *_ENTID supplied the idmap, read before EnvOverride consumes
        // it: without it, the ids a live flow binds are the fixture's synthetic ones.
        var entidEnvRaw = Environment.GetEnvironmentVariable(
            "${ENVVAR.entid[entity.name]}") ?? "";
        var idmapOverridden = entidEnvRaw != "" &&
            entidEnvRaw.Trim().StartsWith('{');

        var env = TestRunner.EnvOverride(new Dictionary<string, object?>
        {
            ["${ENVVAR.entid[entity.name]}"] = idmap,
            ["${ENVVAR.live}"] = "FALSE",
            ["${PROJUPPER}_TEST_EXPLAIN"] = "FALSE",${apikeyEnvEntry}${serverEnvEntry}
        });

        var idmapResolved = Helpers.ToMapAny(env["${ENVVAR.entid[entity.name]}"])
            ?? Helpers.ToMapAny(idmap)
            ?? new Dictionary<string, object?>();
`)

    // Add aliases for ancestor field names
    for (const [key, val] of aliases) {
      Content(`
        // Add ${key} alias for the update test.
        if (StructUtils.GetProp(idmapResolved, "${key}") == null)
        {
            idmapResolved["${key}"] = StructUtils.GetProp(idmapResolved, "${val}");
        }
`)
    }

    Content(`
        if (Equals(env["${ENVVAR.live}"], "TRUE"))
        {
            // 'extra ?? new ...', not a bare 'extra': Merge returns null when
            // the last entry is null, and BasicSetup is normally called with no
            // argument at all - so a bare 'extra' silently discarded the apikey
            // and server values above and handed the SDK null.
            var extraOpts = extra ?? new Dictionary<string, object?>();
            var liveOpts = ${apikeyLiveField};${serverLiveField}
            var mergedOpts = StructUtils.Merge(new List<object?>
            {
                // FIRST, so the generated fields below win: sdk-test-control.json's
                // test.client.options adds to the live client, it does not redirect it.
                TestRunner.LiveClientOptions(),
                liveOpts,
                extraOpts,
            });
            client = new ${Name}SDK(TestRunner.AtPath(Helpers.ToMapAny(mergedOpts)));
        }

        var live = Equals(env["${ENVVAR.live}"], "TRUE");
        return new EntityTestSetup
        {
            Client = client,
            Data = entityData,
            Idmap = idmapResolved,
            Env = env,
            Explain = Equals(env["${PROJUPPER}_TEST_EXPLAIN"], "TRUE"),
            Live = live,
            SyntheticOnly = live && !idmapOverridden,
            Now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
        };
    }
}
`)
  })
})


// The entity's file flow: each step moves content the model describes by
// size and seed, through the slot's handle, a binary field, or the raw body,
// and a read compares with what the flow wrote. Steps switched off are left
// out, as in a basic flow, and a write among them is named.
function fileFlowTest(model: any, entity: any, flow: any, ENVVAR: any): string {
  const Name = model.const.Name
  const cls = 'global::' + Name + 'Sdk.Entity.' + entityClassName(entity, entityCollection(model))
  const named = entitySlots(entity).filter((slot: any) => '' !== slot.name).length
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const writes = steps.some((step: any) => 'create' === step.o ||
    (step.f || []).some((file: any) => 'put' === file.dir))
  const ops = [...new Set(steps.map((step: any) => step.o))]
  const created = steps.some((step: any) => 'create' === step.o)
  const idfield = entityRecordIdField(entity)
  const lit = (v: any) => JSON.stringify(v)
  const content = (file: any) =>
    `TestRunner.FileContent(${lit(file.content)}, ${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ?
    `BinarySource.Bytes((byte[])${content(file)})` : `(string)${content(file)}`
  const handle = (file: any) => 0 === named ? 'Binary()' :
    `Binary(${'' === (file.action ?? '') ? 'null' : lit(file.action)})`
  const action = (file: any) => '' === (file.action ?? '') ? '' :
    `, ["$action"] = ${lit(file.action)}`

  const lines: string[] = []
  for (const step of steps) {
    const files: any[] = step.f || []
    const suffix = csVar('x' + (step.i?.suffix ?? '')).slice(1)
    const match = 'new Dictionary<string, object?> {' + Object.entries(step.m || {})
      .filter(([k]) => !k.endsWith('$'))
      .map(([k, v]) => ` [${lit(k)}] = ` + ('id' === k && created ?
        `StructUtils.GetProp(record, ${lit(idfield)})` :
        '*' === v ? lit(v) : `StructUtils.GetProp(setup.Idmap, ${lit(v)}) ?? StructUtils.GetProp(setup.Idmap, ${lit(k)})`) + ',')
      .join('') + ' }'
    const merged = (extra: string) => `Merge(${match}, new Dictionary<string, object?> { ${extra} })`

    lines.push(`
        // ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}`)

    if ('create' === step.o) {
      const create = 'create' + suffix
      lines.push(`        var ${create} = new Dictionary<string, object?>(
            Helpers.ToMapAny(StructUtils.GetPath(setup.Data, ${lit('new.' + entity.name + '.' +
        (step.i?.ref ?? entity.name + '_ref01'))})) ?? new Dictionary<string, object?>());`)
      for (const [k, v] of Object.entries(step.m || {})) {
        if (!k.endsWith('$')) lines.push(`        ${create}[${lit(k)}] = StructUtils.GetProp(setup.Idmap, ${lit(v)});`)
      }
      for (const file of files) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`        ${create}[${lit(key)}] = ${source(file)};`)
        if ('' !== (file.action ?? '')) lines.push(`        ${create}["$action"] = ${lit(file.action)};`)
      }
      lines.push(`        record = Helpers.ToMapAny(((${Name}EntityBase)client.${csharpAccessor(entity.Name)}().Create(${create}, null)!).Data())
            ?? new Dictionary<string, object?>();
        Assert.NotNull(StructUtils.GetProp(record, ${lit(idfield)}));
        own.Add(StructUtils.GetProp(record, "id"));
        moved += ${files.length};`)
      continue
    }

    if ('remove' === step.o) {
      lines.push(`        At(${match}).Remove(${match}, null);`)
      continue
    }

    for (const file of files) {
      const got = 'got' + suffix
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`        At(${match}).${handle(file)}.Put(${source(file)});`)
      }
      else if ('put' === file.dir && 'text' === file.content) {
        lines.push(`        if (setup.Live)
        {
            At(${match}).${cap(step.o)}(${merged(`["$body"] = ${source(file)}${action(file)}`)}, null);
        }`)
      }
      else if ('put' === file.dir) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`        At(${match}).${cap(step.o)}(${merged(`[${lit(key)}] = ${source(file)}${action(file)}`)}, null);`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`        if (!setup.Live)
        {
            Seed(${true === file.first ? 'new Dictionary<string, object?>()' : match}, ${lit(file.action ?? '')});
        }`)
        }
        lines.push(`        var ${got} = At(${match}).${handle(file)}.Bytes();`)
        lines.push(null == file.size ? `        Assert.True(0 < ${got}.Length);` :
          `        Assert.Equal((byte[])${content(file)}, ${got});
        Assert.Equal(${lit(fileContentDigest(file.content, file.size, file.seed))}, Sha256(${got}));`)
      }
      else {
        lines.push(`        if (setup.Live)
        {
            var ${got} = StructUtils.GetProp(((${Name}EntityBase)At(${match}).Load(${merged(action(file).replace(/^, /, ''))}, null)!).Data(), "$body") as string;
            ${null == file.size ? `Assert.False(string.IsNullOrEmpty(${got}));` :
          `Assert.Equal((string)${content(file)}, ${got});
            Assert.Equal(${lit(fileContentDigest(file.content, file.size, file.seed))}, Sha256(Encoding.Latin1.GetBytes(${got} ?? "")));`}
        }`)
      }
      // The mock keeps no text body: a text step runs live only.
      lines.push('text' === file.content ? `        if (setup.Live)
        {
            moved++;
        }
        else
        {
            offline++;
        }` : '        moved++;')
    }
  }

  return `
    // The ${flow.name}: each step moves content by the model's rule; a read
    // compares with what was written and with the model's own digest of it.
    [Fact]
    public void FileFlow()
    {
        var setup = ${entity.Name}BasicSetup(null);
        var _fmode = setup.Live ? "live" : "unit";
        foreach (var _op in new string[] { ${ops.map(lit).join(', ')} })
        {
            var (_shouldSkip, _) = TestRunner.IsControlSkipped("entityOp", "${entity.name}." + _op, _fmode);
            if (_shouldSkip)
            {
                return;
            }
        }
${writes ? `        if (setup.Live && Environment.GetEnvironmentVariable(${lit(LIVE_GETONLY_ENV)}) == "TRUE")
        {
            Console.WriteLine(${lit('skip: GET-only live run: the ' + flow.name + ' flow writes')});
            return;
        }
` : ''}        var client = setup.Client;
        var record = new Dictionary<string, object?>();
        var own = new List<object?>();
        var moved = 0;
        var offline = 0;

        static Dictionary<string, object?> Merge(Dictionary<string, object?> a, Dictionary<string, object?> b)
        {
            var merged = new Dictionary<string, object?>(a);
            foreach (var kv in b)
            {
                merged[kv.Key] = kv.Value;
            }
            return merged;
        }

        // Each step addresses its record afresh: a read of text replaces an entity's data.
        ${cls} At(Dictionary<string, object?> match)
        {
            var ent = (${cls})client.${csharpAccessor(entity.Name)}();
            ent.Data(Merge(record, match));
            ent.Match(match);
            return ent;
        }

        // The model's digest of what a read must return, independent of FileContent.
        static string Sha256(byte[] data) =>
            Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(data)).ToLowerInvariant();

        // Offline, a read of content the flow did not write reads what the mock is seeded
        // with: under the record it names, or the first by key, and under each the flow made.
        void Seed(Dictionary<string, object?> match, string slot)
        {
            object? first = match.GetValueOrDefault("id") ??
                StructUtils.KeysOf(StructUtils.GetPath(setup.Data, "existing.${entity.name}")).FirstOrDefault();
            var held = new Dictionary<string, object?>();
            foreach (var id in own.Append(first))
            {
                if (null != id)
                {
                    held[Convert.ToString(id, System.Globalization.CultureInfo.InvariantCulture) ?? ""] =
                        new Dictionary<string, object?>
                        {
                            ["" == slot ? "$body" : slot] = TestRunner.FileContent("bytes", 64, 0),
                        };
                }
            }
            client.Features.OfType<TestFeature>().FirstOrDefault()?.SeedSlots(new Dictionary<string, object?>
            {
                [${lit(entity.name)}] = held,
            });
        }
${lines.join('\n')}

${leftWrites(flow).map((text) => `        Console.WriteLine(${lit('file: ' + flow.name + ' ' + text)});\n`).join('')}        var fileLine = "file: ${flow.name} moved " + moved + " transfer(s), " + offline + " left to a live run";
        Console.WriteLine(fileLine);
        _out.WriteLine(fileLine);
    }
`
}


function cap(name: string): string {
  return name.charAt(0).toUpperCase() + name.slice(1)
}


const generateCreate: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = csVar(step.i.entvar ?? ref + '_ent')
  const datavar = csVar(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasDatvar = priorSteps.some((s: any) => {
    if ('create' === s.o) {
      const priorRef = s.i.ref ?? entity.name + '_ref01'
      const priorDatvar = csVar(s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? '')))
      return priorDatvar === datavar
    }
    return false
  })

  Content(`        // CREATE
`)
  if (needsEnt) {
    Content(`        var ${entvar} = client.${csharpAccessor(entity.Name)}();
`)
  }

  // Load data from test data file
  Content(`        ${hasDatvar ? '' : 'var '}${datavar} = Helpers.ToMapAny(StructUtils.GetProp(
            StructUtils.GetPath(setup.Data, StructUtils.Jt("new", "${entity.name}")),
            "${ref}"));
`)

  // Add match entries
  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`        ${datavar}!["${key}"] = setup.Idmap["${val}"];
`)
  }

  Content(`
        var ${datavar}Result = ${entvar}.Create(${datavar}, null);
        ${datavar} = Helpers.ToMapAny(${datavar}Result is IEntity ${datavar}Entity ? ${datavar}Entity.Data() : ${datavar}Result);
        Assert.True(${datavar} != null, "expected create result to be a map");
`)
  if (null != ctx.entity.id) {
    Content(`        Assert.True(${datavar}![${rid(ctx.entity)}] != null, "expected created entity to have an id");
`)
  }
}


const generateList: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = csVar(step.i.entvar ?? ref + '_ent')
  const matchvar = csVar(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const listvar = csVar(step.i.listvar ?? (ref + '_list' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`        // LIST
`)
  if (needsEnt) {
    Content(`        var ${entvar} = client.${csharpAccessor(entity.Name)}();
`)
  }

  // Generate match map
  const matchEntries = getMatchEntries(step)
  if (matchEntries.length === 0) {
    Content(`        var ${matchvar} = new Dictionary<string, object?>();
`)
  } else {
    Content(`        var ${matchvar} = new Dictionary<string, object?>
        {
`)
    // *_ENTID may not give a binding the live route does not take.
    const unrouted = liveUnrouted(entity, step, flow).map(([name]) => name)
    for (const [key, val] of matchEntries) {
      Content(unrouted.includes(key) ? `            ["${key}"] = StructUtils.GetProp(setup.Idmap, "${val}"),
` : `            ["${key}"] = setup.Idmap["${val}"],
`)
    }
    Content(`        };
`)
  }
  Content(liveFill(entity, step, matchvar, flow))

  Content(`
        var ${listvar}Result = ${entvar}.List(${matchvar}, null);
        var ${listvar} = ${listvar}Result as List<object?>;
        Assert.True(${listvar} != null,
            $"expected list result to be a list, got {${listvar}Result?.GetType()}");
`)

  // Handle validators from step.v
  const allSteps = Object.values(flowSteps(flow)) as any[]
  if (step.v) {
    for (const validator of step.v) {
      const validRef = validator.def?.ref
      const hasRefData = validRef && allSteps.some((s: any) => 'create' === s.o &&
        ((s.i.ref ?? entity.name + '_ref01') === validRef))

      if ('ItemExists' === validator.apply && hasRefData) {
        const refDataVar = csVar(validRef + '_data')
        Content(`
        var ${listvar}Found = StructUtils.Select(
            TestRunner.EntityListToData(${listvar}!),
            new Dictionary<string, object?> { [${rid(entity)}] = ${refDataVar}![${rid(entity)}] });
        Assert.False(StructUtils.IsEmpty(${listvar}Found),
            "expected to find created entity in list");
`)
      } else if ('ItemNotExists' === validator.apply && hasRefData) {
        const refDataVar = csVar(validRef + '_data')
        Content(`
        var ${listvar}NotFound = StructUtils.Select(
            TestRunner.EntityListToData(${listvar}!),
            new Dictionary<string, object?> { [${rid(entity)}] = ${refDataVar}![${rid(entity)}] });
        Assert.True(StructUtils.IsEmpty(${listvar}NotFound),
            "expected removed entity to not be in list");
`)
      }
    }
  }
}


const generateUpdate: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = csVar(step.i.entvar ?? ref + '_ent')
  const datavar = csVar(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))
  const resdatavar = csVar(step.i.resdatavar ?? (ref + '_resdata' + (step.i.suffix ?? '')))
  const markdefvar = csVar(step.i.markdefvar ?? (ref + '_markdef' + (step.i.suffix ?? '')))
  const srcdatavar = csVar(step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasEntIdU = null != entity.id

  Content(`        // ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`        var ${entvar} = client.${csharpAccessor(entity.Name)}();
`)
  }
  Content(`        var ${datavar}Up = new Dictionary<string, object?>
        {
`)
  if (hasEntIdU) {
    Content(`            ["id"] = ${srcdatavar}![${rid(entity)}],
`)
  }

  // Add data entries from step.d
  if (step.d) {
    const dataEntries = Object.entries(step.d).filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    for (const [key] of dataEntries) {
      Content(`            ["${key}"] = setup.Idmap["${key}"],
`)
    }
  }

  Content(`        };
`)
  Content(parentMatch(step, `${datavar}Up`, entity, hasEntIdU ? srcdatavar : undefined))

  // Handle TextFieldMark spec
  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        const fieldname = step.i.textfield
        const fieldvalue = spec.def?.mark ?? `Mark01-${ref}`
        Content(`
        var ${markdefvar}Name = "${fieldname}";
        var ${markdefvar}Value = $"${fieldvalue}_{setup.Now}";
        ${datavar}Up[${markdefvar}Name] = ${markdefvar}Value;
`)
      }
    }
  }

  Content(`
        var ${resdatavar}Result = ${entvar}.${step.o[0].toUpperCase() + step.o.slice(1)}(${datavar}Up, null);
        var ${resdatavar} = Helpers.ToMapAny(${resdatavar}Result is IEntity ${resdatavar}Entity ? ${resdatavar}Entity.Data() : ${resdatavar}Result);
        Assert.True(${resdatavar} != null, "expected ${step.o} result to be a map");
`)
  if (hasEntIdU) {
    Content(sameId(liveRepeatsId(entity), `StructUtils.GetProp(${resdatavar}, ${rid(entity)})`, `${datavar}Up["id"]`,
      'expected ' + step.o + ' result id to match'))
  }

  // Assert TextFieldMark
  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        Content(`        Assert.True(Equals(${resdatavar}![${markdefvar}Name], ${markdefvar}Value),
            $"expected {${markdefvar}Name} to be updated, got {${resdatavar}[${markdefvar}Name]}");
`)
      }
    }
  }
}


const generateLoad: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = csVar(step.i.entvar ?? ref + '_ent')
  const matchvar = csVar(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const datavar = csVar(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))
  const srcdatavar = csVar(step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const hasEntVar = priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  // Check if srcdatavar was declared by a prior create step or preamble
  const flowHasCreate = Object.values(flowSteps(flow)).some((s: any) => (s as any).o === 'create')
  const preambleRef = entity.name + '_ref01'
  const hasSrcData = (!flowHasCreate && srcdatavar === csVar(preambleRef + '_data')) ||
    priorSteps.some((s: any) => {
      if ('create' === s.o) {
        const priorRef = s.i.ref ?? entity.name + '_ref01'
        const priorDatvar = csVar(s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? '')))
        return priorDatvar === srcdatavar
      }
      return false
    })

  const hasEntId = null != entity.id

  Content(`        // LOAD
`)
  if (!hasEntVar) {
    Content(`        var ${entvar} = client.${csharpAccessor(entity.Name)}();
`)
  }
  if (!hasSrcData && (hasEntId || flowLoadReadsRecord(entity, step))) {
    Content(`        var ${srcdatavar}Raw = StructUtils.Items(
            Helpers.ToMapAny(StructUtils.GetPath(setup.Data, "existing.${entity.name}")));
        var ${srcdatavar} = ${srcdatavar}Raw.Count > 0
            ? Helpers.ToMapAny(${srcdatavar}Raw[0][1])
            : null;
`)
  }
  if (hasEntId) {
    Content(`        var ${matchvar} = new Dictionary<string, object?>
        {
            ["id"] = ${srcdatavar}![${rid(entity)}],
        };
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}        var ${datavar}Loaded = ${entvar}.Load(${matchvar}, null);
        var ${datavar}LoadResult = Helpers.ToMapAny(${datavar}Loaded is IEntity ${datavar}LoadedEntity ? ${datavar}LoadedEntity.Data() : ${datavar}Loaded);
        Assert.True(${datavar}LoadResult != null, "expected load result to be a map");
${sameId(liveLoadComparesId(entity, flow), `StructUtils.GetProp(${datavar}LoadResult, ${rid(entity)})`,
  `StructUtils.GetProp(${srcdatavar}, ${rid(entity)})`, 'expected load result id to match')}`)
  }
  else {
    Content(`        var ${matchvar} = new Dictionary<string, object?>();
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}        var ${datavar}Loaded = ${entvar}.Load(${matchvar}, null);
        Assert.True(${datavar}Loaded != null, "expected load result to be non-null");
`)
  }
}


const generateRemove: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = csVar(step.i.entvar ?? ref + '_ent')
  const matchvar = csVar(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const srcdatavar = csVar(step.i.srcdatavar ?? (ref + '_data'))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`        // REMOVE
`)
  if (needsEnt) {
    Content(`        var ${entvar} = client.${csharpAccessor(entity.Name)}();
`)
  }
  // Always match the prior-created entity by id to avoid mock-order flakes.
  Content(`        var ${matchvar} = new Dictionary<string, object?>
        {
            ["id"] = ${srcdatavar}![${rid(entity)}],
        };
${parentMatch(step, matchvar, entity, srcdatavar)}`)
  const checked = flowRemoveChecked(entity, step)
  if (checked) {
    Content(`        if (!setup.Live)
        {
            Assert.True(TestRunner.LiveSameId(StructUtils.GetProp(Helpers.ToMapAny(((IEntity)${entvar}.Load(${matchvar}, null)!).Data()), ${rid(entity)}), StructUtils.GetProp(${srcdatavar}, ${rid(entity)})), "the record loads before remove");
        }
`)
  }
  Content(`        ${entvar}.Remove(${matchvar}, null);
`)
  if (checked) {
    Content(`        if (!setup.Live)
        {
            var ${matchvar}Gone = false;
            try
            {
                ${entvar}.Load(${matchvar}, null);
            }
            catch (Exception err)
            {
                ${matchvar}Gone = err is ${ctx.model.const.Name}Error ${matchvar}Err && ${matchvar}Err.NotFound;
            }
            Assert.True(${matchvar}Gone, "the removed record must not load");
        }
`)
  }
}


// The record field the entity's identity is read from, as a C# string.
function rid(entity: any): string {
  return JSON.stringify(entityRecordIdField(entity))
}


const LIVE_PACE = `        if (setup.Live)
        {
            TestRunner.LivePace();
        }
`


// A result's identity matches the one asked for, live only as the live
// entity harness compares it.
function sameId(compares: boolean, result: string, expected: string, message: string): string {
  const check = `Assert.True(TestRunner.LiveSameId(${result}, ${expected}), ${JSON.stringify(message)});`
  return !compares ? `        if (!setup.Live)
        {
            ${check}
        }
` : `        ${check}
`
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  const field = entityRecordIdField(entity)
  return 'id' === field ? '' : `
        if (entityData.TryGetValue("existing", out var fixtureExisting) &&
            fixtureExisting is Dictionary<string, object?> fixtureEntities &&
            fixtureEntities.TryGetValue(${JSON.stringify(entity.name)}, out var fixtureRecords) &&
            fixtureRecords is Dictionary<string, object?> fixtureMap)
        {
            foreach (var fixtureRec in fixtureMap.Values)
            {
                if (fixtureRec is Dictionary<string, object?> fixtureRecMap &&
                    fixtureRecMap.TryGetValue("id", out var fixtureId) && fixtureId != null)
                {
                    fixtureRecMap[${JSON.stringify(field)}] = fixtureRecMap["id"];
                }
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
  return 0 === fills.length + omit.length ? '' : `        if (setup.Live)
        {
${fills.map(([k, ex]) => `            ${matchvar}[${JSON.stringify(k)}] = ${formatCsValue(ex)};\n`).join('')}${liveOmit(omit, matchvar, '            ')}        }
`
}


// A binding the live route does not take is sent only as *_ENTID gives it.
function liveOmit(omit: [string, string][], matchvar: string, indent: string): string {
  return omit.map(([name, key]) =>
    `${indent}if (setup.SyntheticOnly || StructUtils.GetProp(setup.Idmap, ${JSON.stringify(key)}) == null)
${indent}{
${indent}    ${matchvar}.Remove(${JSON.stringify(name)});
${indent}}
`).join('')
}


function parentMatch(step: any, matchvar: string, entity?: any, srcdatavar?: string): string {
  const own = null == srcdatavar ? [] : flowOwnIdParams(entity, step)
  return Object.entries(step.m || {})
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    .map(([key, val]: any) => own.includes(key) ?
      `        ${matchvar}["${key}"] = StructUtils.GetProp(${srcdatavar}, "${key}") ?? StructUtils.GetProp(${srcdatavar}, ${rid(entity)});
` : `        ${matchvar}["${key}"] = StructUtils.GetProp(setup.Idmap, "${key}") ?? StructUtils.GetProp(setup.Idmap, "${val}");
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
    return parentMatch(step, matchvar) + (0 === own.length ? '' : `        if (!setup.Live)
        {
${own.map((arg, i) => `            if (StructUtils.GetProp(${srcdatavar}, "${arg.field}") is System.IConvertible own${i})
            {
                ${matchvar}["${arg.name}"] = own${i};
            }
`).join('')}        }
`)
  }
  return route.args.map((arg) => {
    const bound = arg.idmap.map((key) => `StructUtils.GetProp(setup.Idmap, "${key}")`).join(' ?? ')
    const own = `StructUtils.GetProp(${srcdatavar}, "${arg.field}")`
    return `        ${matchvar}["${arg.name}"] = ${null == arg.field ? bound :
      `${own} is System.IConvertible ? ${own} : ${bound}`};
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
function failureTests(Name: string, entity: ModelEntity, hasList: boolean): string {
  const Entity = entity.Name
  const map = (body: string) => 'new Dictionary<string, object?> { ' + body + ' }'
  let out = ''

  if (hasList) {
    out += `    private sealed class FailHook : BaseFeature
    {
        public int Unexpected;

        public FailHook()
        {
            Name = "failhook";
            Version = "0.0.1";
            Active = true;
        }

        public override void PreSpec(Context ctx) =>
            throw new Exception("${entity.name} hook failed");

        public override void PreUnexpected(Context ctx) => Unexpected++;
    }

    [Fact]
    public async Task StreamError()
    {
        var offline = ${map('["net"] = ' + map('["offline"] = true'))};
        var err = await Assert.ThrowsAnyAsync<Exception>(async () =>
        {
            await foreach (var _ in ${Name}SDK.TestSDK(offline, null).${csharpAccessor(Entity)}().Stream("list", null, null)) { }
        });
        Assert.Contains("offline", err.Message);

        await foreach (var _ in ${Name}SDK.TestSDK(offline, null).${csharpAccessor(Entity)}().Stream("list", null,
            ${map('["ctrl"] = ' + map('["throw"] = false'))})) { }

        if (Fh.HasFeature("rbac"))
        {
            var denied = ${Name}SDK.TestSDK(null, TestRunner.AtPath(
                ${map('["feature"] = ' + map('["rbac"] = ' + map('["active"] = true, ["rules"] = ' +
                  map(`["${entity.name}.list"] = "nobody"`))))}));
            var denyerr = await Assert.ThrowsAnyAsync<${Name}Error>(async () =>
            {
                await foreach (var _ in denied.${csharpAccessor(Entity)}().Stream("list", null, null)) { }
            });
            Assert.Equal("rbac_denied", denyerr.Code);
        }
    }

    [Fact]
    public async Task StreamCtrl()
    {
        var explain = new Dictionary<string, object?>();
        var ctrl = new Dictionary<string, object?> { ["explain"] = explain };
        await foreach (var _ in ${Name}SDK.TestSDK(null, null).${csharpAccessor(Entity)}().Stream("list", null,
            ${map('["ctrl"] = ctrl')})) { }
        Assert.Equal(new[] { "explain" }, ctrl.Keys.ToArray());
        Assert.Same(explain, ctrl["explain"]);
        Assert.NotEmpty(explain);
    }

    [Fact]
    public void Unexpected()
    {
        var hook = new FailHook();
        var client = TestRunner.ExtendedClient(new Dictionary<string, object?>
        {
            ["feature"] = ${map('["test"] = ' + map('["active"] = true'))},
            ["extend"] = new List<object?> { hook },
        });

        var err = Assert.ThrowsAny<Exception>(() => client.${csharpAccessor(Entity)}().List(null, null));
        Assert.Contains("hook failed", err.Message);
        Assert.True(hook.Unexpected > 0);

        var fired = hook.Unexpected;
        client.${csharpAccessor(Entity)}().List(null, ${map('["throw"] = false')});
        Assert.True(hook.Unexpected > fired);
    }

`
  }

  const bad = invalidRequest(entity)
  if (null != bad) {
    const args = Object.entries(bad.args)
      .map(([k, v]) => '[' + JSON.stringify(k) + '] = ' + JSON.stringify(v)).join(', ')
    const Op = bad.op[0].toUpperCase() + bad.op.slice(1)
    out += `    [Fact]
    public void Validate()
    {
        if (!Fh.HasFeature("validate"))
        {
            Console.WriteLine("skip: feature not present in this SDK: validate");
            return;
        }
        var client = ${Name}SDK.TestSDK(null, TestRunner.AtPath(
            ${map('["feature"] = ' + map('["validate"] = ' + map('["active"] = true')))}));
        var err = Assert.ThrowsAny<${Name}Error>(() => client.${csharpAccessor(Entity)}().${Op}(
            ${map(args)}, null));
        Assert.Equal("validate_failed", err.Code);
    }

`
  }

  return out
}


export {
  TestEntity
}
