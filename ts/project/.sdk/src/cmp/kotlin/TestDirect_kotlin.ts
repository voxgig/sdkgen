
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

import { LANG } from './Language_kotlin'


const lit = (text: any): string => stringLiteral(LANG, String(text))


// Replace raw OpenAPI parameter names in path parts with model parameter names.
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


// Render a JSON value as a Kotlin literal for query examples.
function kotlinLiteral(v: any): string {
  if (null == v) return 'null'
  if ('number' === typeof v || 'boolean' === typeof v) return String(v)
  return JSON.stringify(String(v)).replace(/\$/g, '\\$')
}


// A GET-only live run excludes a test needing an id that only a write gives.
function getOnlyKeysBlock(model: any, entity: any, test: string, keys: string[]): string {
  return liveDirectGetOnly(model, entity, test, keys).map((miss) =>
    `    if (setup.live && "TRUE" == System.getenv(${kotlinLiteral(LIVE_GETONLY_ENV)})
        && setup.idmap[${kotlinLiteral(miss.key)}] == null) {
      println(${kotlinLiteral(liveExcludedLines({ excluded: [miss] })[0])})
      Assumptions.assumeTrue(false, ${kotlinLiteral(liveExcludedSummary({ excluded: [miss] }))})
    }
`).join('')
}


