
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
  stringLiteral,
} from '@voxgig/sdkgen'

import { LANG } from './Language_java'


const lit = (text: any): string => stringLiteral(LANG, String(text))


// Replace raw OpenAPI parameter names in path parts with model parameter names.
// Path parts may have e.g. {subBreed} while model params use sub_breed.
// When a rename mapping exists (e.g. closureId -> id), path parts contain the
// renamed form {id} but params still use the original name closure_id.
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


function javaLiteral(v: any): string {
  if (null == v) return 'null'
  if ('boolean' === typeof v) return String(v)
  if ('number' === typeof v) {
    if (Number.isInteger(v) && (v > 2147483647 || v < -2147483648)) {
      return String(v) + 'L'
    }
    return String(v)
  }
  return JSON.stringify(String(v))
}


// A GET-only live run excludes a test needing an id that only a write gives.
function getOnlyKeysBlock(model: any, entity: any, test: string, keys: string[]): string {
  return liveDirectGetOnly(model, entity, test, keys).map((miss) =>
    `    if (setup.live && "TRUE".equals(System.getenv(${javaLiteral(LIVE_GETONLY_ENV)}))
        && setup.idmap.get(${javaLiteral(miss.key)}) == null) {
      System.out.println(${javaLiteral(liveExcludedLines({ excluded: [miss] })[0])});
      Assumptions.abort(${javaLiteral(liveExcludedSummary({ excluded: [miss] }))});
    }
`).join('')
}


