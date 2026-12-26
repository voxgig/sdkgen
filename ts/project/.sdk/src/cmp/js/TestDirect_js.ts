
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
  pointParts,
  pointSlash,
  pointIsGraphql,
  hasLiveScenarios,
  liveStrict,
  liveStrictNote,
  liveExampleIds,
  directPoint,
  liveQueryExamples,
  litString,
  liveEntity,
  liveGetOnlyReason, LIVE_GETONLY_ENV,
  liveDirectGetOnly, liveExcludedLines, liveExcludedSummary,
  liveDirectDiscovery,
  fact,
  stringLiteral,
} from '@voxgig/sdkgen'


import {
  projectPath
} from './utility_js'

import { LANG, jsKey, jsOptProp, jsProp } from './Language_js'


const lit = (text: any): string => stringLiteral(LANG, String(text))


const TestDirect = cmp(function TestDirect(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model
  const stdrep = ctx$.stdrep

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)

  const ff = projectPath('src/cmp/js/fragment/')

  const ENVVAR = fact(model.main[KIT], 'env')
  const entidEnvVar = ENVVAR.entid[entity.name]

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n    ${lit(ENVVAR.apikey)}: '',${authSecret ? `\n    ${lit(ENVVAR.secret)}: '',` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `
      ...credential(env.${ENVVAR.apikey}${authSecret ? `, env.${ENVVAR.secret}` : ''}),`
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
      `${jsKey(key)}: ${jsLit(ex)}`).join(', ')} },
      'object' === typeof idmap ? idmap : {})
`

  Folder({ name: entity.name }, () => {

    File({ name: nom(entity, 'Name') + 'Direct.test.' + target.ext }, () => {

      Fragment({
        from: ff + 'Direct.test.fragment.js',
        replace: {
          SdkName: nom(model.const, 'Name'),
          EntityName: nom(entity, 'Name'),
          entityname: entity.name,
          ...stdrep,
        }
      }, () => {


        Slot({ name: 'directSetup' }, () => {
          Content(`
${liveStrictNote(liveStrict(model, target.name), '//')}
const LIVE_STRICT = ${liveStrict(model, target.name)}