const TestDirect = cmp(function TestDirect(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)
  const kotlinpackage: string = props.kotlinpackage

  const ENVVAR = fact(model.main[KIT], 'env')
  const SDK = model.const.Name + 'SDK'

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars.map((v: any) =>
    `      envm[${kotlinLiteral(ENVVAR.server[v.name])}] = ${kotlinLiteral(v.dflt)}\n`).join('')
  const serverLiveField = 0 === svars.length ? '' :
    '        RunnerSupport.place(mergedOpts, ' +
      kotlinLiteral(optionPath(model, 'server.variable') ?? 'server.variable') + ', linkedMapOf<String, Any?>(' +
      svars.map((v: any) => kotlinLiteral(v.name) + ' to env[' + kotlinLiteral(ENVVAR.server[v.name]) + ']')
        .join(', ') + '))\n'

  const opnames = Object.keys(entity.op || {})
  const hasLoad = opnames.includes('load')
  const hasList = opnames.includes('list')

  if (!hasLoad && !hasList) {
    return
  }

  const loadOp = entity.op?.load
  const listOp = entity.op?.list

  const loadPoint = directPoint(entity, 'load')
  const loadPath = loadPoint ? normalizePathParams(pointParts(loadPoint), loadPoint?.g?.params || [], loadPoint?.r?.param) + pointSlash(loadPoint) : ''
  const allLoadParams = loadPoint?.g?.params || []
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

  const listPoint = directPoint(entity, 'list')
  const listPath = listPoint ? normalizePathParams(pointParts(listPoint), listPoint?.g?.params || [], listPoint?.r?.param) + pointSlash(listPoint) : ''
  const listParams = listPoint?.g?.params || []

  const loadLiveQueryLines = liveQueryExamples(loadPoint)
    .map(([name, ex]) => `      query[${lit(name)}] = ${kotlinLiteral(ex)}`)
    .join('\n')

  const loadAllHaveExamples =
    loadParams.length > 0 &&
    loadParams.every((p: any) => undefined !== p.ex && null !== p.ex)
  const loadExampleLines = loadAllHaveExamples
    ? loadParams.map((p: any) => `      params[${lit(p.n)}] = ${kotlinLiteral(p.ex)}`).join('\n')
    : ''

  const entidEnvVar = ENVVAR.entid[entity.name]

  const exampleIds = liveExampleIds(entity)
  const listLiveQueryLines = liveQueryExamples(listPoint)
    .map(([name, ex]) => `      query[${lit(name)}] = ${kotlinLiteral(ex)}\n`).join('')

  File({ name: entity.Name + 'DirectTest.' + target.ext }, () => {

    Content(`package ${kotlinpackage}.sdktest

import java.util.function.BiFunction
import java.util.function.Supplier

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions
import org.junit.jupiter.api.Test

import ${kotlinpackage}.core.Helpers
import ${kotlinpackage}.core.${SDK}
import ${kotlinpackage}.utility.Json
import ${kotlinpackage}.utility.struct.Struct

@Suppress("UNCHECKED_CAST", "UNUSED_VARIABLE")
class ${entity.Name}DirectTest {

${liveStrictNote(liveStrict(model, target.name), '//', '  ')}
  private val LIVE_STRICT = ${liveStrict(model, target.name)}

  private fun liveOk(result: Map<String, Any?>): Boolean {
    val status = Helpers.toInt(result["status"])
    return result["err"] == null && result["ok"] == true && status in 200..299
  }

`)

    if (hasList && pointIsGraphql(listPoint)) {
      Content(`  @Test
  fun directList${entity.Name}() {
    Assumptions.assumeTrue(false, ${lit(graphqlDirectSkip('list', entity.name))})
  }

`)
    }
    else if (hasList && listPoint) {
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
      for (liveKey in arrayOf<String>(${listLiveIdKeys.map((k: string) => `${lit(k)}`).join(', ')})) {
        if (setup.idmap[liveKey] == null) {
          RunnerSupport.liveMiss(LIVE_STRICT, "Live test blocked: needs " + liveKey + " via ${entidEnvVar}")
        }
      }
    }
`
        : '')

      Content(`  @Test
  fun directList${entity.Name}() {
    val mockres = mutableListOf<Any?>()
    mockres.add(jm("id", "direct01"))
    mockres.add(jm("id", "direct02"))
    val setup = directSetup(mockres)
    val mode = if (setup.live) "live" else "unit"
    val reason = RunnerSupport.skipReason("direct", "direct-list-${entity.name}", mode)
    Assumptions.assumeTrue(
      reason == null,
      if (reason == null || "" == reason) "skipped via sdk-test-control.json" else reason,
    )
${listSkipBlock}    if (setup.live) {
      RunnerSupport.livePace()
    }
    val client = setup.client

`)

      if (listParams.length > 0 || '' !== listLiveQueryLines) {
        Content(`    val params = linkedMapOf<String, Any?>()
    val query = linkedMapOf<String, Any?>()
${listLiveQueryLines ? '    if (setup.live) {\n' + listLiveQueryLines + '    }\n' : ''}`)
        listLiveParams.forEach((lp: any, i: number) => {
          const placeholder = 'direct0' + (i + 1)
          Content(`    if (setup.live) {
      params[${lit(lp.name)}] = setup.idmap[${lit(lp.key)}]
    } else {
      params[${lit(lp.name)}] = ${lit(placeholder)}
    }
`)
        })
        Content(`
    val result = client.direct(jm(
        "path", ${lit(listPath)},
        "method", "GET",
        "params", params,
        "query", query))
`)
      } else {
        Content(`
    val result = client.direct(jm(
        "path", ${lit(listPath)},
        "method", "GET",
        "params", linkedMapOf<String, Any?>()))
`)
      }

      Content(`    if (setup.live) {
      if (!liveOk(result)) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live list failed: " + RunnerSupport.liveDescribe(result))
      }
      if (RunnerSupport.liveList(result["data"]) == null) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live list returned no list: " + RunnerSupport.liveDescribe(result))
      }
    } else {
      assertEquals(true, result["ok"], "expected ok to be true")
      assertEquals(200, Helpers.toInt(result["status"]), "expected status 200")
    }

    if (!setup.live) {
      assertTrue(result["data"] is List<*>,
          "expected data to be an array, got " + result["data"])
      assertEquals(2, (result["data"] as List<Any?>).size, "expected 2 items")
      assertEquals(setup.body, result["text"], "expected text to be the body sent")

      assertEquals(1, setup.calls.size, "expected 1 call")
`)

      if (listParams.length > 0) {
        Content(`      val call = setup.calls[0]
      val initMap = Helpers.toMapAny(call["init"])
      if (initMap != null) {
        assertEquals("GET", initMap["method"], "expected method GET")
      }
      val url = if (call["url"] is String) call["url"] as String else ""
`)
        for (let i = 0; i < listParams.length; i++) {
          Content(`      assertTrue(url.contains("direct0${i + 1}"),
          "expected url to contain direct0${i + 1}, got " + url)
`)
        }
      }

      Content(`    }
  }

`)
    }

    if (hasLoad && pointIsGraphql(loadPoint)) {
      Content(`  @Test
  fun directLoad${entity.Name}() {
    Assumptions.assumeTrue(false, ${lit(graphqlDirectSkip('load', entity.name))})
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
      for (liveKey in arrayOf<String>(${loadLiveIdKeys.map(k => `${lit(k)}`).join(', ')})) {
        if (setup.idmap[liveKey] == null) {
          RunnerSupport.liveMiss(LIVE_STRICT, "Live test blocked: needs " + liveKey + " via ${entidEnvVar}")
        }
      }
    }
`
        : '')

      Content(`  @Test
  fun directLoad${entity.Name}() {
    val setup = directSetup(jm("id", "direct01"))
    val mode = if (setup.live) "live" else "unit"
    val reason = RunnerSupport.skipReason("direct", "direct-load-${entity.name}", mode)
    Assumptions.assumeTrue(
      reason == null,
      if (reason == null || "" == reason) "skipped via sdk-test-control.json" else reason,
    )
${loadSkipBlock}    if (setup.live) {
      RunnerSupport.livePace()
    }
    val client = setup.client

`)

      const needsQuery = loadParams.length > 0 || loadLiveQueryLines !== ''
      if (needsQuery) {
        Content(`    val params = linkedMapOf<String, Any?>()
    val query = linkedMapOf<String, Any?>()
`)

        Content(`    if (setup.live) {
`)

        if (loadLiveQueryLines) {
          Content(loadLiveQueryLines + '\n')
        }

        if (loadAllHaveExamples) {
          Content(loadExampleLines + '\n')
        } else if (discovery) {
          Content(`      val listParams = linkedMapOf<String, Any?>()
`)
          for (const p of listParams) {
            const key = p.n === 'id'
              ? entity.name + '01'
              : p.n.replace(/_id$/, '') + '01'
            Content(`      listParams[${lit(p.n)}] = setup.idmap[${lit(key)}]
`)
          }

          // The list sends the query its route requires, as direct-list does.
          const listQueryLines = liveQueryExamples(listPoint)
            .map(([name, ex]) => `      listQuery[${kotlinLiteral(name)}] = ${kotlinLiteral(ex)}\n`).join('')
          if ('' !== listQueryLines) {
            Content(`      val listQuery = linkedMapOf<String, Any?>()
` + listQueryLines)
          }

          Content(`      val listResult = client.direct(jm(
          "path", ${lit(listPath)},
          "method", "GET",
          "params", listParams${'' === listQueryLines ? '' : `,
          "query", listQuery`}))
      if (!liveOk(listResult)) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live list discovery failed: " + RunnerSupport.liveDescribe(listResult))
      }
      val listData = RunnerSupport.liveList(listResult["data"])
      if (listData == null) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live list discovery returned no list: " + RunnerSupport.liveDescribe(listResult))
      }
      if (listData!!.isEmpty()) {
        RunnerSupport.liveEmpty("The account has no ${entity.name} record to load")
      }
      val firstEnt = Helpers.toMapAny(listData[0]) ?: linkedMapOf()
      if (firstEnt[${lit(discovery.field)}] == null) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live load blocked: discovery returned no usable identity")
      }
      params[${lit(discovery.param)}] = firstEnt[${lit(discovery.field)}]