const TestDirect = cmp(function TestDirect(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)
  const javapackage: string = props.javapackage

  const ENVVAR = fact(model.main[KIT], 'env')
  const SDK = model.const.Name + 'SDK'

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret


  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: MakeOptions throws rather than
  // request a URL with a literal `{account_id}` in it. Taken from the
  // environment, the same way the apikey is.
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `    envm.put(${lit(ENVVAR.server[v.name])}, ${JSON.stringify(v.dflt)});\n`).join('')
  const serverLiveField = 0 === svars.length ? '' :
    `      Map<String, Object> serveropt = new LinkedHashMap<>();\n` +
    svars.map((v: any) =>
      `      serveropt.put(${lit(v.name)}, env.get(${lit(ENVVAR.server[v.name])}));\n`).join('') +
    `      mergedOpts.put("server", jm("variable", serveropt));\n`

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
  // Only path params that actually appear in the URL template drive
  // direct-test path-param setup and URL-substitution asserts.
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

  // Required query params with spec-provided examples — needed in live mode.
  const loadLiveQueryLines = liveQueryExamples(loadPoint)
    .map(([name, ex]) => `      query.put(${lit(name)}, ${javaLiteral(ex)});`)
    .join('\n')

  // Path params with spec-provided examples — when ALL load params have
  // spec examples, prefer them over list-bootstrap.
  const loadAllHaveExamples =
    loadParams.length > 0 &&
    loadParams.every((p: any) => undefined !== p.ex && null !== p.ex)
  const loadExampleLines = loadAllHaveExamples
    ? loadParams.map((p: any) => `      params.put(${lit(p.n)}, ${javaLiteral(p.ex)});`).join('\n')
    : ''

  // Build the ENTID env var name for this entity
  const entidEnvVar = ENVVAR.entid[entity.name]

  const exampleIds = liveExampleIds(entity)
  const listLiveQueryLines = liveQueryExamples(listPoint)
    .map(([name, ex]) => `      query.put(${lit(name)}, ${javaLiteral(ex)});\n`).join('')

  File({ name: entity.Name + 'DirectTest.' + target.ext }, () => {

    Content(`package ${javapackage}.sdktest;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.BiFunction;
import java.util.function.Supplier;

import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.Test;

import ${javapackage}.core.Helpers;
import ${javapackage}.core.${SDK};
import ${javapackage}.utility.Json;
import ${javapackage}.utility.struct.Struct;

@SuppressWarnings({"unchecked", "unused"})
public class ${entity.Name}DirectTest {

${liveStrictNote(liveStrict(model, target.name), '//', '  ')}
  static final boolean LIVE_STRICT = ${liveStrict(model, target.name)};

  static boolean liveOk(Map<String, Object> result) {
    int status = Helpers.toInt(result.get("status"));
    return result.get("err") == null && Boolean.TRUE.equals(result.get("ok"))
        && status >= 200 && status < 300;
  }

  static Map<String, Object> jm(Object... kv) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i < kv.length - 1; i += 2) {
      out.put(String.valueOf(kv[i]), kv[i + 1]);
    }
    return out;
  }

`)

    // Generate list test first (load needs list results in live mode)
    if (hasList && pointIsGraphql(listPoint)) {
      Content(`  @Test
  public void directList${entity.Name}() {
    Assumptions.assumeTrue(false, ${lit(graphqlDirectSkip('list', entity.name))});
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
        ? `    if (setup.live) {
      for (String liveKey : new String[] { ${listLiveIdKeys.map((k: string) => `${lit(k)}`).join(', ')} }) {
        if (setup.idmap.get(liveKey) == null) {
          RunnerSupport.liveMiss(LIVE_STRICT, "Live test blocked: needs " + liveKey + " via ${entidEnvVar}");
        }
      }
    }
`
        : '')

      Content(`  @Test
  public void directList${entity.Name}() {
    List<Object> mockres = new ArrayList<>();
    mockres.add(jm("id", "direct01"));
    mockres.add(jm("id", "direct02"));
    DirectSetup setup = directSetup(mockres);
    String mode = setup.live ? "live" : "unit";
    String reason = RunnerSupport.skipReason("direct", "direct-list-${entity.name}", mode);
    Assumptions.assumeTrue(reason == null,
        reason == null || "".equals(reason)
            ? "skipped via sdk-test-control.json" : reason);
${listSkipBlock}    if (setup.live) {
      RunnerSupport.livePace();
    }
    ${SDK} client = setup.client;

`)

      if (listParams.length > 0 || '' !== listLiveQueryLines) {
        Content(`    Map<String, Object> params = new LinkedHashMap<>();
    Map<String, Object> query = new LinkedHashMap<>();
${listLiveQueryLines ? '    if (setup.live) {\n' + listLiveQueryLines + '    }\n' : ''}`)
        listLiveParams.forEach((lp: any, i: number) => {
          const placeholder = 'direct0' + (i + 1)
          Content(`    if (setup.live) {
      params.put(${lit(lp.name)}, setup.idmap.get(${lit(lp.key)}));
    }
    else {
      params.put(${lit(lp.name)}, ${lit(placeholder)});
    }
`)
        })
        Content(`
    Map<String, Object> result = client.direct(jm(
        "path", ${lit(listPath)},
        "method", "GET",
        "params", params,
        "query", query));
`)
      } else {
        Content(`
    Map<String, Object> result = client.direct(jm(
        "path", ${lit(listPath)},
        "method", "GET",
        "params", new LinkedHashMap<>()));
`)
      }

      Content(`    if (setup.live) {
      if (!liveOk(result)) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live list failed: " + RunnerSupport.liveDescribe(result));
      }
      if (RunnerSupport.liveList(result.get("data")) == null) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live list returned no list: " + RunnerSupport.liveDescribe(result));
      }
    }
    else {
      assertEquals(true, result.get("ok"), "expected ok to be true");
      assertEquals(200, Helpers.toInt(result.get("status")), "expected status 200");
    }

    if (!setup.live) {
      assertTrue(result.get("data") instanceof List,
          "expected data to be an array, got " + result.get("data"));
      assertEquals(2, ((List<Object>) result.get("data")).size(), "expected 2 items");
      assertEquals(setup.body, result.get("text"), "expected text to be the body sent");

      assertEquals(1, setup.calls.size(), "expected 1 call");
`)

      if (listParams.length > 0) {
        Content(`      Map<String, Object> call = setup.calls.get(0);
      Map<String, Object> initMap = Helpers.toMapAny(call.get("init"));
      if (initMap != null) {
        assertEquals("GET", initMap.get("method"), "expected method GET");
      }
      String url = call.get("url") instanceof String ? (String) call.get("url") : "";
`)
        for (let i = 0; i < listParams.length; i++) {
          Content(`      assertTrue(url.contains("direct0${i + 1}"),
          "expected url to contain direct0${i + 1}, got " + url);
`)
        }
      }

      Content(`    }
  }

`)
    }

    // Generate load test - in live mode, first list to get a real entity ID
    if (hasLoad && pointIsGraphql(loadPoint)) {
      Content(`  @Test
  public void directLoad${entity.Name}() {
    Assumptions.assumeTrue(false, ${lit(graphqlDirectSkip('load', entity.name))});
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
        ? `    if (setup.live) {
      for (String liveKey : new String[] { ${loadLiveIdKeys.map(k => `${lit(k)}`).join(', ')} }) {
        if (setup.idmap.get(liveKey) == null) {
          RunnerSupport.liveMiss(LIVE_STRICT, "Live test blocked: needs " + liveKey + " via ${entidEnvVar}");
        }
      }
    }
`
        : '')

      Content(`  @Test
  public void directLoad${entity.Name}() {
    DirectSetup setup = directSetup(jm("id", "direct01"));
    String mode = setup.live ? "live" : "unit";
    String reason = RunnerSupport.skipReason("direct", "direct-load-${entity.name}", mode);
    Assumptions.assumeTrue(reason == null,
        reason == null || "".equals(reason)
            ? "skipped via sdk-test-control.json" : reason);
${loadSkipBlock}    if (setup.live) {
      RunnerSupport.livePace();
    }
    ${SDK} client = setup.client;

`)

      const needsQuery = loadParams.length > 0 || loadLiveQueryLines !== ''
      if (needsQuery) {
        Content(`    Map<String, Object> params = new LinkedHashMap<>();
    Map<String, Object> query = new LinkedHashMap<>();
`)

        Content(`    if (setup.live) {
`)

        if (loadLiveQueryLines) {
          Content(loadLiveQueryLines + '\n')
        }

        if (loadAllHaveExamples) {
          Content(loadExampleLines + '\n')
        } else if (discovery) {
          Content(`      Map<String, Object> listParams = new LinkedHashMap<>();
`)
          for (const p of listParams) {
            const key = p.n === 'id'
              ? entity.name + '01'
              : p.n.replace(/_id$/, '') + '01'
            Content(`      listParams.put(${lit(p.n)}, setup.idmap.get(${lit(key)}));
`)
          }

          // The list sends the query its route requires, as direct-list does.
          const listQueryLines = liveQueryExamples(listPoint)
            .map(([name, ex]) => `      listQuery.put(${JSON.stringify(name)}, ${javaLiteral(ex)});\n`).join('')
          if ('' !== listQueryLines) {
            Content(`      Map<String, Object> listQuery = new LinkedHashMap<>();
` + listQueryLines)
          }

          Content(`      Map<String, Object> listResult = client.direct(jm(
          "path", ${lit(listPath)},
          "method", "GET",
          "params", listParams${'' === listQueryLines ? '' : `,
          "query", listQuery`}));
      if (!liveOk(listResult)) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live list discovery failed: " + RunnerSupport.liveDescribe(listResult));
      }
      List<Object> listData = RunnerSupport.liveList(listResult.get("data"));
      if (listData == null) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live list discovery returned no list: " + RunnerSupport.liveDescribe(listResult));
      }
      if (listData.isEmpty()) {
        RunnerSupport.liveEmpty("The account has no ${entity.name} record to load");
      }
      Map<String, Object> firstEnt = Helpers.toMapAny(listData.get(0));
      if (firstEnt == null || firstEnt.get(${lit(discovery.field)}) == null) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live load blocked: discovery returned no usable identity");
      }
      params.put(${lit(discovery.param)}, firstEnt.get(${lit(discovery.field)}));
`)
          for (const p of ancestorParams) {
            Content(`      params.put(${lit(p.n)}, setup.idmap.get(${lit(liveKey(p))}));
`)
          }
        } else if (loadParams.length > 0) {
          for (const p of loadParams) {
            Content(`      params.put(${lit(p.n)}, setup.idmap.get(${lit(liveKey(p))}));
`)
          }
        }

        if (loadParams.length > 0) {
          Content(`    }
    else {
`)
          for (let i = 0; i < loadParams.length; i++) {
            Content(`      params.put(${lit(loadParams[i].n)}, "direct0${i + 1}");
`)
          }
        }
        Content(`    }
`)
      }

      if (needsQuery) {
        Content(`
    Map<String, Object> result = client.direct(jm(
        "path", ${lit(loadPath)},
        "method", "GET",
        "params", params,
        "query", query));
`)
      } else {
        Content(`
    Map<String, Object> result = client.direct(jm(
        "path", ${lit(loadPath)},
        "method", "GET",
        "params", new LinkedHashMap<>()));
`)
      }

      Content(`    if (setup.live) {
      if (!liveOk(result)) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live load failed: " + RunnerSupport.liveDescribe(result));
      }
      if (result.get("data") == null) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live load returned no data: " + RunnerSupport.liveDescribe(result));
      }
    }
    else {
      assertEquals(true, result.get("ok"), "expected ok to be true");
      assertEquals(200, Helpers.toInt(result.get("status")), "expected status 200");
      assertNotNull(result.get("data"), "expected data to be non-null");
    }

    if (!setup.live) {
      Map<String, Object> dataMap = Helpers.toMapAny(result.get("data"));
      if (dataMap != null) {
        assertEquals("direct01", dataMap.get("id"), "expected data.id to be direct01");
      }
      assertEquals(setup.body, result.get("text"), "expected text to be the body sent");

      assertEquals(1, setup.calls.size(), "expected 1 call");
      Map<String, Object> call = setup.calls.get(0);
      Map<String, Object> initMap = Helpers.toMapAny(call.get("init"));
      if (initMap != null) {
        assertEquals("GET", initMap.get("method"), "expected method GET");
      }
      String url = call.get("url") instanceof String ? (String) call.get("url") : "";
`)

      for (let i = 0; i < loadParams.length; i++) {
        Content(`      assertTrue(url.contains("direct0${i + 1}"),
          "expected url to contain direct0${i + 1}, got " + url);
`)
      }

      Content(`    }
  }

`)
    }

    Content(`  static class DirectSetup {
    ${SDK} client;
    List<Map<String, Object>> calls;
    boolean live;
    Map<String, Object> idmap;
    String body;
  }

  static DirectSetup directSetup(Object mockres) {
    RunnerSupport.loadEnvLocal();

    final List<Map<String, Object>> calls = new ArrayList<>();

    Map<String, Object> envm = new LinkedHashMap<>();
    envm.put(${lit(entidEnvVar)}, new LinkedHashMap<>());
    envm.put(${lit(ENVVAR.live)}, "FALSE");
${authActive ? `    envm.put(${lit(ENVVAR.apikey)}, "");\n` : ''}${authSecret ? `    envm.put(${lit(ENVVAR.secret)}, "");\n` : ''}${serverEnvEntry}    Map<String, Object> env = RunnerSupport.envOverride(envm);

    boolean live = "TRUE".equals(env.get(${lit(ENVVAR.live)}));

    DirectSetup setup = new DirectSetup();
    setup.calls = calls;

    if (live) {
      // sdk-test-control.json's test.client.options seeds the live
      // client; the generated fields below overwrite anything they name.
      Map<String, Object> mergedOpts =
          new LinkedHashMap<>(RunnerSupport.liveClientOptions());
${authActive ? `      mergedOpts.putAll(RunnerSupport.credential(env.get(${lit(ENVVAR.apikey)})${authSecret ? `, env.get(${lit(ENVVAR.secret)})` : ''}));\n` : ''}${serverLiveField}      setup.client = new ${SDK}(RunnerSupport.atPath(mergedOpts));
      setup.live = true;

      Map<String, Object> idmap = new LinkedHashMap<>();
      Object entidRaw = env.get(${lit(entidEnvVar)});
      if (entidRaw instanceof String && ((String) entidRaw).startsWith("{")) {
        Map<String, Object> parsed = Helpers.toMapAny(Json.parseOrNull((String) entidRaw));
        if (parsed != null) {
          idmap = parsed;
        }
      }
      else if (entidRaw instanceof Map) {
        idmap = (Map<String, Object>) entidRaw;
      }
${0 === exampleIds.length ? '' : `      // A path parameter's example stands in for an id *_ENTID does not give.
      idmap = new LinkedHashMap<>(idmap);
${exampleIds.map(([key, ex]) => `      idmap.putIfAbsent(${lit(key)}, ${javaLiteral(ex)});
`).join('')}`}      setup.idmap = idmap;
      return setup;
    }

    final Object mockdata = mockres != null ? mockres : jm("id", "direct01");
    final String body = Struct.jsonify(mockdata);
    BiFunction<String, Map<String, Object>, Map<String, Object>> mockFetch =
        (url, init) -> {
          calls.add(jm("url", url, "init", init));
          return jm(
              "status", 200,
              "statusText", "OK",
              "headers", new LinkedHashMap<>(),
              "json", (Supplier<Object>) () -> mockdata,
              "body", body);
        };

    setup.client = new ${SDK}(RunnerSupport.atPath(jm(
        "auth", jm("active", false),
        "base", "http://localhost:8080",
        "system", jm("fetch", mockFetch))));
    setup.live = false;
    setup.idmap = new LinkedHashMap<>();
    setup.body = body;
    return setup;
  }
}
`)
  })
})


export {
  TestDirect
}
