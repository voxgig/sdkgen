
import {
  KIT,
  Model,
  ModelEntity,
  nom,
  depluralize,
} from '@voxgig/apidef'

import {
  Content,
  File,
  cmp,
  snakify,
  isAuthActive,
  pointParts,
  pointSlash,
  pointPlaceholders,
  liveStrict,
  liveStrictNote,
  pointIsGraphql,
  graphqlDirectSkip,
  liveExampleIds,
  directPoint,
  liveQueryExamples,
  liveEntity,
  liveDirectGetOnly, liveExcludedLines, liveExcludedSummary, LIVE_GETONLY_ENV,
  liveDirectDiscovery,
  fact,
  optionPath,
  stringLiteral,
} from '@voxgig/sdkgen'

import { formatCsValue } from './utility_csharp'

import { LANG } from './Language_csharp'


const lit = (text: any): string => stringLiteral(LANG, String(text))


// Replace raw OpenAPI parameter names in path parts with model parameter
// names (mirrors TestDirect_go's normalizePathParams).
function normalizePathParams(
  parts: string[],
  params: any[],
  rename?: Record<string, string>
): string {
  return parts.map((part: string) => {
    return part.replace(/\{([^}]+)\}/g, (match: string, rawName: string) => {
      const snaked = snakify(rawName)
      const depluralized = depluralize(snaked)
      const param = params.find((p: any) =>
          p.n === snaked || p.n === depluralized) ||
        params.find((p: any) =>
          p.or === snaked || p.or === depluralized)
      if (param) return '{' + param.n + '}'

      if (rename) {
        for (const [origCamel, renamedTo] of Object.entries(rename)) {
          if (renamedTo === rawName) {
            const origSnaked = snakify(origCamel)
            const origDepluralized = depluralize(origSnaked)
            const renamedParam = params.find(
              (p: any) => p.or === origSnaked || p.n === origSnaked ||
                p.or === origDepluralized || p.n === origDepluralized
            )
            if (renamedParam) return '{' + renamedParam.n + '}'
          }
        }
      }

      return match
    })
  }).join('/')
}


// A GET-only live run excludes a test needing an id that only a write gives.
function getOnlyKeysBlock(model: any, entity: any, test: string, keys: string[]): string {
  return liveDirectGetOnly(model, entity, test, keys).map((miss) =>
    `        if (setup.Live && Environment.GetEnvironmentVariable(${formatCsValue(LIVE_GETONLY_ENV)}) == "TRUE"
            && StructUtils.GetProp(setup.Idmap, ${formatCsValue(miss.key)}) == null)
        {
            Console.WriteLine(${formatCsValue(liveExcludedLines({ excluded: [miss] })[0])});
            Console.WriteLine(${formatCsValue('skip: ' + liveExcludedSummary({ excluded: [miss] }))});
            return;
        }
`).join('')
}