`)
          for (const p of ancestorParams) {
            Content(`      params[${lit(p.n)}] = setup.idmap[${lit(liveKey(p))}]
`)
          }
        } else if (loadParams.length > 0) {
          for (const p of loadParams) {
            Content(`      params[${lit(p.n)}] = setup.idmap[${lit(liveKey(p))}]
`)
          }
        }

        if (loadParams.length > 0) {
          Content(`    } else {
`)
          for (let i = 0; i < loadParams.length; i++) {
            Content(`      params[${lit(loadParams[i].n)}] = "direct0${i + 1}"
`)
          }
        }
        Content(`    }
`)
      }

      if (needsQuery) {
        Content(`
    val result = client.direct(jm(
        "path", ${lit(loadPath)},
        "method", "GET",
        "params", params,
        "query", query))
`)
      } else {
        Content(`
    val result = client.direct(jm(
        "path", ${lit(loadPath)},
        "method", "GET",
        "params", linkedMapOf<String, Any?>()))
`)
      }

      Content(`    if (setup.live) {
      if (!liveOk(result)) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live load failed: " + RunnerSupport.liveDescribe(result))
      }
      if (result["data"] == null) {
        RunnerSupport.liveMiss(LIVE_STRICT, "Live load returned no data: " + RunnerSupport.liveDescribe(result))
      }
    } else {
      assertEquals(true, result["ok"], "expected ok to be true")
      assertEquals(200, Helpers.toInt(result["status"]), "expected status 200")
      assertNotNull(result["data"], "expected data to be non-null")
    }

    if (!setup.live) {
      val dataMap = Helpers.toMapAny(result["data"])
      if (dataMap != null) {
        assertEquals("direct01", dataMap["id"], "expected data.id to be direct01")
      }
      assertEquals(setup.body, result["text"], "expected text to be the body sent")

      assertEquals(1, setup.calls.size, "expected 1 call")
      val call = setup.calls[0]
      val initMap = Helpers.toMapAny(call["init"])
      if (initMap != null) {
        assertEquals("GET", initMap["method"], "expected method GET")
      }
      val url = if (call["url"] is String) call["url"] as String else ""
`)

      for (let i = 0; i < loadParams.length; i++) {
        Content(`      assertTrue(url.contains("direct0${i + 1}"),
          "expected url to contain direct0${i + 1}, got " + url)
`)
      }

      Content(`    }
  }

