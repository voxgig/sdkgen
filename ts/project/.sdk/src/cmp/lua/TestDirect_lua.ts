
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

import { formatLuaValue, luaPackage } from './utility_lua'

import { LANG } from './Language_lua'


const lit = (text: any): string => stringLiteral(LANG, String(text))


// Blocked without the ids its request needs, rather than sent with nil.
// A GET-only live run excludes a test needing an id that only a write gives.
function getOnlyKeysBlock(model: any, entity: any, test: string, keys: string[]): string {
  return liveDirectGetOnly(model, entity, test, keys).map((miss) =>
    `    if setup.live and os.getenv(${formatLuaValue(LIVE_GETONLY_ENV)}) == "TRUE" and setup.idmap[${formatLuaValue(miss.key)}] == nil then
      print(${formatLuaValue(liveExcludedLines({ excluded: [miss] })[0])})
      pending(${formatLuaValue(liveExcludedSummary({ excluded: [miss] }))})
      return
    end
`).join('')
}


function liveKeysBlock(keys: string[], entidEnvVar: string): string {
  return 0 === keys.length ? '' : `    if setup.live then
      for _, _live_key in ipairs({${keys.map((k) => lit(k)).join(', ')}}) do
        if setup.idmap[_live_key] == nil then
          runner.live_miss(pending, LIVE_STRICT, "Live test blocked: needs " .. _live_key .. " via ${entidEnvVar}")
        end
      end
    end
`
}


