
import {
  KIT,
  Model,
  ModelEntity,
  ModelPoint,
  nom,
  depluralize,
} from '@voxgig/apidef'


import {
  Content,
  File,
  Folder,
  Fragment,
  Slot,
  cmp,
  snakify,
  isAuthActive,
  liveStrict, liveStrictNote,
  pointParts,
  pointSlash,
  pointPlaceholders,
  pointIsGraphql,
  hasLiveScenarios,
  liveExampleIds,
  directPoint,
  liveQueryExamples,
  litString,
  liveEntity,
  liveGetOnlyReason, LIVE_GETONLY_ENV,
  liveDirectGetOnly, liveExcludedLines, liveExcludedSummary,
  liveDirectDiscovery, liveIdKey,
  fact,
  stringLiteral,
} from '@voxgig/sdkgen'


import {
  projectPath
} from './utility_ts'

import { LANG, jsKey, jsOptProp, jsProp } from './Language_ts'


const lit = (text: any): string => stringLiteral(LANG, String(text))


const TestDirect = cmp(function TestDirect(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model
  const stdrep = ctx$.stdrep

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)

  const ff = projectPath('src/cmp/ts/fragment/')

  const strict = liveStrict(model, target.name)

  const ENVVAR = fact(model.main[KIT], 'env')
  const PROJECTNAME = ENVVAR.prefix
  const entidEnvVar = ENVVAR.entid[entity.name]

  const authActive = isAuthActive(model)
  const authBasic = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n    ${lit(ENVVAR.apikey)}: '',${authBasic ? `\n    ${lit(ENVVAR.secret)}: '',` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `
      ...credential(env.${ENVVAR.apikey}${authBasic ? `, env.${ENVVAR.secret}` : ''}),`
    : ''

  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n    ${lit(ENVVAR.server[v.name])}: ${JSON.stringify(v.dflt)},`).join('')
  const serverLiveField = 0 === svars.length ? '' : `
      server: { variable: {${svars
      .map((v: any) => `
        ${jsKey(v.name)}: ${jsProp('env', ENVVAR.server[v.name])},`).join('')}
      } },`

  const opnames = Object.keys(entity.op || {})
  const hasLoad = opnames.includes('load')
  const hasList = opnames.includes('list')

  if (!hasLoad && !hasList) {
    return
  }

  const exampleIds = liveExampleIds(entity)
  const exampleIdLine = 0 === exampleIds.length ? '' :
    `    // A path parameter's example stands in for an id *_ENTID does not give.
    idmap = Object.assign({ ${exampleIds.map(([key, ex]) =>
      `${jsKey(key)}: ${'string' === typeof ex ? litString(LANG, ex) : String(ex)}`).join(', ')} },
      'object' === typeof idmap ? idmap : {})
`

  Folder({ name: entity.name }, () => {

    File({ name: nom(entity, 'Name') + 'Direct.test.' + target.ext }, () => {

      Fragment({
        from: ff + 'Direct.test.fragment.ts',
        replace: {
          SdkName: nom(model.const, 'Name'),
          EntityName: nom(entity, 'Name'),
          entityname: entity.name,
          PROJECTNAME,
          ...stdrep,
        }
      }, () => {


        Slot({ name: 'directSetup' }, () => {
          Content(`
${liveStrictNote(strict, '//')}
const LIVE_STRICT = ${strict}

function liveScenariosActive() { return ${hasLiveScenarios(model)} && process.env.${ENVVAR.live} === 'TRUE' }
function directSetup(mockres?: any) {
  const calls: any[] = []

  const env = envOverride({
    ${lit(entidEnvVar)}: {},
    ${lit(ENVVAR.live)}: 'FALSE',${apikeyEnvEntry}${serverEnvEntry}
  })

  const live = 'TRUE' === env.${ENVVAR.live}

  if (live) {
    const transport = createLiveTransport()
    // Merged so the generated fields win: sdk-test-control.json's
    // test.client.options adds to the live client, it does not redirect it.
    const client = new ${nom(model.const, 'Name')}SDK(atPath(
      Object.assign({}, liveClientOptions(), { system: { fetch: transport.fetch },${apikeyLiveField}${serverLiveField}
      })))

    let idmap: any = env[${lit(entidEnvVar)}]
    if ('string' === typeof idmap && idmap.startsWith('{')) {
      idmap = JSON.parse(idmap)
    }
${exampleIdLine}
    return { client, calls, live, idmap, transport }
  }

  const body = JSON.stringify(null != mockres ? mockres : { id: 'direct01' })
  const mockFetch = async (url: string, init: any) => {
    calls.push({ url, init })
    return {
      status: 200,
      statusText: 'OK',
      headers: {},
      text: async () => body,
    }
  }

  const client = new ${nom(model.const, 'Name')}SDK(atPath({
    auth: { active: false },
    base: 'http://localhost:8080',
    system: { fetch: mockFetch },
  }))

  return { client, calls, live, idmap: {} as any, body }
}

// direct() returns the raw response body. List endpoints often wrap the
// array in an envelope (e.g. { data: [...] }, { entities: [...] },
// { pagination, data: [...] }). The test transforms the raw body to
// extract the first array — either the body itself or the first array
// property of an envelope object.
function unwrapListData(data: any): any[] | null {
  if (Array.isArray(data)) return data
  if (data && 'object' === typeof data) {
    for (const v of Object.values(data)) {
      if (Array.isArray(v)) return v as any[]
    }
  }
  return null
}
  `)
        })


        Slot({ name: 'direct' }, () => {

          if (hasLoad) {
            generateDirectLoad(model, entity)
          }

          if (hasList) {
            generateDirectList(model, entity)
          }
        })

      })
    })
  })
})


// A GET-only live run excludes a test needing an id that only a write gives.
function getOnlyKeysLine(model: any, entity: any, test: string, keys: string[]): string {
  return liveDirectGetOnly(model, entity, test, keys).map((miss) =>
    `    if (setup.live && 'TRUE' === process.env.${LIVE_GETONLY_ENV} && null == setup.idmap?.[${JSON.stringify(miss.key)}]) {
      console.log(${JSON.stringify(liveExcludedLines({ excluded: [miss] })[0])})
      t.skip(${JSON.stringify(liveExcludedSummary({ excluded: [miss] }))})
      return
    }
`).join('')
}


// A GraphQL request is a POST, which a GET-only live run does not send.
function getOnlySkip(point: any): string {
  const reason = liveGetOnlyReason(point)
  return null == reason ? '' : `    if (setup.live && 'TRUE' === process.env.${LIVE_GETONLY_ENV}) {
      t.skip(${JSON.stringify(reason)})
      return
    }
`
}


function generateDirectGraphql(
  opname: 'load' | 'list',
  entity: ModelEntity,
  point: any,
) {
  const doc: string = point.gq.doc
  const vars: any[] = point.gq.vars || []

  const varLine = (target: string, key: string, v: any) =>
    `      ${target}[${JSON.stringify(v.name)}] = ${key}`

  const mockVarLines = vars.map((v: any, i: number) =>
    varLine('variables', `'direct0${i + 1}'`, v)).join('\n')

  // A live call sends only the variables the document cannot run without.
  const liveVars = vars.filter((v: any) => String(v.gqltype || '').endsWith('!'))

  const liveVarLines = liveVars.map((v: any) => {
    const from = v.from || v.name
    const key = ('id' === from ? entity.name : from.replace(/_id$/, '')) + '01'
    return varLine('variables', `setup.idmap[${lit(key)}]`, v)
  }).join('\n')

  const liveIdKeys = liveVars.map((v: any) => {
    const from = v.from || v.name
    return ('id' === from ? entity.name : from.replace(/_id$/, '')) + '01'
  })

  const skipMissingLine = 0 < liveIdKeys.length
    ? `    if (skipIfMissingIds(t, setup, ${JSON.stringify(liveIdKeys)}, LIVE_STRICT)) return\n`
    : ''

  const varAsserts = vars.map((v: any, i: number) =>
    `      assert(sent.variables[${JSON.stringify(v.name)}] === 'direct0${i + 1}')\n`).join('')

  const offlineChecks = `      assert(result.ok === true)
      assert(result.status === 200)
      assert(null != result.data)
      assert(calls.length === 1)
      assert(calls[0].init.method === 'POST')
      const sent = JSON.parse(calls[0].init.body)
      assert(sent.query === ${JSON.stringify(doc)})
${varAsserts}`

  const checks = liveChecks(opname, 'null != result.data', 'no data', offlineChecks)

  Content(`
  test('direct-${opname}-${entity.name}', async (t: any) => {
    if (liveScenariosActive()) { t.skip('Covered by live operation scenarios'); return }
    const setup = directSetup()
    if (maybeSkipControl(t, 'direct', 'direct-${opname}-${entity.name}', setup.live)) return
${getOnlySkip(point)}${skipMissingLine}    const { client, calls } = setup

    const variables: any = {}
    if (setup.live) {
${liveVarLines || '      // no variables'}
    } else {
${mockVarLines || '      // no variables'}
    }

    const result: any = await client.graphql(${JSON.stringify(doc)}, variables)

${checks}
  })
`)
}


function generateDirectLoad(model: Model, entity: ModelEntity) {
  const loadOp = entity.op?.load
  const loadPoint: ModelPoint | undefined = directPoint(entity, 'load')

  if (null == loadPoint) {
    return
  }

  if (pointIsGraphql(loadPoint)) {
    generateDirectGraphql('load', entity, loadPoint)
    return
  }

  const allLoadParams = loadPoint.g?.params || []
  const loadPath = normalizePathParams(pointParts(loadPoint), allLoadParams, loadPoint.r?.param) + pointSlash(loadPoint)

  // Some upstream OpenAPI specs declare a parameter as `in: path` even when
  // that path has no `{name}` placeholder for it. Only path params that
  // actually appear in the URL template should drive direct-test path-param
  // setup and URL-substitution asserts; otherwise the SDK silently drops
  // them and the URL-includes assert fails.
  const pathPlaceholders = new Set<string>(pointPlaceholders(loadPoint))
  const renameMap = (loadPoint.r?.param || {}) as Record<string, string>
  const renamedPlaceholders = new Set<string>()
  for (const ph of pathPlaceholders) {
    renamedPlaceholders.add(ph)
    for (const [orig, renamed] of Object.entries(renameMap)) {
      if (renamed === ph) renamedPlaceholders.add(orig)
    }
  }
  const loadParams = allLoadParams.filter((p: any) =>
    renamedPlaceholders.has(p.n) || renamedPlaceholders.has(p.or))

  // Required query params that the spec advertises an example value for.
  // Live mode needs these on the request or the API returns 4xx; mock mode
  // ignores them. Optional query params (e.g. `app`, `version`) are skipped
  // even when they have examples — only the strictly required ones are
  // necessary to satisfy the contract.
  const liveQueryLines = liveQueryLinesTs(loadPoint)
  const hasLiveQuery = '' !== liveQueryLines

  const listOp = entity.op?.list
  const listPoint = directPoint(entity, 'list')
  const listParams = listPoint?.g?.params || []
  const listPath = listPoint ? normalizePathParams(pointParts(listPoint), listParams, listPoint.r?.param) + pointSlash(listPoint) : ''
  const discovery = liveDirectDiscovery(entity, loadParams, listPoint)

  const paramAsserts = loadParams.map((p: any, i: number) =>
    '      assert(calls[0].url.includes(\'direct0' + (i + 1) + '\'))\n').join('')

  const liveListParams = listParams.map((p: any) => ({ name: p.n, key: liveIdKey(entity.name, p.n) }))

  const liveQueryPrefix = liveQueryLines ? liveQueryLines + '\n' : ''

  // Path params with spec-provided examples — when present, prefer them
  // over list-bootstrap. The OpenAPI example values are by definition real
  // identifiers the API accepts (e.g. casa: "blue", fecha: "2024/01/01"),
  // so they avoid the brittleness of mapping list-response field names
  // back to load path-param names.
  const liveExampleParams = loadParams.filter(
    (p: any) => undefined !== p.ex && null !== p.ex
  )
  const allLoadParamsHaveExamples =
    loadParams.length > 0 && liveExampleParams.length === loadParams.length

  let liveIdKeys: string[] = []

  let liveParamsBlock = ''
  if (allLoadParamsHaveExamples) {
    const exampleLines = loadParams.map(
      (p: any) => `      ${jsProp('params', p.n)} = ${JSON.stringify(p.ex)}`
    ).join('\n')
    liveParamsBlock = `    if (setup.live) {
${liveQueryPrefix}${exampleLines}
    } else {
${loadParams.map((p: any, i: number) => `      ${jsProp('params', p.n)} = 'direct0${i + 1}'`).join('\n')}
    }`
  }
  else if (null != discovery) {
    const liveAncestorParams = loadParams.filter((p: any) => p.n !== discovery.param)
      .map((p: any) => ({ name: p.n, key: liveIdKey(entity.name, p.n) }))
    liveIdKeys = [...new Set([...liveListParams, ...liveAncestorParams].map((lp: any) => lp.key))]
    const listParamLines = liveListParams.map((lp: any) =>
      `        ${jsKey(lp.name)}: setup.idmap[${lit(lp.key)}],`).join('\n')
    const ancestorParamLines = liveAncestorParams.map((lp: any) =>
      `      ${jsProp('params', lp.name)} = setup.idmap[${lit(lp.key)}]`).join('\n')
    // The list sends the query its route requires, as direct-list does.
    const listQueryLines = liveQueryExamples(listPoint)
      .map(([name, ex]) => `\n          ${jsKey(name)}: ${JSON.stringify(ex)},`).join('')
    const listQueryBlock = '' === listQueryLines ? '' : `
        query: {${listQueryLines}
        },`

    liveParamsBlock = `    if (setup.live) {
${liveQueryPrefix}      const listResult: any = await client.direct({
        path: ${lit(listPath)},
        method: 'GET',
        params: {
${listParamLines}
        },${listQueryBlock}
      })
      if (!listResult.ok || listResult.status < 200 || listResult.status >= 300) {
        return void liveMiss(t, LIVE_STRICT, 'Live list discovery failed: ' + describeLive(listResult))
      }
      const listArr = unwrapListData(listResult.data)
      if (null == listArr) {
        return void liveMiss(t, LIVE_STRICT, 'Live list discovery returned no list: ' + describeLive(listResult))
      }
      if (0 === listArr.length) {
        return void liveEmpty(t, 'The account has no ${entity.name} record to load')
      }
      const candidateId = ${jsOptProp('listArr[0]', discovery.field)}
      if (null == candidateId) {
        return void liveMiss(t, LIVE_STRICT, 'Live load blocked: discovery returned no usable identity')
      }
      ${jsProp('params', discovery.param)} = candidateId
${ancestorParamLines}
    } else {
${loadParams.map((p: any, i: number) => `      ${jsProp('params', p.n)} = 'direct0${i + 1}'`).join('\n')}
    }`
  } else if (hasLiveQuery || loadParams.length > 0) {
    // A path parameter no listed record gives comes from *_ENTID and the
    // examples merged into it; without them the test is blocked.
    const liveLoadParams = loadParams.map((p: any) => ({ name: p.n, key: liveIdKey(entity.name, p.n) }))
    liveIdKeys = liveLoadParams.map((lp: any) => lp.key)
    liveParamsBlock = `    if (setup.live) {
${liveQueryPrefix}${liveLoadParams.map((lp: any) =>
      `      ${jsProp('params', lp.name)} = setup.idmap[${lit(lp.key)}]`).join('\n')}
    } else {
${loadParams.map((p: any, i: number) => `      ${jsProp('params', p.n)} = 'direct0${i + 1}'`).join('\n')}
    }`
  } else {
    liveParamsBlock = ''
  }

  const skipMissingLine = liveIdKeys.length > 0
    ? `    if (skipIfMissingIds(t, setup, ${JSON.stringify(liveIdKeys)}, LIVE_STRICT)) return\n`
    : ''

  const offlineChecks = `      assert(result.ok === true)
      assert(result.status === 200)
      assert(null != result.data)
      assert(result.data.id === 'direct01')
      assert(result.text === setup.body)
      assert(calls.length === 1)
      assert(calls[0].init.method === 'GET')
${paramAsserts}`

  const loadChecks = liveChecks('load', 'null != result.data', 'no data', offlineChecks)

  Content(`
  test('direct-load-${entity.name}', async (t: any) => {
    if (liveScenariosActive()) { t.skip('Covered by live operation scenarios'); return }
    const setup = directSetup({ id: 'direct01' })
    if (maybeSkipControl(t, 'direct', 'direct-load-${entity.name}', setup.live)) return
${getOnlyKeysLine(model, entity, 'direct-load-' + entity.name, liveIdKeys)}${skipMissingLine}    const { client, calls } = setup

    const params: any = {}
    const query: any = {}
${liveParamsBlock}

    const result: any = await client.direct({
      path: ${lit(loadPath)},
      method: 'GET',
      params,
      query,
    })

${loadChecks}
  })
`)
}


function generateDirectList(model: Model, entity: ModelEntity) {
  const listOp = entity.op?.list
  const listPoint: ModelPoint | undefined = directPoint(entity, 'list')

  if (null == listPoint) {
    return
  }

  if (pointIsGraphql(listPoint)) {
    generateDirectGraphql('list', entity, listPoint)
    return
  }

  const listParams = listPoint.g?.params || []
  const listPath = normalizePathParams(pointParts(listPoint), listParams, listPoint.r?.param) + pointSlash(listPoint)

  const liveQueryLines = liveQueryLinesTs(listPoint)

  const liveParams = listParams.map((p: any) => {
    const key = p.n === 'id'
      ? entity.name + '01'
      : p.n.replace(/_id$/, '') + '01'
    return { name: p.n, key }
  })

  const paramAsserts = listParams.map((p: any, i: number) =>
    '      assert(calls[0].url.includes(\'direct0' + (i + 1) + '\'))\n').join('')

  let paramsBlock = ''
  if (listParams.length > 0 || liveQueryLines) {
    const liveLines = [
      liveQueryLines,
      liveParams.map((lp: any) =>
        `      ${jsProp('params', lp.name)} = setup.idmap[${lit(lp.key)}]`).join('\n'),
    ].filter(Boolean).join('\n')
    const mockLines = listParams.map((p: any, i: number) =>
      `      ${jsProp('params', p.n)} = 'direct0${i + 1}'`).join('\n')

    paramsBlock = `    const params: any = {}
    const query: any = {}
    if (setup.live) {
${liveLines}
    }${mockLines ? ` else {
${mockLines}
    }` : ''}
`
  } else {
    paramsBlock = `    const params: any = {}
    const query: any = {}
`
  }

  const liveIdKeys: string[] = listParams.length > 0
    ? liveParams.map((lp: any) => lp.key)
    : []
  const skipMissingLine = liveIdKeys.length > 0
    ? `    if (skipIfMissingIds(t, setup, ${JSON.stringify(liveIdKeys)}, LIVE_STRICT)) return\n`
    : ''

  const offlineChecks = `      assert(result.ok === true)
      assert(result.status === 200)
      assert(null != result.data)
      const listArr = unwrapListData(result.data)
      assert(Array.isArray(listArr))
      assert(listArr!.length === 2)
      assert(result.text === setup.body)
      assert(calls.length === 1)
      assert(calls[0].init.method === 'GET')
${paramAsserts}`

  const listChecks = liveChecks('list', 'Array.isArray(unwrapListData(result.data))', 'no list',
    offlineChecks)

  Content(`
  test('direct-list-${entity.name}', async (t: any) => {
    if (liveScenariosActive()) { t.skip('Covered by live operation scenarios'); return }
    const setup = directSetup([{ id: 'direct01' }, { id: 'direct02' }])
    if (maybeSkipControl(t, 'direct', 'direct-list-${entity.name}', setup.live)) return
${getOnlyKeysLine(model, entity, 'direct-list-' + entity.name, liveIdKeys)}${skipMissingLine}    const { client, calls } = setup

${paramsBlock}
    const result: any = await client.direct({
      path: ${lit(listPath)},
      method: 'GET',
      params,
      query,
    })

${listChecks}
  })
`)
}


// A live run asserts what any server answers, never the mock's own script
// (`direct01`, `calls`), and never a record count.
function liveChecks(opname: string, usable: string, unusable: string, offline: string): string {
  return `    if (setup.live) {
      if (!result.ok || result.status < 200 || result.status >= 300) {
        return void liveMiss(t, LIVE_STRICT, 'Live ${opname} failed: ' + describeLive(result))
      }
      if (!(${usable})) {
        return void liveMiss(t, LIVE_STRICT, 'Live ${opname} returned ${unusable}: ' + describeLive(result))
      }
    } else {
${offline}    }`
}


function liveQueryLinesTs(point: any): string {
  return liveQueryExamples(point)
    .map(([name, ex]) => `      ${jsProp('query', name)} = ${JSON.stringify(ex)}`)
    .join('\n')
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

      // Reverse-lookup through rename mapping: if rawName is a renamed value
      // (e.g. "id"), find the original camelCase key (e.g. "closureId"),
      // snakify+depluralize it (e.g. "closure_id"), and match against params.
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


export {
  TestDirect
}