`)
    }

    Content(`  companion object {
    fun jm(vararg kv: Any?): MutableMap<String, Any?> {
      val out = linkedMapOf<String, Any?>()
      var i = 0
      while (i < kv.size - 1) {
        out[kv[i].toString()] = kv[i + 1]
        i += 2
      }
      return out
    }

    class DirectSetup {
      lateinit var client: ${SDK}
      var calls: MutableList<MutableMap<String, Any?>> = mutableListOf()
      var live: Boolean = false
      var idmap: MutableMap<String, Any?> = linkedMapOf()
      var body: String = ""
    }

    fun directSetup(mockres: Any?): DirectSetup {
      RunnerSupport.loadEnvLocal()

      val calls = mutableListOf<MutableMap<String, Any?>>()

      val envm = linkedMapOf<String, Any?>()
      envm[${lit(entidEnvVar)}] = linkedMapOf<String, Any?>()
      envm[${lit(ENVVAR.live)}] = "FALSE"
${authActive ? `      envm[${lit(ENVVAR.apikey)}] = ""\n` : ''}${authSecret ? `      envm[${lit(ENVVAR.secret)}] = ""\n` : ''}${serverEnvEntry}      val env = RunnerSupport.envOverride(envm)

      val live = "TRUE" == env[${lit(ENVVAR.live)}]

      val setup = DirectSetup()
      setup.calls = calls

      if (live) {
        // sdk-test-control.json's test.client.options seeds the live
        // client; the generated fields below overwrite anything they name.
        val mergedOpts = RunnerSupport.liveClientOptions()
${authActive ? `        mergedOpts.putAll(RunnerSupport.credential(env[${lit(ENVVAR.apikey)}]${authSecret ? `, env[${lit(ENVVAR.secret)}]` : ''}))\n` : ''}${serverLiveField}        setup.client = ${SDK}(RunnerSupport.atPath(mergedOpts))
        setup.live = true

        var idmap: MutableMap<String, Any?> = linkedMapOf()
        val entidRaw = env[${lit(entidEnvVar)}]
        if (entidRaw is String && entidRaw.startsWith("{")) {
          val parsed = Helpers.toMapAny(Json.parseOrNull(entidRaw))
          if (parsed != null) {
            idmap = parsed
          }
        } else if (entidRaw is MutableMap<*, *>) {
          idmap = entidRaw as MutableMap<String, Any?>
        }
${0 === exampleIds.length ? '' : `        // A path parameter's example stands in for an id *_ENTID does not give.
        idmap = LinkedHashMap(idmap)
${exampleIds.map(([key, ex]) => `        if (idmap[${lit(key)}] == null) idmap[${lit(key)}] = ${kotlinLiteral(ex)}
`).join('')}`}        setup.idmap = idmap
        return setup
      }

      val mockdata: Any? = mockres ?: jm("id", "direct01")
      val body = Struct.jsonify(mockdata)
      val mockFetch = BiFunction<String, MutableMap<String, Any?>, MutableMap<String, Any?>> { url, init ->
        calls.add(jm("url", url, "init", init))
        jm(
            "status", 200,
            "statusText", "OK",
            "headers", linkedMapOf<String, Any?>(),
            "json", Supplier<Any?> { mockdata },
            "body", body)
      }

      setup.client = ${SDK}(RunnerSupport.atPath(jm(
          "auth", jm("active", false),
          "base", "http://localhost:8080",
          "system", jm("fetch", mockFetch))))
      setup.live = false
      setup.idmap = linkedMapOf()
      setup.body = body
      return setup
    }
  }
}
`)
  })
})


export {
  TestDirect
}