const TestDirect = cmp(function TestDirect(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)

  const Name = model.const.Name
  const ENVVAR = fact(model.main[KIT], 'env')

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n            [${lit(ENVVAR.apikey)}] = "",${authSecret ? `\n            [${lit(ENVVAR.secret)}] = "",` : ''}`
    : ''
  const apikeyLiveField = authActive ? `
            foreach (var _kv in TestRunner.Credential(env[${lit(ENVVAR.apikey)}]${authSecret ? `, env[${lit(ENVVAR.secret)}]` : ''}))
            {
                liveOpts[_kv.Key] = _kv.Value;
            }` : ''

  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: makeOptions raises rather than
  // request a URL with a literal `{account_id}` in it. So the live suite
  // takes them from the environment the same way it takes the apikey.
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n            [${lit(ENVVAR.server[v.name])}] = ${lit(v.dflt)},`).join('')
  const serverLiveField = 0 === svars.length ? '' : `
            TestRunner.Place(liveOpts, ${lit(optionPath(model, 'server.variable') ?? 'server.variable')}, new Dictionary<string, object?>
            {${svars
      .map((v: any) => `
                [${lit(v.name)}] = env[${lit(ENVVAR.server[v.name])}],`).join('')}
            });`

  const opnames = Object.keys(entity.op || {})
  const hasLoad = opnames.includes('load')
  const hasList = opnames.includes('list')

  if (!hasLoad && !hasList) {
    return
  }

  const loadOp = entity.op?.load
  const listOp = entity.op?.list

  // Get load point info
  const loadPoint = directPoint(entity, 'load')
  const loadPath = loadPoint ? normalizePathParams(pointParts(loadPoint), loadPoint?.g?.params || [], loadPoint?.r?.param) + pointSlash(loadPoint) : ''
  const allLoadParams = loadPoint?.g?.params || []
  // Only path params that actually appear in the URL template drive direct
  // path-param setup and URL-substitution asserts.
  const _pathPlaceholders = new Set<string>(pointPlaceholders(loadPoint))
  const _renameMap = (loadPoint?.r?.param || {}) as Record<string, string>
  const _renamedPlaceholders = new Set<string>()
  for (const ph of _pathPlaceholders) {
    _renamedPlaceholders.add(ph)
    for (const [orig, renamed] of Object.entries(_renameMap)) {
      if (renamed === ph) _renamedPlaceholders.add(orig)
    }
  }
  const loadParams = allLoadParams.filter((p: any) =>
    _renamedPlaceholders.has(p.n) || _renamedPlaceholders.has(p.or))

  // Get list point info
  const listPoint = directPoint(entity, 'list')
  const listPath = listPoint ? normalizePathParams(pointParts(listPoint), listPoint?.g?.params || [], listPoint?.r?.param) + pointSlash(listPoint) : ''
  const listParams = listPoint?.g?.params || []

  // Required query params with spec-provided examples - needed in live mode.
  const loadLiveQueryLines = liveQueryExamples(loadPoint)
    .map(([name, ex]) => `            query[${lit(name)}] = ${formatCsValue(ex)};`)
    .join('\n')

  // Path params with spec-provided examples - when ALL load params have
  // spec examples, prefer them over list-bootstrap in live mode.
  const loadAllHaveExamples =
    loadParams.length > 0 &&
    loadParams.every((p: any) => undefined !== p.ex && null !== p.ex)
  const loadExampleLines = loadAllHaveExamples
    ? loadParams.map((p: any) =>
      `            pathParams[${lit(p.n)}] = ${formatCsValue(p.ex)};`).join('\n')
    : ''

  const entidEnvVar = ENVVAR.entid[entity.name]

  const exampleIds = liveExampleIds(entity)
  const listLiveQueryLines = liveQueryExamples(listPoint)
    .map(([name, ex]) => `            query[${lit(name)}] = ${formatCsValue(ex)};\n`).join('')

  File({ name: entity.Name + 'DirectTest.' + target.ext }, () => {

    Content(`// ${entity.name} direct API tests (generated from the API model).

using System.Text.Json;

using Voxgig.Struct;
using Xunit;

namespace ${Name}Sdk.Test;

public class ${entity.Name}DirectTest
{
${liveStrictNote(liveStrict(model, target.name), '//', '    ')}
    private const bool LIVE_STRICT = ${liveStrict(model, target.name)};

`)

    // Generate list test first (load needs list results in live mode)
    if (hasList && pointIsGraphql(listPoint)) {
      Content(`    [Fact(Skip = ${lit(graphqlDirectSkip('list', entity.name))})]
    public void DirectList()
    {
    }

`)
    }
    else if (hasList && listPoint) {
      // Build live params for list
      const listLiveParams = listParams.map((p: any) => {
        const key = p.n === 'id'
          ? entity.name + '01'
          : p.n.replace(/_id$/, '') + '01'
        return { name: p.n, key }
      })

      const listLiveIdKeys = listParams.length > 0
        ? listLiveParams.map((lp: any) => lp.key)
        : []
      const listSkipBlock = getOnlyKeysBlock(model, entity, 'direct-list-' + entity.name, listLiveIdKeys) +
        (listLiveIdKeys.length > 0
        ? `        if (setup.Live)
        {
            foreach (var _liveKey in new[] { ${listLiveIdKeys.map((k: string) => `${lit(k)}`).join(', ')} })
            {
                if (StructUtils.GetProp(setup.Idmap, _liveKey) == null)
                {
                    TestRunner.LiveMiss(LIVE_STRICT, "Live test blocked: needs " + _liveKey + " via ${entidEnvVar}");
                    return;
                }
            }
        }
`
        : '')

      Content(`    [Fact]
    public void DirectList()
    {
        var setup = ${entity.Name}DirectSetup(new List<object?>
        {
            new Dictionary<string, object?> { ["id"] = "direct01" },
            new Dictionary<string, object?> { ["id"] = "direct02" },
        });
        var _mode = setup.Live ? "live" : "unit";
        var (_shouldSkip, _) = TestRunner.IsControlSkipped(
            "direct", "direct-list-${entity.name}", _mode);
        if (_shouldSkip)
        {
            return; // skipped via sdk-test-control.json
        }
${listSkipBlock}        if (setup.Live)
        {
            TestRunner.LivePace();
        }
        var client = setup.Client;

`)

      if (listParams.length > 0 || '' !== listLiveQueryLines) {
        Content(`        var pathParams = new Dictionary<string, object?>();
        var query = new Dictionary<string, object?>();
${listLiveQueryLines ? '        if (setup.Live)\n        {\n' + listLiveQueryLines + '        }\n' : ''}`)
        listLiveParams.forEach((lp: any, i: number) => {
          const placeholder = 'direct0' + (i + 1)
          Content(`        if (setup.Live)
        {
            pathParams[${lit(lp.name)}] = setup.Idmap[${lit(lp.key)}];
        }
        else
        {
            pathParams[${lit(lp.name)}] = ${lit(placeholder)};
        }
`)
        })
        Content(`
        var result = client.Direct(new Dictionary<string, object?>
        {
            ["path"] = ${lit(listPath)},
            ["method"] = "GET",
            ["params"] = pathParams,
            ["query"] = query,
        });
`)
      } else {
        Content(`
        var result = client.Direct(new Dictionary<string, object?>
        {
            ["path"] = ${lit(listPath)},
            ["method"] = "GET",
            ["params"] = new Dictionary<string, object?>(),
        });
`)
      }

      Content(`        if (setup.Live)
        {
            if (!TestRunner.LiveOk(result))
            {
                TestRunner.LiveMiss(LIVE_STRICT, "Live list failed: " + TestRunner.LiveDescribe(result));
                return;
            }
            if (TestRunner.LiveList(result["data"]) == null)
            {
                TestRunner.LiveMiss(LIVE_STRICT, "Live list returned no list: " + TestRunner.LiveDescribe(result));
                return;
            }
        }
        else
        {
            Assert.True(Equals(result["ok"], true),
                $"expected ok to be true, got {result.GetValueOrDefault("err")}");
            Assert.Equal(200, Helpers.ToInt(result["status"]));
        }

        if (!setup.Live)
        {
            var dataList = result["data"] as List<object?>;
            Assert.True(dataList != null, "expected data to be a list");
            Assert.Equal(2, dataList!.Count);
            Assert.Equal(setup.Body, result.GetValueOrDefault("text") as string);

            Assert.True(setup.Calls.Count == 1,
                $"expected 1 call, got {setup.Calls.Count}");
`)

      if (listParams.length > 0) {
        Content(`            var call = setup.Calls[0];
            var init = call["init"] as Dictionary<string, object?>;
            Assert.Equal("GET", init?["method"]);
            var url = call["url"] as string ?? "";
`)
        for (let i = 0; i < listParams.length; i++) {
          Content(`            Assert.Contains("direct0${i + 1}", url);
`)
        }
      }

      Content(`        }
    }

`)
    }

    // Generate load test - in live mode, first list to get a real entity ID
    if (hasLoad && pointIsGraphql(loadPoint)) {
      Content(`    [Fact(Skip = ${lit(graphqlDirectSkip('load', entity.name))})]
    public void DirectLoad()
    {
    }

`)
    }
    else if (hasLoad && loadPoint) {
      const discovery = liveDirectDiscovery(entity, loadParams, listPoint)
      const ancestorParams = loadParams.filter((p: any) => p.n !== discovery?.param)

      const liveKey = (p: any) => p.n === 'id' ? entity.name + '01' : p.n.replace(/_id$/, '') + '01'
      let loadLiveIdKeys: string[] = []
      if (loadParams.length > 0 && !loadAllHaveExamples) {
        loadLiveIdKeys = [...new Set<string>((discovery ?
          [...listParams, ...ancestorParams] : loadParams).map(liveKey))]
      }
      const loadSkipBlock = getOnlyKeysBlock(model, entity, 'direct-load-' + entity.name, loadLiveIdKeys) +
        (loadLiveIdKeys.length > 0
        ? `        if (setup.Live)
        {
            foreach (var _liveKey in new[] { ${loadLiveIdKeys.map(k => `${lit(k)}`).join(', ')} })
            {
                if (StructUtils.GetProp(setup.Idmap, _liveKey) == null)
                {
                    TestRunner.LiveMiss(LIVE_STRICT, "Live test blocked: needs " + _liveKey + " via ${entidEnvVar}");
                    return;
                }
            }
        }
`
        : '')

      Content(`    [Fact]
    public void DirectLoad()
    {
        var setup = ${entity.Name}DirectSetup(
            new Dictionary<string, object?> { ["id"] = "direct01" });
        var _mode = setup.Live ? "live" : "unit";
        var (_shouldSkip, _) = TestRunner.IsControlSkipped(
            "direct", "direct-load-${entity.name}", _mode);
        if (_shouldSkip)
        {
            return; // skipped via sdk-test-control.json
        }
${loadSkipBlock}        if (setup.Live)
        {
            TestRunner.LivePace();
        }
        var client = setup.Client;

`)

      const needsQuery = loadParams.length > 0 || loadLiveQueryLines !== ''
      if (needsQuery) {
        Content(`        var pathParams = new Dictionary<string, object?>();
        var query = new Dictionary<string, object?>();
`)

        Content(`        if (setup.Live)
        {
`)

        if (loadLiveQueryLines) {
          Content(loadLiveQueryLines + '\n')
        }

        if (loadAllHaveExamples) {
          Content(loadExampleLines + '\n')
        } else if (discovery) {
          Content(`            var listParams = new Dictionary<string, object?>();
`)
          for (const p of listParams) {
            const key = p.n === 'id'
              ? entity.name + '01'
              : p.n.replace(/_id$/, '') + '01'
            Content(`            listParams[${lit(p.n)}] = setup.Idmap[${lit(key)}];
`)
          }

          // The list sends the query its route requires, as direct-list does.
          const listQueryLines = liveQueryExamples(listPoint)
            .map(([name, ex]) => `            listQuery[${formatCsValue(name)}] = ${formatCsValue(ex)};\n`).join('')
          if ('' !== listQueryLines) {
            Content(`            var listQuery = new Dictionary<string, object?>();
` + listQueryLines)
          }

          Content(`            var listResult = client.Direct(new Dictionary<string, object?>
            {
                ["path"] = ${lit(listPath)},
                ["method"] = "GET",
                ["params"] = listParams,${'' === listQueryLines ? '' : `
                ["query"] = listQuery,`}
            });
            if (!TestRunner.LiveOk(listResult))
            {
                TestRunner.LiveMiss(LIVE_STRICT, "Live list discovery failed: " + TestRunner.LiveDescribe(listResult));
                return;
            }
            var listData = TestRunner.LiveList(listResult["data"]);
            if (listData == null)
            {
                TestRunner.LiveMiss(LIVE_STRICT, "Live list discovery returned no list: " + TestRunner.LiveDescribe(listResult));
                return;
            }
            if (listData.Count == 0)
            {
                TestRunner.LiveEmpty("The account has no ${entity.name} record to load");
                return;
            }
            var firstEnt = Helpers.ToMapAny(listData[0]);
            if (firstEnt == null || !firstEnt.TryGetValue(${lit(discovery.field)}, out var firstId) || firstId == null)
            {
                TestRunner.LiveMiss(LIVE_STRICT, "Live load blocked: discovery returned no usable identity");
                return;
            }
            pathParams[${lit(discovery.param)}] = firstId;
`)
          for (const p of ancestorParams) {
            Content(`            pathParams[${lit(p.n)}] = setup.Idmap[${lit(liveKey(p))}];
`)
          }
        } else if (loadParams.length > 0) {
          for (const p of loadParams) {
            Content(`            pathParams[${lit(p.n)}] = StructUtils.GetProp(setup.Idmap, ${lit(liveKey(p))});
`)
          }
        }

        if (loadParams.length > 0) {
          Content(`        }
        else
        {
`)
          for (let i = 0; i < loadParams.length; i++) {
            Content(`            pathParams[${lit(loadParams[i].n)}] = "direct0${i + 1}";
`)
          }
        }
        Content(`        }
`)
      }

      Content(`
        var result = client.Direct(new Dictionary<string, object?>
        {
            ["path"] = ${lit(loadPath)},
            ["method"] = "GET",
`)
      if (needsQuery) {
        Content(`            ["params"] = pathParams,
            ["query"] = query,
`)
      } else {
        Content(`            ["params"] = new Dictionary<string, object?>(),
`)
      }
      Content(`        });
        if (setup.Live)
        {
            if (!TestRunner.LiveOk(result))
            {
                TestRunner.LiveMiss(LIVE_STRICT, "Live load failed: " + TestRunner.LiveDescribe(result));
                return;
            }
            if (result["data"] == null)
            {
                TestRunner.LiveMiss(LIVE_STRICT, "Live load returned no data: " + TestRunner.LiveDescribe(result));
                return;
            }
        }
        else
        {
            Assert.True(Equals(result["ok"], true),
                $"expected ok to be true, got {result.GetValueOrDefault("err")}");
            Assert.Equal(200, Helpers.ToInt(result["status"]));
            Assert.NotNull(result["data"]);
        }

        if (!setup.Live)
        {
            if (result["data"] is Dictionary<string, object?> dataMap)
            {
                Assert.True(Equals(dataMap["id"], "direct01"),
                    $"expected data.id to be direct01, got {dataMap["id"]}");
            }
            Assert.Equal(setup.Body, result.GetValueOrDefault("text") as string);

            Assert.True(setup.Calls.Count == 1,
                $"expected 1 call, got {setup.Calls.Count}");
            var call = setup.Calls[0];
            var init = call["init"] as Dictionary<string, object?>;
            Assert.Equal("GET", init?["method"]);
            var url = call["url"] as string ?? "";
`)

      for (let i = 0; i < loadParams.length; i++) {
        Content(`            Assert.Contains("direct0${i + 1}", url);
`)
      }

      Content(`        }
    }

`)
    }

    Content(`    private class ${entity.Name}DirectSetupResult
    {
        public ${Name}SDK Client = null!;
        public List<Dictionary<string, object?>> Calls = new();
        public bool Live;
        public Dictionary<string, object?> Idmap = new();
        public string Body = "";
    }

    private static ${entity.Name}DirectSetupResult ${entity.Name}DirectSetup(object? mockres)
    {
        TestRunner.LoadEnvLocal();

        var calls = new List<Dictionary<string, object?>>();

        var env = TestRunner.EnvOverride(new Dictionary<string, object?>
        {
            [${lit(entidEnvVar)}] = new Dictionary<string, object?>(),
            [${lit(ENVVAR.live)}] = "FALSE",${apikeyEnvEntry}${serverEnvEntry}
        });

        var live = Equals(env[${lit(ENVVAR.live)}], "TRUE");

        if (live)
        {
            // sdk-test-control.json's test.client.options goes UNDER the
            // generated fields: it adds to the live client, it does not
            // redirect it, so the generated entries overwrite it here.
            var liveOpts = TestRunner.LiveClientOptions();${apikeyLiveField}${serverLiveField}
            var liveClient = new ${Name}SDK(TestRunner.AtPath(liveOpts));

            var idmap = new Dictionary<string, object?>();
            var entidRaw = env[${lit(entidEnvVar)}];
            if (entidRaw is string entidStr && entidStr.StartsWith('{'))
            {
                try
                {
                    var el = JsonSerializer.Deserialize<JsonElement>(entidStr);
                    idmap = StructRunner.ConvertElement(el)
                        as Dictionary<string, object?> ?? idmap;
                }
                catch (JsonException)
                {
                }
            }
            else if (entidRaw is Dictionary<string, object?> entidMap)
            {
                idmap = entidMap;
            }
${0 === exampleIds.length ? '' : `            // A path parameter's example stands in for an id *_ENTID does not give.
            idmap = new Dictionary<string, object?>(idmap);
${exampleIds.map(([key, ex]) => `            idmap.TryAdd(${lit(key)}, ${formatCsValue(ex)});
`).join('')}`}
            return new ${entity.Name}DirectSetupResult
            {
                Client = liveClient,
                Calls = calls,
                Live = true,
                Idmap = idmap,
            };
        }

        var mockdata = mockres ?? new Dictionary<string, object?> { ["id"] = "direct01" };
        var body = JsonSerializer.Serialize(mockdata);

        Func<string, Dictionary<string, object?>, Dictionary<string, object?>> mockFetch =
            (url, init) =>
            {
                calls.Add(new Dictionary<string, object?>
                {
                    ["url"] = url,
                    ["init"] = init,
                });
                return new Dictionary<string, object?>
                {
                    ["status"] = 200,
                    ["statusText"] = "OK",
                    ["headers"] = new Dictionary<string, object?>(),
                    ["json"] = (Func<object?>)(() => mockdata),
                    ["body"] = body,
                };
            };

        var client = new ${Name}SDK(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
            ["base"] = "http://localhost:8080",
            ["system"] = new Dictionary<string, object?>
            {
                ["fetch"] = mockFetch,
            },
        }));

        return new ${entity.Name}DirectSetupResult
        {
            Client = client,
            Calls = calls,
            Live = false,
            Idmap = new Dictionary<string, object?>(),
            Body = body,
        };
    }
}
`)
  })
})


export {
  TestDirect
}