function liveScenariosActive() { return ${hasLiveScenarios(model)} && process.env.${ENVVAR.live} === 'TRUE' }
function directSetup(mockres) {
  const calls = []

  const env = envOverride({
    ${lit(entidEnvVar)}: {},
    ${lit(ENVVAR.live)}: 'FALSE',${apikeyEnvEntry}${serverEnvEntry}
  })

  const live = 'TRUE' === env.${ENVVAR.live}

  if (live) {
    // Merged so the generated fields win: sdk-test-control.json's
    // test.client.options adds to the live client, it does not redirect it.
    const client = new ${nom(model.const, 'Name')}SDK(atPath(
      Object.assign({}, liveClientOptions(), {${apikeyLiveField}${serverLiveField}
      })))

    let idmap = env[${lit(entidEnvVar)}]
    if ('string' === typeof idmap && idmap.startsWith('{')) {
      idmap = JSON.parse(idmap)
    }
${exampleIdLine}
    return { client, calls, live, idmap }
  }

  const body = JSON.stringify(null != mockres ? mockres : { id: 'direct01' })
  const mockFetch = async (url, init) => {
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

  return { client, calls, live, idmap: {}, body }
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


function generateDirectLoad(model: Model, entity: ModelEntity) {
  const loadOp = entity.op?.load
  const loadPoint: ModelPoint | undefined = directPoint(entity, 'load')

  if (null == loadPoint) {
    return
  }

  if (pointIsGraphql(loadPoint)) {
    generateDirectGraphqlJs('load', entity, loadPoint)
    return
  }

  const loadParams = loadPoint.g?.params || []
  const loadPath = normalizePathParams(pointParts(loadPoint), loadParams, loadPoint.r?.param) + pointSlash(loadPoint)
  const liveQueryLines = liveQueryLinesJs(loadPoint)

  // Get list info for live mode bootstrapping
  const listOp = entity.op?.list
  const listPoint = directPoint(entity, 'list')
  const listParams = listPoint?.g?.params || []
  const listPath = listPoint ? normalizePathParams(pointParts(listPoint), listParams, listPoint.r?.param) + pointSlash(listPoint) : ''
  const discovery = liveDirectDiscovery(entity, loadParams, listPoint)

  const paramAsserts = loadParams.map((p: any, i: number) =>
    '      assert(calls[0].url.includes(\'direct0' + (i + 1) + '\'))\n').join('')

  const liveListParams = listParams.map((p: any) => ({ name: p.n, key: liveIdKey(entity, p) }))
  const mockParamLines = loadParams.map((p: any, i: number) =>
    `      ${jsProp('params', p.n)} = 'direct0${i + 1}'`).join('\n')

  let liveIdKeys: string[] = []
  let liveParamsBlock = ''
  if (null != discovery) {
    const liveAncestorParams = loadParams.filter((p: any) => p.n !== discovery.param)
      .map((p: any) => ({ name: p.n, key: liveIdKey(entity, p) }))
    liveIdKeys = [...new Set([...liveListParams, ...liveAncestorParams].map((lp: any) => lp.key))]
    const listParamLines = liveListParams.map((lp: any) =>
      `        ${jsKey(lp.name)}: setup.idmap[${lit(lp.key)}],`).join('\n')
    const ancestorParamLines = liveAncestorParams.map((lp: any) =>
      `      ${jsProp('params', lp.name)} = setup.idmap[${lit(lp.key)}]`).join('\n')
    // The list sends the query its route requires, as direct-list does.
    const listQueryLines = liveQueryExamples(listPoint)
      .map(([name, ex]) => `\n          ${jsKey(name)}: ${jsLit(ex)},`).join('')
    const listQueryBlock = '' === listQueryLines ? '' : `
        query: {${listQueryLines}
        },`

    liveParamsBlock = `    if (setup.live) {
${liveQueryLines}      const listResult = await client.direct({
        path: ${lit(listPath)},
        method: 'GET',
        params: {
${listParamLines}
        },${listQueryBlock}
      })
      if (!listResult.ok || listResult.status < 200 || listResult.status >= 300) {
        return void liveMiss(t, LIVE_STRICT, 'Live list discovery failed: ' + describeLive(listResult))
      }
      if (!Array.isArray(listResult.data)) {
        return void liveMiss(t, LIVE_STRICT, 'Live list discovery returned no list: ' + describeLive(listResult))
      }
      if (0 === listResult.data.length) {
        return void liveEmpty(t, 'The account has no ${entity.name} record to load')
      }
      const candidateId = ${jsOptProp('listResult.data[0]', discovery.field)}
      if (null == candidateId) {
        return void liveMiss(t, LIVE_STRICT, 'Live load blocked: discovery returned no usable identity')
      }
      ${jsProp('params', discovery.param)} = candidateId
${ancestorParamLines}
    } else {
${mockParamLines}
    }`
  } else {
    const liveParams = loadParams.map((p: any) => ({ name: p.n, key: liveIdKey(entity, p) }))
    liveIdKeys = liveParams.map((lp: any) => lp.key)
    liveParamsBlock = `    if (setup.live) {
${liveQueryLines}${liveParams.map((lp: any) => `      ${jsProp('params', lp.name)} = setup.idmap[${lit(lp.key)}]`).join('\n') || '      // no params'}
    } else {
${mockParamLines || '      // no params'}
    }`
  }

  const skipMissingLine = 0 < liveIdKeys.length
    ? `    if (skipIfMissingIds(t, setup, ${JSON.stringify(liveIdKeys)}, LIVE_STRICT)) return\n`
    : ''

  Content(`
  test('direct-load-${entity.name}', async (t) => {
    if (liveScenariosActive()) { t.skip('Covered by live operation scenarios'); return }
    const setup = directSetup({ id: 'direct01' })
${getOnlyKeysLine(model, entity, 'direct-load-' + entity.name, liveIdKeys)}${skipMissingLine}    const { client, calls } = setup

    const params = {}
    const query = {}
${liveParamsBlock}

    const result = await client.direct({
      path: ${lit(loadPath)},
      method: 'GET',
      params,
      query,
    })

${liveChecks('load', 'null != result.data', 'no data', `      assert(result.ok === true)
      assert(result.status === 200)
      assert(null != result.data)
      assert(result.data.id === 'direct01')
      assert(result.text === setup.body)
      assert(calls.length === 1)
      assert(calls[0].init.method === 'GET')
${paramAsserts}`)}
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
    generateDirectGraphqlJs('list', entity, listPoint)
    return
  }

  const listParams = listPoint.g?.params || []
  const listPath = normalizePathParams(pointParts(listPoint), listParams, listPoint.r?.param) + pointSlash(listPoint)

  const liveParams = listParams.map((p: any) => ({ name: p.n, key: liveIdKey(entity, p) }))
  const liveQueryLines = liveQueryLinesJs(listPoint)

  const paramAsserts = listParams.map((p: any, i: number) =>
    '      assert(calls[0].url.includes(\'direct0' + (i + 1) + '\'))\n').join('')

  let paramsBlock = ''
  if (listParams.length > 0 || '' !== liveQueryLines) {
    const liveLines = liveQueryLines + liveParams.map((lp: any) =>
      `      ${jsProp('params', lp.name)} = setup.idmap[${lit(lp.key)}]\n`).join('')
    const mockLines = listParams.map((p: any, i: number) =>
      `      ${jsProp('params', p.n)} = 'direct0${i + 1}'`).join('\n')

    paramsBlock = `    const params = {}
    const query = {}
    if (setup.live) {
${liveLines}    }${mockLines ? ` else {
${mockLines}
    }` : ''}
`
  } else {
    paramsBlock = `    const params = {}
    const query = {}
`
  }

  const skipMissingLine = 0 < liveParams.length
    ? `    if (skipIfMissingIds(t, setup, ${JSON.stringify(liveParams.map((lp: any) => lp.key))}, LIVE_STRICT)) return\n`
    : ''

  Content(`
  test('direct-list-${entity.name}', async (t) => {
    if (liveScenariosActive()) { t.skip('Covered by live operation scenarios'); return }
    const setup = directSetup([{ id: 'direct01' }, { id: 'direct02' }])
${getOnlyKeysLine(model, entity, 'direct-list-' + entity.name, liveParams.map((lp: any) => lp.key))}${skipMissingLine}    const { client, calls } = setup

${paramsBlock}
    const result = await client.direct({
      path: ${lit(listPath)},
      method: 'GET',
      params,
      query,
    })

${liveChecks('list', 'Array.isArray(result.data)', 'no list', `      assert(result.ok === true)
      assert(result.status === 200)
      assert(Array.isArray(result.data))
      assert(result.data.length === 2)
      assert(result.text === setup.body)
      assert(calls.length === 1)
      assert(calls[0].init.method === 'GET')
${paramAsserts}`)}
  })
`)
}


// GraphQL-backed op needs POST+body, not a REST-shaped GET+params direct()
// call — reuse apidef's own point.gq.doc via the SDK's graphql() hatch.
// Mirrors TestDirect_ts.ts's generateDirectGraphql.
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


function generateDirectGraphqlJs(
  opname: 'load' | 'list',
  entity: ModelEntity,
  point: any,
) {
  const doc: string = point.gq.doc
  const vars: any[] = point.gq.vars || []

  const mockVarLines = vars.map((v: any, i: number) =>
    `      variables[${JSON.stringify(v.name)}] = 'direct0${i + 1}'`).join('\n')

  // A live call sends only the variables the document cannot run without.
  const liveVars = vars.filter((v: any) => String(v.gqltype || '').endsWith('!'))
  const liveKeys = liveVars.map((v: any) => liveIdKey(entity, { n: v.from || v.name }))
  const liveVarLines = liveVars.map((v: any, i: number) =>
    `      variables[${JSON.stringify(v.name)}] = setup.idmap[${lit(liveKeys[i])}]`).join('\n')
  const skipMissingLine = 0 < liveKeys.length
    ? `    if (skipIfMissingIds(t, setup, ${JSON.stringify(liveKeys)}, LIVE_STRICT)) return\n`
    : ''

  // Asserted against the OUTGOING request body, not the mocked response —
  // response-shape correctness is the entity-level tests' job.
  const varAsserts = vars.map((v: any, i: number) =>
    `      assert(sent.variables[${JSON.stringify(v.name)}] === 'direct0${i + 1}')\n`).join('')

  Content(`
  test('direct-${opname}-${entity.name}', async (t) => {
    if (liveScenariosActive()) { t.skip('Covered by live operation scenarios'); return }
    const setup = directSetup()
${getOnlySkip(point)}${skipMissingLine}    const { client, calls } = setup

    const variables = {}
    if (setup.live) {
${liveVarLines || '      // no variables'}
    } else {
${mockVarLines || '      // no variables'}
    }

    const result = await client.graphql(${JSON.stringify(doc)}, variables)

${liveChecks(opname, 'null != result.data', 'no data', `      assert(result.ok === true)
      assert(result.status === 200)
      assert(null != result.data)
      assert(calls.length === 1)
      assert(calls[0].init.method === 'POST')
      const sent = JSON.parse(calls[0].init.body)
      assert(sent.query === ${JSON.stringify(doc)})
${varAsserts}`)}
  })
`)
}


function jsLit(value: any): string {
  return 'string' === typeof value ? litString(LANG, value) : String(value)
}


// A live request sends each required query parameter's example.
function liveQueryLinesJs(point: any): string {
  return liveQueryExamples(point)
    .map(([name, ex]) => `      ${jsProp('query', name)} = ${jsLit(ex)}\n`).join('')
}


// The *_ENTID key a live test reads a parameter's value from.
function liveIdKey(entity: ModelEntity, param: { n: string }): string {
  return ('id' === param.n ? entity.name : param.n.replace(/_id$/, '')) + '01'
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


function normalizePathParams(
  parts: string[],
  params: any[],
  rename?: Record<string, string>
): string {
  return parts.map((part: string) => {
    // Replace each {paramName} occurrence within the part.
    // Handles both simple parts like "{id}" and compound parts like
    // "{outputFields}.{format}" that contain multiple parameters.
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