function normalizePathParams(
  parts: string[],
  params: any[],
  rename?: Record<string, string>
): string {
  return parts.map((part: string) => {
    return part.replace(/\{([^}]+)\}/g, (match: string, rawName: string) => {
      const snaked = snakify(rawName)
      const depluralized = depluralize(snaked)
      // Prefer exact name match — orig matches can collide when one param's
      // original name was renamed to another param's current name (e.g. badge
      // load: param 'group_id' has orig 'id', and another param has name 'id').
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


const TestDirect = cmp(function TestDirect(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)

  const ENVVAR = fact(model.main[KIT], 'env')

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n    [${lit(ENVVAR.apikey)}] = "",${authSecret ? `\n    [${lit(ENVVAR.secret)}] = "",` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `\n    for _k, _v in pairs(runner.credential(env[${lit(ENVVAR.apikey)}]${authSecret ? `, env[${lit(ENVVAR.secret)}]` : ''})) do\n      merged_opts[_k] = _v\n    end`
    : ''

  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: makeOptions raises rather than
  // request a URL with a literal `{account_id}` in it. So the live suite
  // takes them from the environment the same way it takes the apikey.
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n    [${lit(ENVVAR.server[v.name])}] = ${formatLuaValue(v.dflt)},`).join('')
  const serverLiveField = 0 === svars.length ? '' : `
      server = { variable = {${svars
      .map((v: any) => `
        [${lit(v.name)}] = env[${lit(ENVVAR.server[v.name])}],`).join('')}
      } },`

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
  // Some upstream OpenAPI specs declare a parameter as `in: path` even when
  // that path has no `{name}` placeholder for it. Only path params that
  // actually appear in the URL template should drive direct-test path-param
  // setup and URL-substitution asserts; otherwise the SDK silently drops
  // them and the URL-includes assert fails.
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

  // Required query params with spec-provided examples — needed in live mode.
  const loadLiveQueryLines = liveQueryExamples(loadPoint)
    .map(([name, ex]) => `      query[${lit(name)}] = ${formatLuaValue(ex)}`)
    .join('\n')

  const loadAllHaveExamples =
    loadParams.length > 0 &&
    loadParams.every((p: any) => undefined !== p.ex && null !== p.ex)
  const loadExampleLines = loadAllHaveExamples
    ? loadParams.map((p: any) => `      params[${lit(p.n)}] = ${formatLuaValue(p.ex)}`).join('\n')
    : ''

  const entidEnvVar = ENVVAR.entid[entity.name]

  const exampleIds = liveExampleIds(entity)
  const listLiveQueryLines = liveQueryExamples(listPoint)
    .map(([name, ex]) => `      query[${lit(name)}] = ${formatLuaValue(ex)}\n`).join('')

  // The *_ENTID key a live test reads a parameter's value from.
  const liveKey = (param: any): string =>
    ('id' === param.n ? entity.name : param.n.replace(/_id$/, '')) + '01'

  File({ name: entity.name + '_direct_test.' + target.ext }, () => {

    Content(`-- ${entity.Name} direct test

local json = require("dkjson")
local vs = require("${luaPackage(model)}.utility.struct.struct")
local sdk = require("${model.name}_sdk")
local helpers = require("${luaPackage(model)}.core.helpers")
local runner = require("test.runner")

${liveStrictNote(liveStrict(model, target.name), '--')}
local LIVE_STRICT = ${liveStrict(model, target.name)}

local function live_ok(result, err)
  if err ~= nil or type(result) ~= "table" or result["err"] ~= nil or not result["ok"] then
    return false
  end
  local status = helpers.to_int(result["status"])
  return status >= 200 and status < 300
end

describe("${entity.Name}Direct", function()
`)

    if (hasList && pointIsGraphql(listPoint)) {
      Content(`  it("should direct-list-${entity.name}", function()
    pending(${lit(graphqlDirectSkip('list', entity.name))})
  end)

`)
    }
    else if (hasList && listPoint) {
      Content(`  it("should direct-list-${entity.name}", function()
    local setup = ${entity.name}_direct_setup({
      { id = "direct01" },
      { id = "direct02" },
    })
    local _should_skip, _reason = runner.is_control_skipped("direct", "direct-list-${entity.name}", setup.live and "live" or "unit")
    if _should_skip then
      pending(_reason or "skipped via sdk-test-control.json")
      return
    end
${getOnlyKeysBlock(model, entity, 'direct-list-' + entity.name, listParams.map(liveKey))}${liveKeysBlock(listParams.map(liveKey), entidEnvVar)}    if setup.live then
      runner.live_pace()
    end
    local client = setup.client

    local params = {}
    local query = {}
${listLiveQueryLines ? '    if setup.live then\n' + listLiveQueryLines + '    end\n' : ''}`)
      listParams.forEach((lp: any, i: number) => {
        Content(`    if setup.live then
      params[${lit(lp.n)}] = setup.idmap[${lit(liveKey(lp))}]
    else
      params[${lit(lp.n)}] = "direct0${i + 1}"
    end
`)
      })
      Content(`
    local result, err = client:direct({
      path = ${lit(listPath)},
      method = "GET",
      params = params,
      query = query,
    })
    if setup.live then
      if not live_ok(result, err) then
        runner.live_miss(pending, LIVE_STRICT, "Live list failed: " .. runner.live_describe(result, err))
      end
      if runner.live_list(result["data"]) == nil then
        runner.live_miss(pending, LIVE_STRICT, "Live list returned no list: " .. runner.live_describe(result, err))
      end
      assert.is_table(runner.live_list(result["data"]))
    else
      assert.is_nil(err)
      assert.is_true(result["ok"])
      assert.are.equal(200, helpers.to_int(result["status"]))
      assert.is_table(result["data"])
      assert.are.equal(2, #result["data"])
      assert.are.equal(setup.body, result["text"])
      assert.are.equal(1, #setup.calls)
    end
  end)

`)
    }

    if (hasLoad && pointIsGraphql(loadPoint)) {
      Content(`  it("should direct-load-${entity.name}", function()
    pending(${lit(graphqlDirectSkip('load', entity.name))})
  end)

`)
    }
    else if (hasLoad && loadPoint) {
      const discovery = liveDirectDiscovery(entity, loadParams, listPoint)
      const discover = null != discovery
      const idParam = discovery?.param
      const idField = discovery?.field
      const loadLiveIdKeys: string[] = loadAllHaveExamples ? [] :
        discover ? listParams.map(liveKey).concat(loadParams.filter((p: any) => idParam !== p.n).map(liveKey)) :
          loadParams.map(liveKey)
      Content(`  it("should direct-load-${entity.name}", function()
    local setup = ${entity.name}_direct_setup({ id = "direct01" })
    local _should_skip, _reason = runner.is_control_skipped("direct", "direct-load-${entity.name}", setup.live and "live" or "unit")
    if _should_skip then
      pending(_reason or "skipped via sdk-test-control.json")
      return
    end
${getOnlyKeysBlock(model, entity, 'direct-load-' + entity.name, [...new Set(loadLiveIdKeys)])}${liveKeysBlock([...new Set(loadLiveIdKeys)], entidEnvVar)}    if setup.live then
      runner.live_pace()
    end
    local client = setup.client

    local params = {}
    local query = {}
    if setup.live then
${loadLiveQueryLines ? loadLiveQueryLines + '\n' : ''}`)
      if (loadAllHaveExamples) {
        Content(loadExampleLines + '\n')
      }
      else if (discover) {
        // The list sends the query its route requires, as direct-list does.
        const listQuery = liveQueryExamples(listPoint)
          .map(([name, ex]) => `[${formatLuaValue(name)}] = ${formatLuaValue(ex)}`).join(', ')
        Content(`      local list_result, list_err = client:direct({
        path = ${lit(listPath)},
        method = "GET",
        params = {${listParams.map((p: any) => `[${lit(p.n)}] = setup.idmap[${lit(liveKey(p))}]`).join(', ')}},${'' === listQuery ? '' : `
        query = {${listQuery}},`}
      })
      if not live_ok(list_result, list_err) then
        runner.live_miss(pending, LIVE_STRICT, "Live list discovery failed: " .. runner.live_describe(list_result, list_err))
      end
      local records = runner.live_list(list_result["data"])
      if records == nil then
        runner.live_miss(pending, LIVE_STRICT, "Live list discovery returned no list: " .. runner.live_describe(list_result, list_err))
      end
      if records[1] == nil then
        runner.live_empty(pending, "The account has no ${entity.name} record to load")
      end
      local first = type(records[1]) == "table" and records[1] or {}
      local found = first[${lit(idField)}]
      if found == nil then
        runner.live_miss(pending, LIVE_STRICT, "Live load blocked: discovery returned no usable identity")
      end
      params[${lit(idParam)}] = found
`)
        for (const p of loadParams.filter((p: any) => idParam !== p.n)) {
          Content(`      params[${lit(p.n)}] = setup.idmap[${lit(liveKey(p))}]
`)
        }
      }
      else {
        for (const p of loadParams) {
          Content(`      params[${lit(p.n)}] = setup.idmap[${lit(liveKey(p))}]
`)
        }
      }
      Content(`    else
`)
      for (let i = 0; i < loadParams.length; i++) {
        Content(`      params[${lit(loadParams[i].n)}] = "direct0${i + 1}"
`)
      }
      Content(`    end

    local result, err = client:direct({
      path = ${lit(loadPath)},
      method = "GET",
      params = params,
      query = query,
    })
    if setup.live then
      if not live_ok(result, err) then
        runner.live_miss(pending, LIVE_STRICT, "Live load failed: " .. runner.live_describe(result, err))
      end
      if result["data"] == nil then
        runner.live_miss(pending, LIVE_STRICT, "Live load returned no data: " .. runner.live_describe(result, err))
      end
      assert.is_not_nil(result["data"])
    else
      assert.is_nil(err)
      assert.is_true(result["ok"])
      assert.are.equal(200, helpers.to_int(result["status"]))
      assert.is_not_nil(result["data"])
      if type(result["data"]) == "table" then
        assert.are.equal("direct01", result["data"]["id"])
      end
      assert.are.equal(setup.body, result["text"])
      assert.are.equal(1, #setup.calls)
    end
  end)

`)
    }

    Content(`end)


function ${entity.name}_direct_setup(mockres)
  runner.load_env_local()

  local calls = {}

  local env = runner.env_override({
    [${lit(entidEnvVar)}] = {},
    [${lit(ENVVAR.live)}] = "FALSE",${apikeyEnvEntry}${serverEnvEntry}
  })

  local live = env[${lit(ENVVAR.live)}] == "TRUE"

  if live then
    local merged_opts = {${serverLiveField}
    }${apikeyLiveField}
    -- sdk-test-control.json's test.client.options goes UNDER the generated
    -- fields: it adds to the live client, it does not redirect it.
    for _k, _v in pairs(runner.live_client_options()) do
      if merged_opts[_k] == nil then
        merged_opts[_k] = _v
      end
    end
    local client = sdk.new(runner.at_path(merged_opts))
    local idmap = env[${lit(entidEnvVar)}]
${0 === exampleIds.length ? '' : `    if type(idmap) ~= "table" then
      idmap = {}
    end
    -- A path parameter's example stands in for an id *_ENTID does not give.
    for _k, _v in pairs({${exampleIds.map(([key, ex]) => `[${lit(key)}] = ${formatLuaValue(ex)}`).join(', ')}}) do
      if idmap[_k] == nil then
        idmap[_k] = _v
      end
    end
`}    return {
      client = client,
      calls = calls,
      live = true,
      idmap = type(idmap) == "table" and idmap or {},
    }
  end

  if mockres == nil then
    mockres = { id = "direct01" }
  end
  local body = json.encode(mockres)

  local function mock_fetch(url, init)
    table.insert(calls, { url = url, init = init })
    return {
      status = 200,
      statusText = "OK",
      headers = {},
      json = function()
        return mockres
      end,
      body = body,
    }, nil
  end

  local client = sdk.new(runner.at_path({
    auth = { active = false },
    base = "http://localhost:8080",
    system = {
      fetch = mock_fetch,
    },
  }))

  return {
    client = client,
    calls = calls,
    live = false,
    idmap = {},
    body = body,
  }
end
`)
  })
})


export {
  TestDirect
}
