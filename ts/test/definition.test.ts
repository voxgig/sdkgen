
import { test, describe } from 'node:test'
import { ok, strictEqual, deepStrictEqual, rejects } from 'node:assert'

import { readFileSync } from 'node:fs'
import Path from 'node:path'

import { transform } from 'sucrase'
import { operationFacts } from '@voxgig/apidef'

import { applyFacts, definitionPlan, pointCredentials } from '../dist/sdkgen.js'


const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')


// Lob's shapes: a page composed with allOf, HTTP Basic with the key as the
// user, and a path parameter renamed in the model.
const DEF: any = {
  openapi: '3.0.3',
  info: { title: 'lob', version: '1' },
  security: [{ basicAuth: [] }],
  components: { securitySchemes: { basicAuth: { type: 'http', scheme: 'basic' } } },
  paths: {
    '/addresses': {
      get: {
        parameters: [{ in: 'query', name: 'limit', schema: { type: 'integer' } }],
        responses: {
          '200': {
            content: {
              'application/json': {
                schema: { allOf: [{ properties: { count: { type: 'integer' } } }] },
                example: {
                  data: [{ id: 'adr_1' }, { id: 'adr_2' }, { id: 'adr_3' }, { id: 'adr_4' }],
                  object: 'list',
                  count: 4,
                },
              },
            },
          },
        },
      },
    },
    '/addresses/{adr_id}': {
      parameters: [{ in: 'path', name: 'adr_id', required: true, schema: { type: 'string' } }],
      get: {
        responses: {
          '200': {
            content: { 'application/json': { schema: { properties: {
              id: { type: 'string' }, name: { type: 'string' },
            } } } },
          },
        },
      },
      delete: {
        responses: { '200': { content: { 'application/json': { example: { id: 'adr_1', deleted: true } } } } },
      },
    },
  },
}

const MODEL: any = {
  main: { kit: { entity: { address: {
    name: 'address',
    id: { field: 'id', name: 'id' },
    op: {
      list: { points: [{ m: 'GET', o: '/addresses', q: { exist: ['limit'] }, g: { query: [{ n: 'limit' }] } }] },
      load: { points: [{ m: 'GET', o: '/addresses/{adr_id}', q: { exist: ['id'] },
        g: { params: [{ n: 'id', or: 'adr_id' }] }, r: { param: { adr_id: 'id' } } }] },
      remove: { points: [{ m: 'DELETE', o: '/addresses/{adr_id}', q: { exist: ['id'] },
        g: { params: [{ n: 'id', or: 'adr_id' }] } }] },
    },
  } } } },
}

// What apidef publishes for a build: the resolved definition, looked up per point.
const ctx$ = { model: MODEL, meta: { apidef: {
  operation: (m: string, o: string) => operationFacts(DEF, { m, o }),
} } }


// The load point when the address it answers with has this schema and no example.
function loadWith(schema: any): any {
  const def = { ...DEF, paths: { ...DEF.paths, '/addresses/{adr_id}': {
    ...DEF.paths['/addresses/{adr_id}'],
    get: { responses: { '200': { content: { 'application/json': { schema } } } } },
  } } }
  return definitionPlan({ ...ctx$, meta: { apidef: {
    operation: (m: string, o: string) => operationFacts(def, { m, o }),
  } } }).find((p: any) => 'load' === p.op)!
}

const record = (id: any) => ({ type: 'object', properties: { id, name: { type: 'string' } } })

// SMSAPI's sent message: its id, a string $ref, gets a description from an
// allOf around it, as the siblings of a $ref are ignored in OpenAPI 3.0.
const ID = { type: 'string', format: 'oid', example: 'adr_1' }
const DESCRIBED_ID = { allOf: [ID, { description: 'The address id.' }] }


describe('definitionPlan', () => {

  const plan = definitionPlan(ctx$)
  const point = (op: string) => plan.find((p: any) => op === p.op)!

  test('one point per operation, read from the definition', () => {
    deepStrictEqual(plan.map((p: any) => p.op + ' ' + p.method + ' ' + p.path), [
      'list GET /addresses',
      'load GET /addresses/{adr_id}',
      'remove DELETE /addresses/{adr_id}',
    ])
  })

  test('the credential comes from the security scheme', () => {
    deepStrictEqual(point('load').auth, [[{ in: 'header', name: 'authorization', scheme: 'basic' }]])
  })

  test('a renamed path parameter keeps its wire name and its model name', () => {
    deepStrictEqual(point('load').args, [{ name: 'id', wire: 'adr_id', value: 'p1' }])
    deepStrictEqual(point('load').query, [])
  })

  // Released apidef writes a snakified `or`, `campaign_id` for `{campaignId}`.
  // The placeholder keeps its place in the path, so position pairs the names.
  test('a path placeholder is paired by position, whatever `or` holds', () => {
    const def = { ...DEF, paths: { '/campaigns/{campaignId}': {
      parameters: [{ in: 'path', name: 'campaignId', required: true, example: 'cmp_1',
        schema: { type: 'string' } }],
      get: { responses: { '200': { content: { 'application/json': { example: { id: 'cmp_1' } } } } } },
    } } }
    const model = { main: { kit: { entity: { campaign: {
      name: 'campaign', id: { field: 'id', name: 'id' },
      op: { load: { points: [{ m: 'GET', o: '/campaigns/{campaignId}', q: { exist: ['id'] },
        s: [{ lit: 'campaigns' }, { var: 'id' }],
        g: { params: [{ n: 'id', or: 'campaign_id' }] }, r: { param: { campaignId: 'id' } } }] } },
    } } } } }
    const [load] = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    deepStrictEqual(load.args, [{ name: 'id', wire: 'campaignId', value: 'cmp_1' }])
  })

  // Lob's uploads, where a list point selected by `campaign_id` sits beside
  // one selected by nothing. The latter's test leaves `campaign_id` out.
  const uploads = (listOp: any) => {
    const def = { ...DEF, paths: { '/uploads': { get: {
      parameters: [{ in: 'query', name: 'campaignId' }, { in: 'query', name: 'resource_ids' }],
      responses: { '200': { content: { 'application/json': { example: [] } } } },
    } } } }
    const model = { main: { kit: { entity: { upload: {
      name: 'upload', id: { field: 'id', name: 'id' }, op: { list: listOp },
    } } } } }
    return definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
  }
  const query = [{ n: 'campaign_id', or: 'campaignId' }, { n: 'resource_id', or: 'resource_ids' }]

  test('every query argument is sent, in the model spelling', () => {
    const [list] = uploads({ points: [{ m: 'GET', o: '/uploads', g: { query } }] })
    deepStrictEqual(list.select, { campaign_id: 'v1', resource_id: 'v1' })
    deepStrictEqual(list.query, ['campaignId', 'resource_ids'])
    deepStrictEqual(list.queryArgs, [
      { name: 'campaign_id', wire: 'campaignId' },
      { name: 'resource_id', wire: 'resource_ids' },
    ])
  })

  test('a query argument another point selects on stays out', () => {
    const plan = uploads({ points: [
      { m: 'GET', o: '/uploads', q: { exist: ['campaign_id'] }, g: { query } },
      { m: 'GET', o: '/uploads', g: { query } },
    ] })
    deepStrictEqual(plan.map((p: any) => p.select), [
      { campaign_id: 'v1', resource_id: 'v1' },
      { resource_id: 'v1' },
    ])
    deepStrictEqual(plan.map((p: any) => p.queryArgs.map((q: any) => q.name)), [
      ['campaign_id', 'resource_id'],
      ['resource_id'],
    ])
  })

  // SMSAPI declares `username` with no `in`, which the model reads as a
  // query argument. A create sends its input as the body.
  test('only a declared query argument of a match must arrive', () => {
    const def = { ...DEF, paths: { '/groups': {
      get: {
        parameters: [{ name: 'username' }, { in: 'query', name: 'limit' }],
        responses: { '200': { content: { 'application/json': { example: [] } } } },
      },
      post: {
        parameters: [{ in: 'query', name: 'dry_run' }],
        responses: { '201': { content: { 'application/json': { example: { id: 'g1' } } } } },
      },
    } } }
    const model = { main: { kit: { entity: { group: {
      name: 'group', id: { field: 'id', name: 'id' }, op: {
        list: { points: [{ m: 'GET', o: '/groups',
          g: { query: [{ n: 'username' }, { n: 'limit' }] } }] },
        create: { points: [{ m: 'POST', o: '/groups', g: { query: [{ n: 'dry_run' }] } }] },
      },
    } } } } }
    const plan = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    deepStrictEqual(Object.fromEntries(plan.map((p: any) => [p.op, p.queryArgs])), {
      list: [{ name: 'limit', wire: 'limit' }],
      create: [],
    })
  })

  test('an inactive operation is left out', () => {
    deepStrictEqual(uploads({ active: false, points: [{ m: 'GET', o: '/uploads' }] }), [])
  })

  // Novu's workflow has a patch beside its update, and every target generates
  // both. An op outside the six has no method to call, so it is left out.
  test('a patch is planned, and an operation no target generates is left out', () => {
    const response = { responses: { '200': { content: { 'application/json': { example: { id: 'w1' } } } } } }
    const def = { ...DEF, paths: {
      '/workflows/{id}': {
        parameters: [{ in: 'path', name: 'id', required: true, schema: { type: 'string' } }],
        put: response,
        patch: response,
      },
      '/workflows/{id}/copy': {
        parameters: [{ in: 'path', name: 'id', required: true, schema: { type: 'string' } }],
        post: response,
      },
    } }
    const g = { params: [{ n: 'id', or: 'id' }] }
    const model = { main: { kit: { entity: { workflow: {
      name: 'workflow', id: { field: 'id', name: 'id' }, op: {
        update: { points: [{ m: 'PUT', o: '/workflows/{id}', q: { exist: ['id'] }, g }] },
        patch: { points: [{ m: 'PATCH', o: '/workflows/{id}', q: { exist: ['id'] }, g }] },
        copy: { points: [{ m: 'POST', o: '/workflows/{id}/copy', q: { exist: ['id'] }, g }] },
      },
    } } } } }
    const plan = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    deepStrictEqual(plan.map((p: any) => p.op + ' ' + p.method), ['update PUT', 'patch PATCH'])
  })

  // Novu selects every point on its `idempotency-key` header. The argument
  // is sent, as a header, never as a selector in the query.
  test('a header argument is planned under its definition name', () => {
    const def = { ...DEF, paths: { '/uploads': { get: {
      parameters: [{ in: 'header', name: 'Idempotency-Key', example: 'k-1' }],
      responses: { '200': { content: { 'application/json': { example: [] } } } },
    } } } }
    const model = { main: { kit: { entity: { upload: {
      name: 'upload', id: { field: 'id', name: 'id' }, op: { list: { points: [{
        m: 'GET', o: '/uploads', q: { exist: ['idempotency_key'] },
        g: { header: [{ n: 'idempotency_key', or: 'Idempotency-Key' }] },
      }] } },
    } } } } }
    const [list] = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    deepStrictEqual(list.headers, [{ name: 'idempotency_key', wire: 'Idempotency-Key', value: 'k-1' }])
    deepStrictEqual(list.select, {})
  })

  // A cookie argument is sent in the cookie header, under the definition's
  // name, never as a selector in the query.
  test('a cookie argument is planned under its definition name', () => {
    const def = { ...DEF, paths: { '/uploads': { get: {
      parameters: [{ in: 'cookie', name: 'SESSIONID', example: 's-1' }],
      responses: { '200': { content: { 'application/json': { example: [] } } } },
    } } } }
    const model = { main: { kit: { entity: { upload: {
      name: 'upload', id: { field: 'id', name: 'id' }, op: { list: { points: [{
        m: 'GET', o: '/uploads', q: { exist: ['session_id'] },
        g: { cookie: [{ n: 'session_id', or: 'SESSIONID' }] },
      }] } },
    } } } } }
    const [list] = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    deepStrictEqual(list.cookies, [{ name: 'session_id', wire: 'SESSIONID', value: 's-1' }])
    deepStrictEqual(list.select, {})
  })

  // A definition may keep the line break of a signature it quotes, which no
  // header can hold.
  test('an example of several lines is sent on one', () => {
    const def = { ...DEF, paths: { '/uploads': { get: {
      parameters: [
        { in: 'header', name: 'Signature', example: 'keyId="k1",\n  algorithm="a1"\n' },
        { in: 'cookie', name: 'SESSIONID', example: 's-1\r\n' },
      ],
      responses: { '200': { content: { 'application/json': { example: [] } } } },
    } } } }
    const model = { main: { kit: { entity: { upload: {
      name: 'upload', id: { field: 'id', name: 'id' }, op: { list: { points: [{
        m: 'GET', o: '/uploads',
        g: { header: [{ n: 'signature', or: 'Signature' }], cookie: [{ n: 'session_id', or: 'SESSIONID' }] },
      }] } },
    } } } } }
    const [list] = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    deepStrictEqual(list.headers,
      [{ name: 'signature', wire: 'Signature', value: 'keyId="k1", algorithm="a1"' }])
    deepStrictEqual(list.cookies, [{ name: 'session_id', wire: 'SESSIONID', value: 's-1' }])
  })

  test('the names of the query a path writes itself are declared', () => {
    const path = '/uploads/{upload_id}/pic?key={API_KEY}&size=full'
    const def = { ...DEF, paths: { [path]: { get: {
      parameters: [
        { in: 'path', name: 'upload_id', required: true, schema: { type: 'string' } },
        { in: 'path', name: 'API_KEY', required: true, schema: { type: 'string' } },
        { in: 'query', name: 'v', schema: { type: 'string' } },
      ],
      responses: { '200': { content: { 'application/json': { example: { id: 'up_1' } } } } },
    } } } }
    const model = { main: { kit: { entity: { upload: {
      name: 'upload', id: { field: 'id', name: 'id' }, op: { load: { points: [{
        m: 'GET', o: path, q: { exist: ['id', 'api_key'] },
        g: {
          params: [{ n: 'id', or: 'upload_id' }, { n: 'api_key', or: 'API_KEY' }],
          query: [{ n: 'v', or: 'v' }],
        },
      }] } },
    } } } } }
    const [load] = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    deepStrictEqual(load.args.map((arg: any) => arg.wire), ['upload_id', 'API_KEY'])
    deepStrictEqual(load.query, ['v', 'key', 'size'])
  })

  // A query parameter may share its call name with a cookie: the SDK sends
  // both from one value, so the query argument stays planned and the pair
  // takes the cookie's value.
  test('a query argument that shares a cookie name stays in the plan', () => {
    const def = { ...DEF, paths: { '/uploads': { get: {
      parameters: [
        { in: 'query', name: 'lang', example: 'en' },
        { in: 'cookie', name: 'lang', example: 'fr' },
      ],
      responses: { '200': { content: { 'application/json': { example: [] } } } },
    } } } }
    const model = { main: { kit: { entity: { upload: {
      name: 'upload', id: { field: 'id', name: 'id' }, op: { list: { points: [{
        m: 'GET', o: '/uploads',
        g: { query: [{ n: 'lang', or: 'lang' }], cookie: [{ n: 'lang', or: 'lang' }] },
      }] } },
    } } } } }
    const [list] = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    deepStrictEqual(list.queryArgs, [{ name: 'lang', wire: 'lang' }])
    deepStrictEqual(list.cookies, [{ name: 'lang', wire: 'lang', value: 'fr' }])
    strictEqual(list.select.lang, 'fr')
  })

  // The runner feeds the call one value per name, so a header or cookie that
  // shares a call name with a path or header argument takes that sample.
  test('a header or cookie that shares a path or header name takes its sample', () => {
    const def = { ...DEF, paths: { '/uploads/{id}/items': { get: {
      parameters: [
        { in: 'path', name: 'id', example: 'up_1' },
        { in: 'header', name: 'X-Id', example: 'h-ex' },
        { in: 'header', name: 'X-Trace', example: 't-h' },
        { in: 'cookie', name: 'uid', example: 'c-ex' },
        { in: 'cookie', name: 'trace', example: 't-c' },
      ],
      responses: { '200': { content: { 'application/json': { example: [] } } } },
    } } } }
    const model = { main: { kit: { entity: { upload: {
      name: 'upload', id: { field: 'id', name: 'id' }, op: { list: { points: [{
        m: 'GET', o: '/uploads/{id}/items',
        g: {
          params: [{ n: 'id', or: 'id' }],
          header: [{ n: 'id', or: 'X-Id' }, { n: 'trace', or: 'X-Trace' }],
          cookie: [{ n: 'id', or: 'uid' }, { n: 'trace', or: 'trace' }],
        },
      }] } },
    } } } } }
    const [list] = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    deepStrictEqual(list.args, [{ name: 'id', wire: 'id', value: 'up_1' }])
    deepStrictEqual(list.headers, [
      { name: 'id', wire: 'X-Id', value: 'up_1' }, { name: 'trace', wire: 'X-Trace', value: 't-h' }])
    deepStrictEqual(list.cookies, [
      { name: 'id', wire: 'uid', value: 'up_1' }, { name: 'trace', wire: 'trace', value: 't-h' }])
  })

  // A header, cookie or query argument whose name the request body declares
  // too goes out in both, so the runner checks the body for it.
  test('an argument the request body declares too is checked in the body', () => {
    const body = { properties: {
      name: { type: 'string' }, locale: { type: 'string' }, theme: { type: 'string' },
      lang: { type: 'string' },
    } }
    const parameters = [
      { in: 'header', name: 'X-Locale', example: 'en' }, { in: 'header', name: 'X-Trace' },
      { in: 'cookie', name: 'theme' }, { in: 'query', name: 'lang' }, { in: 'query', name: 'verbose' },
    ]
    const responses = { '200': { content: { 'application/json': { example: {} } } } }
    const def = { ...DEF, paths: {
      '/uploads': {
        post: { parameters, requestBody: { content: { 'application/json': { schema: body } } }, responses },
        get: { parameters, responses },
      },
      '/uploads/{id}': { put: { parameters: [{ in: 'path', name: 'id' }, ...parameters,
        { in: 'body', name: 'body', schema: { allOf: [{ properties: { locale: {} } }] } }], responses } },
    } }
    const g = {
      header: [{ n: 'locale', or: 'X-Locale' }, { n: 'trace', or: 'X-Trace' }],
      cookie: [{ n: 'theme', or: 'theme' }],
      query: [{ n: 'lang', or: 'lang' }, { n: 'verbose', or: 'verbose' }],
    }
    const model = { main: { kit: { entity: { upload: {
      name: 'upload', id: { field: 'id', name: 'id' }, op: {
        create: { points: [{ m: 'POST', o: '/uploads', g }] },
        list: { points: [{ m: 'GET', o: '/uploads', g }] },
        update: { points: [{ m: 'PUT', o: '/uploads/{id}', q: { exist: ['id'] },
          g: { ...g, params: [{ n: 'id', or: 'id' }] } }] },
      },
    } } } } }
    const plan = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    const of = (op: string) => plan.find((p: any) => op === p.op)!
    deepStrictEqual(of('create').bodyArgs, ['locale', 'theme', 'lang'])
    deepStrictEqual(of('update').bodyArgs, ['locale'])
    strictEqual(of('list').bodyArgs, undefined)
  })

  // The SDK leaves a read-only property out of the body, so the runner does
  // not look for it there.
  test('a read-only property the request body declares is not checked in the body', () => {
    const body = {
      properties: {
        name: { type: 'string' }, locale: { type: 'string' },
        version: { type: 'string', readOnly: true },
      },
      allOf: [{ properties: { theme: { type: 'string', readOnly: true } } }],
    }
    const parameters = [
      { in: 'header', name: 'X-Locale' }, { in: 'cookie', name: 'theme' },
      { in: 'query', name: 'version' },
    ]
    const responses = { '200': { content: { 'application/json': { example: {} } } } }
    const def = { ...DEF, paths: {
      '/uploads': {
        post: { parameters, requestBody: { content: { 'application/json': { schema: body } } }, responses },
      },
      '/uploads/{id}': { put: { parameters: [{ in: 'path', name: 'id' }, ...parameters,
        { in: 'body', name: 'body', schema: { properties: {
          locale: {}, version: { readOnly: true },
        } } }], responses } },
    } }
    const g = {
      header: [{ n: 'locale', or: 'X-Locale' }],
      cookie: [{ n: 'theme', or: 'theme' }],
      query: [{ n: 'version', or: 'version' }],
    }
    const model = { main: { kit: { entity: { upload: {
      name: 'upload', id: { field: 'id', name: 'id' }, op: {
        create: { points: [{ m: 'POST', o: '/uploads', g }] },
        update: { points: [{ m: 'PUT', o: '/uploads/{id}', q: { exist: ['id'] },
          g: { ...g, params: [{ n: 'id', or: 'id' }] } }] },
      },
    } } } } }
    const plan = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    const of = (op: string) => plan.find((p: any) => op === p.op)!
    deepStrictEqual(of('create').bodyArgs, ['locale'])
    deepStrictEqual(of('update').bodyArgs, ['locale'])
  })

  test('the example is the sample, three items at most', () => {
    strictEqual(point('list').sample.data.length, 3)
    deepStrictEqual(point('list').query, ['limit'])
    strictEqual(point('list').select.limit, 'v1')
  })

  test('a schema with no example is synthesized', () => {
    deepStrictEqual(point('load').sample, { id: 'x', name: 'x' })
  })

  for (const [what, id, value] of [
    ['an allOf that describes a $ref to a string is that string', DESCRIBED_ID, 'adr_1'],
    ['an allOf that also makes it nullable is that string',
      { allOf: [{ nullable: true }, ID, { description: 'The address id, if any.' }] }, 'adr_1'],
    ['a described scalar with no example of its own is synthesized',
      { allOf: [{ type: 'integer' }, { description: 'The address number.' }] }, 1],
  ] as [string, any, any][]) {
    test(what, () => {
      deepStrictEqual(loadWith(record(id)).sample, { id: value, name: 'x' })
    })
  }

  test('an allOf that only annotates gives nothing, as a bare description does', () => {
    deepStrictEqual(loadWith(record({ allOf: [{ description: 'The address id.' }] })).sample,
      { name: 'x' })
    deepStrictEqual(loadWith(record({ description: 'The address id.' })).sample, { name: 'x' })
  })

  test('an allOf of objects still merges them', () => {
    deepStrictEqual(loadWith({ allOf: [
      { properties: { id: { type: 'string', example: 'adr_1' } } },
      { type: 'object', properties: { name: { type: 'string' }, count: { type: 'integer' } } },
      { description: 'An address.' },
    ] }).sample, { id: 'adr_1', name: 'x', count: 1 })
  })

  // A part's type alone gives a placeholder, which loses to what another part declares.
  for (const [what, allOf, value] of [
    ['an enum after the type', [{ type: 'string' }, { enum: ['active', 'closed'] }], 'active'],
    ['an enum before the type', [{ enum: ['active', 'closed'] }, { type: 'string' }], 'active'],
    ['an example after the type', [{ type: 'string' }, { example: 'declared-id' }], 'declared-id'],
    ['an example before the type', [{ example: 'declared-id' }, { type: 'string' }], 'declared-id'],
    ['examples after the type', [{ type: 'string' }, { examples: ['listed-id', 'other'] }], 'listed-id'],
    ['examples before the type', [{ examples: ['listed-id', 'other'] }, { type: 'string' }], 'listed-id'],
    ['a default after the type', [{ type: 'string' }, { default: 'fallback' }], 'fallback'],
    ['a default before the type', [{ default: 'fallback' }, { type: 'string' }], 'fallback'],
    ['an example over an enum and a default', [{ default: 'fallback' },
      { type: 'string', enum: ['active', 'closed'] }, { example: 'closed' }], 'closed'],
    ['an example over an enum and a default, reversed', [{ example: 'closed' },
      { type: 'string', enum: ['active', 'closed'] }, { default: 'fallback' }], 'closed'],
    ['an enum over a default', [{ default: 'fallback' }, { type: 'string', enum: ['active'] }], 'active'],
    ['an enum over a default, reversed', [{ type: 'string', enum: ['active'] }, { default: 'fallback' }],
      'active'],
  ] as [string, any[], any][]) {
    test('an allOf takes the value a part declares: ' + what, () => {
      deepStrictEqual(loadWith(record({ allOf })).sample, { id: value, name: 'x' })
    })
  }

  test('no resolved definition, no plan', () => {
    deepStrictEqual(definitionPlan({ model: MODEL, meta: {} }), [])
  })

  // LearnWorlds declares no security scheme, and an Authorization header
  // parameter on every operation. Its project switches auth on, and the SDK's
  // credential goes in that header; with no switch the SDK places none.
  test('a header parameter in the credential header is left to the credential', () => {
    const def = { ...DEF, security: undefined, components: {}, paths: { '/courses': { get: {
      parameters: [
        { in: 'header', name: 'Authorization', schema: { type: 'string' } },
        { in: 'header', name: 'Lw-Client', schema: { type: 'string' } },
      ],
      responses: { '200': { content: { 'application/json': { example: [] } } } },
    } } } }
    const headers = (kit: any) => definitionPlan({ model: { main: { kit: { info: { auth: false },
      entity: { course: {
        name: 'course', id: { field: 'id' }, op: { list: { points: [{ m: 'GET', o: '/courses',
          g: { header: [{ n: 'authorization', or: 'Authorization' }, { n: 'lw_client', or: 'Lw-Client' }] },
        }] } },
      } }, ...kit } } }, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })[0].headers
    deepStrictEqual(headers({ config: { auth: { active: true } } }),
      [{ name: 'lw_client', wire: 'Lw-Client', value: 'h1' }])
    deepStrictEqual(headers({}), [
      { name: 'authorization', wire: 'Authorization', value: 'h1' },
      { name: 'lw_client', wire: 'Lw-Client', value: 'h2' },
    ])
  })

  // An API that also declares its session cookie as a parameter: the SDK's
  // credential goes in that cookie, replacing whatever the test would send.
  test('a cookie parameter in the credential cookie is left to the credential', () => {
    const def = { ...DEF, security: undefined,
      components: { securitySchemes: { session: { type: 'apiKey', in: 'cookie', name: 'SESSIONID' } } },
      paths: { '/uploads': { get: {
        security: [{ session: [] }],
        parameters: [
          { in: 'cookie', name: 'SESSIONID', example: 's-1' },
          { in: 'cookie', name: 'theme', example: 'dark' },
        ],
        responses: { '200': { content: { 'application/json': { example: [] } } } },
      } } } }
    const model = { main: { kit: {
      info: { security: { scheme: 'session', type: 'apiKey', in: 'cookie', name: 'SESSIONID' } },
      entity: { upload: {
        name: 'upload', id: { field: 'id', name: 'id' }, op: { list: { points: [{
          m: 'GET', o: '/uploads',
          g: { cookie: [{ n: 'session_id', or: 'SESSIONID' }, { n: 'theme', or: 'theme' }] },
        }] } },
      } } } } }
    const [list] = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    deepStrictEqual(list.cookies, [{ name: 'theme', wire: 'theme', value: 'dark' }])
  })

  // A call's own value can go out in the credential's place, so an API that
  // declares its key as a parameter too would be sent the test's value.
  describe('a parameter under the credential\'s own name', () => {
    const KEYS: [string, string, string][] =
      [['header', 'X-Key', 'x-key'], ['cookie', 'sid', 'sid'], ['query', 'api_key', 'api_key']]

    // Plans an API with this key, whose routes each declare it as a parameter.
    const keyed = (place: string, name: string, required: boolean, ...routes: string[]) =>
      routed(place, name, routes.map((o): [string, boolean] => [o, required]))
    const routed = (place: string, name: string, routes: [string, boolean][]) => {
      const scheme = { type: 'apiKey', in: place, name }
      const path = (o: string) => (o.match(/\{(\w+)\}/g) || []).map((p) => p.slice(1, -1))
      const def = { ...DEF, security: [{ key: [] }], components: { securitySchemes: { key: scheme } },
        paths: Object.fromEntries(routes.map(([o, required]) => [o, { get: {
          parameters: [{ in: place, name, required }, { in: 'query', name: 'page', example: 2 },
            ...path(o).map((p) => ({ in: 'path', name: p, required: true }))],
          responses: { '200': { content: { 'application/json': { example: [] } } } },
        } }])) }
      const points = routes.map(([o, required]) => ({ m: 'GET', o,
        q: { exist: [...path(o), ...(required ? ['my_key'] : [])] },
        g: {
          params: path(o).map((p) => ({ n: p })),
          query: [{ n: 'page' }],
          ...{ [place]: [{ n: 'my_key', or: name, r: required }, ...('query' === place ? [{ n: 'page' }] : [])] },
        } }))
      const model = applyFacts({ name: 'shop', main: { kit: {
        info: { security: { scheme: 'key', ...scheme } }, config: {},
        entity: { book: { name: 'book', id: { field: 'id' }, op: { list: { points } } } },
      } } })
      return definitionPlan({ model, meta: { apidef: { operation: (m: string, o: string) => operationFacts(def, { m, o }) } } })
    }
    const passed = (point: any) => [...point.args, ...point.headers, ...point.cookies]
      .map((arg: any) => arg.name).concat(Object.keys(point.select))

    for (const [place, name, wire] of KEYS) {
      for (const required of [false, true]) {
        test('is left to the credential in a ' + place + ', ' + (required ? 'required' : 'optional'), () => {
          for (const routes of [['/books'], ['/books', '/authors/{author_id}/books']]) {
            const plan = keyed(place, name, required, ...routes)
            deepStrictEqual(plan.map((point: any) => point.path), routes)
            for (const point of plan) {
              ok(!passed(point).includes('my_key'), JSON.stringify(point))
              deepStrictEqual(point.auth, [[{ in: place, name: wire }]])
            }
          }
        })
      }

      // Without it the SDK cannot tell the first two apart.
      test('is passed in a ' + place + ' where only it chooses the route, and no credential is checked there', () => {
        const plan = routed(place, name, [['/mine', true], ['/books', false], ['/authors/{author_id}/books', true]])
        deepStrictEqual(plan.map((point: any) => [point.path, passed(point).includes('my_key'), point.auth]), [
          ['/mine', true, null],
          ['/books', false, [[{ in: place, name: wire }]]],
          ['/authors/{author_id}/books', false, [[{ in: place, name: wire }]]],
        ])
      })
    }

    test('is passed where the path has the name too', () => {
      const [list] = keyed('query', 'my_key', false, '/keys/{my_key}/books')
      deepStrictEqual([list.args.map((a: any) => a.name), list.auth], [['my_key'], null])
    })
  })

  // Petstore secures its pets with OAuth and its store with an API key, and
  // its SDK sends the API key. A pet operation cannot be checked for OAuth.
  test('only the alternatives the SDK scheme meets are checked', () => {
    const def = { ...DEF, security: undefined,
      components: { securitySchemes: {
        api_key: { type: 'apiKey', in: 'header', name: 'api_key' },
        petstore_auth: { type: 'oauth2', flows: {} },
      } },
      paths: {
        '/pet': { get: { security: [{ petstore_auth: [] }],
          responses: { '200': { content: { 'application/json': { example: [] } } } } } },
        '/store': { get: { security: [{ api_key: [] }],
          responses: { '200': { content: { 'application/json': { example: [] } } } } } },
        '/either': { get: { security: [{ petstore_auth: [] }, { api_key: [] }],
          responses: { '200': { content: { 'application/json': { example: [] } } } } } },
      } }
    const list = (o: string) => ({ list: { points: [{ m: 'GET', o }] } })
    const model = { main: { kit: {
      info: { security: { scheme: 'api_key', type: 'apiKey', in: 'header', name: 'api_key' } },
      entity: {
        pet: { name: 'pet', id: { field: 'id' }, op: list('/pet') },
        store: { name: 'store', id: { field: 'id' }, op: list('/store') },
        either: { name: 'either', id: { field: 'id' }, op: list('/either') },
      },
    } } }
    const plan = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    const api = [[{ in: 'header', name: 'api_key' }]]
    deepStrictEqual(Object.fromEntries(plan.map((p: any) => [p.entity, p.auth])),
      { pet: null, store: api, either: api })
  })

  // Hanko lists its cookie first and a bearer token beside it; the project
  // sends the bearer token, so the operations are checked for that.
  test('the alternative the configured placement meets is the one checked', () => {
    const def = { ...DEF, security: undefined,
      components: { securitySchemes: {
        CookieAuth: { type: 'apiKey', in: 'cookie', name: 'hanko' },
        BearerTokenAuth: { type: 'http', scheme: 'bearer' },
      } },
      paths: {
        '/me': { get: { security: [{ CookieAuth: [] }, { BearerTokenAuth: [] }],
          responses: { '200': { content: { 'application/json': { example: [] } } } } } },
      } }
    const info = { security: { scheme: 'CookieAuth', type: 'apiKey', in: 'cookie', name: 'hanko',
      prefix: '', alternatives: [[{ scheme: 'BearerTokenAuth', type: 'http', in: 'header',
        name: 'Authorization', prefix: 'Bearer' }]] } }
    const plan = (config?: any) => definitionPlan({ model: { main: { kit: {
      info, ...(null == config ? {} : { config }),
      entity: { me: { name: 'me', id: { field: 'id' }, op: { list: { points: [{ m: 'GET', o: '/me' }] } } } },
    } } }, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })[0].auth
    deepStrictEqual(plan(), [[{ in: 'cookie', name: 'hanko' }]])
    deepStrictEqual(plan({ auth: { in: 'header', name: 'Authorization', prefix: 'Bearer' } }),
      [[{ in: 'header', name: 'authorization', scheme: 'bearer' }]])
    deepStrictEqual(plan({ auth: { in: 'query', name: 'token' } }), [[{ in: 'cookie', name: 'hanko' }]])
  })

  // A definition that declares no scheme: the guide declares one and states what
  // each operation needs, so only the model describes it.
  test('a scheme the guide declares is checked as the model describes it', () => {
    const def = { ...DEF, security: undefined, components: {}, paths: {
      '/models': { get: { security: [{ guided: [] }],
        responses: { '200': { content: { 'application/json': { example: [] } } } } } },
      '/health': { get: { security: [],
        responses: { '200': { content: { 'application/json': { example: [] } } } } } },
    } }
    const auth = (security: any, config: any = {}) => {
      const list = (o: string) => ({ list: { points: [{ m: 'GET', o }] } })
      const plan = definitionPlan({ model: { main: { kit: { info: { security }, config, entity: {
        model: { name: 'model', id: { field: 'id' }, op: list('/models') },
        health: { name: 'health', id: { field: 'id' }, op: list('/health') },
      } } } }, meta: { apidef: {
        operation: (m: string, o: string) => operationFacts(def, { m, o }),
      } } })
      return Object.fromEntries(plan.map((p: any) => [p.entity, p.auth]))
    }
    const key = { scheme: 'guided', type: 'apiKey', in: 'header', name: 'X-Api-Key', prefix: '' }
    const http = { scheme: 'guided', type: 'http', in: 'header', name: 'Authorization' }
    deepStrictEqual(auth(key), { model: [[{ in: 'header', name: 'x-api-key' }]], health: [] })
    deepStrictEqual(auth({ ...http, prefix: 'Bearer' }),
      { model: [[{ in: 'header', name: 'authorization', scheme: 'bearer' }]], health: [] })
    deepStrictEqual(auth({ ...http, prefix: 'Basic' }),
      { model: [[{ in: 'header', name: 'authorization', scheme: 'basic' }]], health: [] })
    deepStrictEqual(auth({ scheme: 'guided', type: 'hmac', hmac: {} }), { model: null, health: [] })
    // An alternative the project sends in place of the primary.
    const other = { scheme: 'other', type: 'apiKey', in: 'query', name: 'key', prefix: '' }
    deepStrictEqual(auth({ ...other, alternatives: [[key]] },
      { auth: { in: 'header', name: 'X-Api-Key' } }), { model: [[{ in: 'header', name: 'x-api-key' }]], health: [] })
  })

  // GitHub writes the example of its page of deployment rule apps as a list
  // of the page's parts, where the schema is an object.
  test('an example that contradicts its schema is no sample', () => {
    const page = { type: 'object', properties: { total_count: { type: 'integer' },
      apps: { type: 'array', items: { type: 'object' } } } }
    const def = { ...DEF, paths: { '/apps': { get: { responses: { '200': { content: {
      'application/json': { schema: page, example: [{ total_count: 1 }, { apps: [{ id: 1 }] }] },
    } } } } }, '/apps/{id}': {
      parameters: [{ in: 'path', name: 'id', required: true, schema: { type: 'string' } }],
      get: { responses: { '200': { content: { 'application/json': {
        schema: { type: 'array', items: { type: 'object' } }, example: { id: 1 },
      } } } } },
    } } }
    const model = { main: { kit: { entity: { app: {
      name: 'app', id: { field: 'id' }, op: {
        list: { points: [{ m: 'GET', o: '/apps' }] },
        load: { points: [{ m: 'GET', o: '/apps/{id}', q: { exist: ['id'] },
          g: { params: [{ n: 'id', or: 'id' }] } }] },
      },
    } } } } }
    const plan = definitionPlan({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    deepStrictEqual(plan.map((p: any) => p.sample), [null, null])
  })

  test('a model that switches auth off is not checked for it', () => {
    const off = { ...MODEL, main: { kit: { ...MODEL.main.kit, config: { auth: { active: false } } } } }
    ok(definitionPlan({ ...ctx$, model: off }).every((p: any) => null === p.auth))
  })

  // open-meteo applies its query key scheme to no operation, openfda makes it
  // optional and ip-data applies it. The client sends the key to all three.
  test('the query parameter the SDK sends its key in is planned, applied or not', () => {
    const answers = { responses: { '200': { content: { 'application/json': { example: [] } } } } }
    const def = { ...DEF, security: undefined,
      components: { securitySchemes: {
        ApiKeyAuth: { type: 'apiKey', in: 'query', name: 'apikey' },
      } },
      paths: {
        '/forecast': { get: answers },
        '/label': { get: { ...answers, security: [{}, { ApiKeyAuth: [] }] } },
        '/info': { get: { ...answers, security: [{ ApiKeyAuth: [] }] } },
      } }
    const list = (o: string) => ({ list: { points: [{ m: 'GET', o }] } })
    const plan = (kit: any) => definitionPlan({ model: { main: { kit: {
      info: { security: { scheme: 'ApiKeyAuth', type: 'apiKey', in: 'query', name: 'apikey' } },
      entity: {
        forecast: { name: 'forecast', id: { field: 'id' }, op: list('/forecast') },
        label: { name: 'label', id: { field: 'id' }, op: list('/label') },
        info: { name: 'info', id: { field: 'id' }, op: list('/info') },
      },
      ...kit,
    } } }, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } })
    const by = (points: any[]) =>
      Object.fromEntries(points.map((p: any) => [p.entity, [p.auth, p.ownQuery]]))

    deepStrictEqual(by(plan({})), {
      forecast: [[], 'apikey'],
      label: [[], 'apikey'],
      info: [[[{ in: 'query', name: 'apikey' }]], 'apikey'],
    })

    // The name prepareAuth places: the project's own, where it gives one.
    ok(plan({ config: { auth: { in: 'query', name: 'key' } } })
      .every((p: any) => 'key' === p.ownQuery))
    // A model that says `auth: false` is not checked for a credential, and
    // its prepareAuth sends one only where the project switches auth on.
    ok(plan({ info: { auth: false, security: { in: 'query', name: 'apikey' } } })
      .every((p: any) => null === p.auth && undefined === p.ownQuery))
    ok(plan({ info: { auth: false, security: { in: 'query', name: 'apikey' } },
      config: { auth: { active: true } } }).every((p: any) => null === p.auth && 'apikey' === p.ownQuery))
    ok(plan({ config: { auth: { active: false } } }).every((p: any) => undefined === p.ownQuery))
    ok(definitionPlan(ctx$).every((p: any) => undefined === p.ownQuery))
  })
})


// The test utility a runner reads the credential's options from, as an SDK
// whose primary is HTTP Basic has it.
const UTILITY = { credential: (value: any, second?: any) => ({ username: value, password: second }) }

function loadRunner(lang: 'ts' | 'js'): any {
  const text = readFileSync(Path.join(TM, lang, 'test', 'definition-runner.' + lang), 'utf8')
  const js = 'ts' === lang ? transform(text, { transforms: ['typescript', 'imports'] }).code : text
  const mod: any = { exports: {} }
  const load = (id: string) => './utility/index' === id ? UTILITY : require(id)
  new Function('exports', 'require', 'module', js)(mod.exports, load, mod)
  return mod.exports
}


// An SDK stand-in whose behaviour is a switch, so each defect the runner
// exists to catch can be switched on alone.
function fakeSDK(defect: '' | 'basic-blank' | 'basic-password' | 'unwrap' | 'query-echo' |
  'query-name' | 'query-drop' | 'header-query' | 'header-drop', keyQuery?: string) {
  return class {
    opts: any
    constructor(opts: any) { this.opts = opts }

    Address() {
      const opts = this.opts
      const send = async (method: string, path: string, match: any, query: any) => {
        if (null != keyQuery) query = { ...query, [keyQuery]: opts.username }
        const headers: any = {}
        if ('basic-blank' !== defect) {
          const pass = 'basic-password' === defect ? 'x' : opts.password
          headers.authorization = 'Basic ' + Buffer.from(opts.username + ':' + pass).toString('base64')
        }
        if (undefined !== match.idempotency_key) {
          if ('header-query' === defect) query = { ...query, idempotency_key: match.idempotency_key }
          else if ('header-drop' !== defect) headers['idempotency-key'] = match.idempotency_key
        }
        const qs = new URLSearchParams(Object.entries(query)
          .filter(([, v]) => undefined !== v) as [string, string][]).toString()
        const res = await opts.system.fetch(opts.base + path + (qs ? '?' + qs : ''),
          { method, headers })
        return res.json()
      }
      const wrap = (rec: any) => ({ data: () => rec })
      return {
        list: async (match: any) => {
          const name = 'query-name' === defect ? 'resource_id' : 'resource_ids'
          const body = await send('GET', '/addresses', match, 'query-drop' === defect ? {} :
            { limit: match.limit, [name]: match.resource_id })
          const records = 'unwrap' === defect ? body : body.data
          return Array.isArray(records) ? records.map(wrap) : []
        },
        load: async (match: any) => {
          const query = 'query-echo' === defect ? { id: match.id } : {}
          return wrap(await send('GET', '/addresses/' + match.id, match, query))
        },
        remove: async (match: any) => {
          return wrap(await send('DELETE', '/addresses/' + match.id, match, {}))
        },
      }
    }
  }
}


for (const [lang, runner] of [
  ['ts', loadRunner('ts')],
  ['js', loadRunner('js')],
] as [string, any][]) {
  describe(lang + ' definition runner', () => {

    const { runDefinitionPoint } = runner
    const plan = definitionPlan(ctx$)
    const point = (op: string) => plan.find((p: any) => op === p.op)!

    test('a correct SDK passes every point', async () => {
      for (const p of plan) {
        await runDefinitionPoint(fakeSDK(''), p)
      }
    })

    test('catches Basic auth left off the request', async () => {
      await rejects(runDefinitionPoint(fakeSDK('basic-blank'), point('load')),
        /credential not sent as the definition declares it/)
    })

    test('catches a password other than the secret the client was given', async () => {
      await rejects(runDefinitionPoint(fakeSDK('basic-password'), point('load')),
        /credential not sent as the definition declares it/)
    })

    test('catches a query parameter sent in the model spelling', async () => {
      const p = { ...point('list'), select: { limit: 2, resource_id: 'r1' },
        query: ['limit', 'resource_ids'] }
      await runDefinitionPoint(fakeSDK(''), p)
      await rejects(runDefinitionPoint(fakeSDK('query-name'), p),
        /query parameter not in the definition: resource_id/)
    })

    test('catches a declared query parameter never sent', async () => {
      await rejects(runDefinitionPoint(fakeSDK('query-drop'), point('list')),
        /query parameter not sent: limit/)
    })

    test('catches a list read at the envelope instead of its records', async () => {
      await rejects(runDefinitionPoint(fakeSDK('unwrap'), point('list')),
        /list read 0 records where the definition example holds 3/)
    })

    test('catches a path parameter echoed into the query', async () => {
      await rejects(runDefinitionPoint(fakeSDK('query-echo'), point('load')),
        /query parameter not in the definition: id/)
    })

    // open-meteo's operations apply no scheme, and its client still sends
    // the key under the name its scheme declares.
    test('the key the client sends in the query passes where no scheme applies', async () => {
      const p = { ...point('load'), auth: [], ownQuery: 'apikey' }
      await runDefinitionPoint(fakeSDK('', 'apikey'), p)
      await rejects(runDefinitionPoint(fakeSDK('', 'apikey'), { ...p, ownQuery: undefined }),
        /query parameter not in the definition: apikey/)
    })

    test('catches any other undeclared parameter beside the key', async () => {
      const p = { ...point('load'), auth: [], ownQuery: 'apikey' }
      await rejects(runDefinitionPoint(fakeSDK('', 'api_key'), p),
        /query parameter not in the definition: api_key/)
      await rejects(runDefinitionPoint(fakeSDK('query-echo', 'apikey'), p),
        /query parameter not in the definition: id/)
    })

    test('the key stands in for no declared argument a list must send', async () => {
      const p = { ...point('list'), auth: [], ownQuery: 'apikey' }
      await runDefinitionPoint(fakeSDK('', 'apikey'), p)
      await rejects(runDefinitionPoint(fakeSDK('query-drop', 'apikey'), p),
        /query parameter not sent: limit/)
    })

    const withHeader = () => ({ ...point('load'),
      headers: [{ name: 'idempotency_key', wire: 'Idempotency-Key', value: 'k1' }] })

    test('a header parameter sent as a header passes', async () => {
      await runDefinitionPoint(fakeSDK(''), withHeader())
    })

    test('catches a header parameter sent in the query', async () => {
      await rejects(runDefinitionPoint(fakeSDK('header-query'), withHeader()),
        /query parameter not in the definition: idempotency_key/)
    })

    test('catches a header parameter never sent', async () => {
      await rejects(runDefinitionPoint(fakeSDK('header-drop'), withHeader()),
        /header parameter not sent as a header: Idempotency-Key/)
    })

    // Neon wraps a branch beside the operations the change started.
    test('catches a record read at its envelope', async () => {
      const p = { ...point('load'), entity: 'branch',
        sample: { branch: { id: 'br_1' }, operations: [{ id: 'op_1' }] } }
      await rejects(runDefinitionPoint(fakeSDK(''), p),
        /the entity does not hold the record the definition example returns/)
    })

    // Novu's channel connection names its identity `identifier` and holds a
    // workspace with an `id` of its own, which is not the record's.
    test('a record with data of its own is not read through an inner object', async () => {
      const p = { ...point('load'), sample: { identifier: 'cc_1', workspace: { id: 'T1' } } }
      await runDefinitionPoint(fakeSDK(''), p)
    })

    // Apicurio's GitOps status is one record that holds a list of errors.
    test('a record that holds a list is not a page', async () => {
      const p = { ...point('list'), sample: { sync_state: 'IDLE', errors: [{ detail: 'x' }] } }
      await runDefinitionPoint(fakeSDK(''), p)
    })

    // A key that only contains a paging word is data, not paging.
    test('a record whose fields mention paging is not a page', async () => {
      const p = { ...point('list'), sample: { homepage: 'h', preview: 'p', errors: [{ detail: 'x' }] } }
      await runDefinitionPoint(fakeSDK(''), p)
    })

    // GitHub's check suite preferences hold the repository they belong to,
    // which has an `id` of its own.
    test('an object beside other data is not read as an envelope', async () => {
      const p = { ...point('load'), entity: 'check_suite_preference',
        sample: { preferences: { auto_trigger_checks: [] }, repository: { id: 7 } } }
      await runDefinitionPoint(fakeSDK(''), p)
    })

    test('an id described in an allOf is compared as the string it is', async () => {
      const p = loadWith(record(DESCRIBED_ID))
      await runDefinitionPoint(fakeSDK(''), p)
      const other = class extends fakeSDK('') {
        Address() {
          const ops = super.Address()
          return { ...ops, load: async (match: any) => {
            await ops.load(match)
            return { data: () => ({ id: 'adr_2', name: 'x' }) }
          } }
        }
      }
      await rejects(runDefinitionPoint(other, p),
        /the entity does not hold the record the definition example returns/)
    })

    // GitLab writes a NuGet route as `Packages\(\)`, which the URL parser
    // turns into slashes on the way out, for every client alike.
    test('a route is compared as the URL parser reads it', async () => {
      const p = { ...point('load'), path: '/packages\\(\\)', args: [], select: {}, sample: null }
      const sdk = (path: string) => class {
        opts: any
        constructor(opts: any) { this.opts = opts }
        Address() {
          return { load: async () => {
            const auth = 'Basic ' + Buffer.from(this.opts.username + ':' + this.opts.password).toString('base64')
            await this.opts.system.fetch(this.opts.base + path,
              { method: 'GET', headers: { authorization: auth } })
            return { data: () => ({}) }
          } }
        }
      }
      await runDefinitionPoint(sdk('/packages\\(\\)'), p)
      await rejects(runDefinitionPoint(sdk('/packages'), p), /route/)
    })
  })
}


// Media types: a negotiating load (cataas declares JPEG, PNG, HTML and JSON),
// an image-only load, a binary upload, a text upload and a bodiless remove.
const MEDIA_DEF: any = {
  openapi: '3.0.3',
  info: { title: 'cats', version: '1' },
  paths: {
    '/cats': {
      get: { responses: { '200': { content: { 'application/json': { example: [{ id: 'c1' }] } } } } },
      post: {
        requestBody: { content: { 'text/plain': { schema: { type: 'string' } } } },
        responses: { '201': { content: { 'application/json': { example: { id: 'c1' } } } } },
      },
    },
    '/cats/{cat_id}': {
      parameters: [{ in: 'path', name: 'cat_id', required: true, schema: { type: 'string' } }],
      get: {
        responses: { '200': { content: {
          'image/jpeg': {}, 'image/png': {}, 'text/html': {},
          'application/json': { example: { id: 'c1' } },
        } } },
      },
      put: {
        requestBody: { content: {
          'image/png': { schema: { type: 'string', format: 'binary' } },
          'image/jpeg': { schema: { type: 'string', format: 'binary' } },
        } },
        responses: { '200': { content: { 'image/png': {} } } },
      },
      delete: { responses: { '204': { description: 'gone' } } },
    },
  },
}

const MEDIA_POINT = (m: string, o: string, extra: any = {}) => ({
  m, o, q: { exist: o.includes('{') ? ['id'] : [] },
  g: o.includes('{') ? { params: [{ n: 'id', or: 'cat_id' }] } : {},
  ...extra,
})

const MEDIA_MODEL: any = {
  main: { kit: { entity: { cat: {
    name: 'cat',
    id: { field: 'id', name: 'id' },
    op: {
      list: { points: [MEDIA_POINT('GET', '/cats', { rs: { kind: 'json', media: 'application/json' } })] },
      create: { points: [MEDIA_POINT('POST', '/cats', { rb: { kind: 'raw', media: 'text/plain' } })] },
      load: { points: [MEDIA_POINT('GET', '/cats/{cat_id}')] },
      update: { points: [MEDIA_POINT('PUT', '/cats/{cat_id}')] },
      remove: { points: [MEDIA_POINT('DELETE', '/cats/{cat_id}')] },
    },
  } } } },
}

const BYTES = { rs: { kind: 'raw', media: 'image/png', binary: true } }
const THUMB = (m: string, extra: any = {}) => MEDIA_POINT(m, '/cats/{cat_id}/thumb',
  { q: { $action: 'thumb', exist: ['id'] }, ...extra })

// The cat's own bytes on its load, and a thumb slot read, at a size, and written
// under a label. The read takes a header and a cookie of its own.
const BYTES_MODEL: any = {
  main: { kit: { entity: { cat: {
    name: 'cat',
    id: { field: 'id', name: 'id' },
    op: {
      list: MEDIA_MODEL.main.kit.entity.cat.op.list,
      load: { points: [
        MEDIA_POINT('GET', '/cats/{cat_id}', BYTES),
        THUMB('GET', { ...BYTES, g: { params: [{ n: 'id', or: 'cat_id' }], query: [{ n: 'size' }],
          header: [{ n: 'trace_id', or: 'X-Trace-Id' }], cookie: [{ n: 'theme' }] } }),
      ] },
      update: { points: [
        MEDIA_POINT('PUT', '/cats/{cat_id}', { rb: { kind: 'raw', media: 'image/png', binary: true } }),
        THUMB('PUT', { ...BYTES, rb: { kind: 'raw', media: 'image/png', binary: true },
          g: { params: [{ n: 'id', or: 'cat_id' }], query: [{ n: 'label', or: 'thumb_label' }] } }),
      ] },
    },
  } } } },
}

const BYTES_DEF: any = { ...MEDIA_DEF, paths: {
  ...MEDIA_DEF.paths,
  '/cats/{cat_id}': { ...MEDIA_DEF.paths['/cats/{cat_id}'],
    get: { responses: { '200': { content: { 'image/png': {} } } } } },
  '/cats/{cat_id}/thumb': {
    parameters: MEDIA_DEF.paths['/cats/{cat_id}'].parameters,
    get: {
      parameters: [{ in: 'query', name: 'size', schema: { type: 'string' }, example: 'small' },
        { in: 'header', name: 'X-Trace-Id', schema: { type: 'string' }, example: 't-1' },
        { in: 'cookie', name: 'theme', schema: { type: 'string' }, example: 'dark blue' }],
      responses: { '200': { content: { 'image/png': {} } } },
    },
    put: { ...MEDIA_DEF.paths['/cats/{cat_id}'].put,
      parameters: [{ in: 'query', name: 'thumb_label', schema: { type: 'string' }, example: 'new' }] },
  },
} }

const mediaPlan = (def: any, model: any = MEDIA_MODEL) => definitionPlan({ model, meta: { apidef: {
  operation: (m: string, o: string) => operationFacts(def, { m, o }),
} } })


// Images that a POST makes from what it is sent, each under an action: JSON whose fields the
// definition requires, or requires none of, a form with files, a raw body, and one beside a load.
const MADE = (action: string, extra: any, bytes: any = BYTES) => MEDIA_POINT('POST',
  '/cats/{cat_id}/' + action, { ...bytes, q: { $action: action, exist: ['id'] }, ...extra })

const MADE_MODEL: any = {
  main: { kit: { entity: { cat: {
    name: 'cat',
    id: { field: 'id', name: 'id' },
    fields: { style: { n: 'style', h: 'style', t: '`$STRING`' } },
    op: {
      load: { points: [MEDIA_POINT('GET', '/cats/{cat_id}'), THUMB('GET', BYTES)] },
      create: { points: [
        MEDIA_POINT('POST', '/cats', { rb: { kind: 'raw', media: 'text/plain' } }),
        MADE('draw', { bf: ['id', 'made_at', 'style', 'size', 'note'], br: ['id', 'style', 'size'] }),
        MADE('shade', { bf: ['made_at', 'tone', 'note'] }),
        MADE('frame', { rb: { kind: 'multipart', media: 'multipart/form-data', fields: [
          { name: 'image', binary: true, required: true }, { name: 'pages', binary: true, list: true, required: true },
          { name: 'title' }, { name: 'note' }] } }),
        MADE('run', { rb: { kind: 'raw', media: 'text/plain', binary: true } }),
        MADE('thumb', { bf: ['size'] }),
      ] },
    },
  } } } },
}

const CAT_ID = MEDIA_DEF.paths['/cats/{cat_id}'].parameters
const MAKES = (requestBody: any) => ({ parameters: CAT_ID, post: { requestBody,
  responses: { '200': { content: { 'image/png': {} } } } } })
const TEXT = (extra: any = {}) => ({ type: 'string', ...extra })

const MADE_DEF: any = { ...BYTES_DEF, paths: {
  ...BYTES_DEF.paths,
  '/cats/{cat_id}/draw': MAKES({ content: { 'application/json': { schema: { allOf: [
    { required: ['id', 'style'], properties: { id: TEXT(), made_at: TEXT({ readOnly: true }), style: TEXT({ example: 'ink' }) } },
    { required: ['size'], properties: { size: { type: 'integer' }, note: TEXT() } },
  ] } } } }),
  '/cats/{cat_id}/shade': MAKES({ content: { 'application/json': { schema: {
    properties: { made_at: TEXT({ readOnly: true }), tone: TEXT({ enum: ['dark', 'light'] }), note: TEXT() } } } } }),
  '/cats/{cat_id}/frame': MAKES({ content: { 'multipart/form-data': { schema: {
    required: ['image', 'pages', 'title'], properties: { image: TEXT({ format: 'binary' }),
      pages: { type: 'array', items: TEXT({ format: 'binary' }) }, title: TEXT({ example: 'Cat & co' }), note: TEXT() } } } } }),
  '/cats/{cat_id}/run': MAKES({ content: { 'text/plain': { schema: TEXT({ format: 'binary' }) } } }),
  '/cats/{cat_id}/thumb': { ...BYTES_DEF.paths['/cats/{cat_id}/thumb'],
    post: MAKES({ content: { 'application/json': { schema: { properties: { size: TEXT() } } } } }).post },
} }


// A live scenario looks for the client's credential in these places.
describe('pointCredentials', () => {

  const KEY = { type: 'apiKey', in: 'header', name: 'X-Api-Key' }
  const SESSION = { type: 'apiKey', in: 'cookie', name: 'sid' }

  // The places for one point of an API whose client sends its key by `auth`.
  const places = (security: any, auth: any): any => {
    const model = { main: { kit: { config: { auth }, info: {} } } }
    const point = { m: 'GET', o: '/addresses' }
    const def = { openapi: '3.0.3', info: { title: 'places', version: '1' },
      components: { securitySchemes: { key: KEY, session: SESSION } },
      paths: { '/addresses': { get: { security, responses: { '200': { description: 'ok' } } } } } }
    return pointCredentials({ model, meta: { apidef: {
      operation: (m: string, o: string) => operationFacts(def, { m, o }),
    } } }, point)
  }

  test('the places the operation names, and then where the client puts its key', () => {
    const cookie = { in: 'cookie', name: 'sid' }
    deepStrictEqual(places([{ session: [] }], { active: true, ...cookie }), [[cookie], [cookie]])
    deepStrictEqual(places([{ key: [] }], { active: true, in: 'query', name: 'api_key' }),
      [[{ in: 'header', name: 'x-api-key' }], [{ in: 'query', name: 'api_key' }]])
  })

  test('keys sent together stand together', () => {
    deepStrictEqual(places([{ key: [], session: [] }], { active: true, in: 'header', name: 'X-Api-Key' }), [
      [{ in: 'header', name: 'x-api-key' }, { in: 'cookie', name: 'sid' }], [{ in: 'header', name: 'X-Api-Key' }]])
  })

  test('an operation that names none leaves the place of the client', () => {
    const own = { in: 'header', name: 'Authorization' }
    deepStrictEqual(places([], { active: true }), [[own]])
    deepStrictEqual(places(undefined, { active: true }), [[own]])
  })
})


describe('definitionPlan: media types', () => {

  const plan = mediaPlan(MEDIA_DEF)
  const point = (op: string) => plan.find((p: any) => op === p.op)!

  test('every type a success response declares, and none for no body', () => {
    deepStrictEqual(point('load').responseMedia,
      ['image/jpeg', 'image/png', 'text/html', 'application/json'])
    deepStrictEqual(point('list').responseMedia, ['application/json'])
    deepStrictEqual(point('update').responseMedia, ['image/png'])
    strictEqual(point('remove').responseMedia, undefined)
  })

  test('a body declared in raw types alone is a raw body', () => {
    deepStrictEqual(point('update').rawBody, { media: ['image/png', 'image/jpeg'], text: false })
    deepStrictEqual(point('create').rawBody, { media: ['text/plain'], text: true })
    strictEqual(point('load').rawBody, undefined)
  })

  test('JSON, a form, multipart or a range beside it is not', () => {
    for (const content of [
      { 'image/png': {}, 'application/json': {} },
      { 'multipart/form-data': {} },
      { 'application/x-www-form-urlencoded': {} },
      { '*/*': {} },
    ]) {
      const def = { ...MEDIA_DEF, paths: { ...MEDIA_DEF.paths, '/cats/{cat_id}': {
        ...MEDIA_DEF.paths['/cats/{cat_id}'],
        put: { ...MEDIA_DEF.paths['/cats/{cat_id}'].put, requestBody: { content } },
      } } }
      strictEqual(mediaPlan(def).find((p: any) => 'update' === p.op)!.rawBody, undefined,
        JSON.stringify(content))
    }
  })

  test('Swagger 2 reads produces and consumes', () => {
    const def = {
      swagger: '2.0', info: { title: 'cats', version: '1' },
      produces: ['application/json'],
      paths: { '/cats/{cat_id}': {
        get: {
          produces: ['image/png'],
          parameters: [{ in: 'path', name: 'cat_id', required: true, type: 'string' }],
          responses: { '200': { schema: { type: 'file' } } },
        },
        put: {
          consumes: ['application/octet-stream'],
          parameters: [{ in: 'path', name: 'cat_id', required: true, type: 'string' },
            { in: 'body', name: 'body', schema: { type: 'string', format: 'binary' } }],
          responses: { '200': { schema: { type: 'object' } } },
        },
      } },
    }
    const swagger = mediaPlan(def)
    deepStrictEqual(swagger.find((p: any) => 'load' === p.op)!.responseMedia, ['image/png'])
    const update = swagger.find((p: any) => 'update' === p.op)!
    deepStrictEqual(update.responseMedia, ['application/json'])
    deepStrictEqual(update.rawBody, { media: ['application/octet-stream'], text: false })
  })

  // GitLab's project snapshot and GitHub's octocat: a load that answers bytes
  // is refused by load, and read through its slot's handle.
  test('a point that answers bytes is planned through its slot', () => {
    const plan = mediaPlan(BYTES_DEF, BYTES_MODEL)
    const at = (op: string, path: string): any => plan.find((p: any) => op === p.op && path === p.path)
    strictEqual(at('load', '/cats/{cat_id}').slot, '')
    strictEqual(at('load', '/cats/{cat_id}/thumb').slot, 'thumb')
    strictEqual(at('update', '/cats/{cat_id}/thumb').slot, 'thumb')
    strictEqual(at('load', '/cats/{cat_id}').sample, null)
    deepStrictEqual(at('load', '/cats/{cat_id}/thumb').responseMedia, ['image/png'])
    deepStrictEqual(at('load', '/cats/{cat_id}/thumb').queryArgs, [{ name: 'size', wire: 'size' }])
    strictEqual(at('load', '/cats/{cat_id}/thumb').select.size, 'small')
    deepStrictEqual(at('load', '/cats/{cat_id}/thumb').headers,
      [{ name: 'trace_id', wire: 'X-Trace-Id', value: 't-1' }])
    deepStrictEqual(at('load', '/cats/{cat_id}/thumb').cookies,
      [{ name: 'theme', wire: 'theme', value: 'dark blue' }])
    deepStrictEqual(at('update', '/cats/{cat_id}/thumb').queryArgs, [{ name: 'label', wire: 'thumb_label' }])
    strictEqual(at('update', '/cats/{cat_id}/thumb').select.label, 'new')
    strictEqual(at('list', '/cats').slot, undefined)
    strictEqual(at('update', '/cats/{cat_id}').slot, undefined)
  })


  test('a point that makes a file is planned as its slot\'s read, with the data the definition requires', () => {
    const plan = mediaPlan(MADE_DEF, MADE_MODEL)
    const at = (action?: string): any => plan.find((p: any) => 'create' === p.op && action === p.action)
    for (const action of ['draw', 'shade', 'frame', 'run']) {
      deepStrictEqual([at(action).slot, at(action).reads, at(action).sample, at(action).responseMedia],
        [action, true, null, ['image/png']], action)
    }
    // A name the path takes is no data, and neither is one that only an answer holds.
    deepStrictEqual(at('draw').body, [{ name: 'style', value: 'ink' }, { name: 'size', value: 1 }])
    // Where the definition requires none, the first name shows that the data goes out.
    deepStrictEqual(at('shade').body, [{ name: 'tone', value: 'dark' }])
    deepStrictEqual(at('frame').body,
      [{ name: 'image', file: 'one' }, { name: 'pages', file: 'list' }, { name: 'title', value: 'Cat & co' }])
    deepStrictEqual([at('run').body, at('run').rawBody], [undefined, { media: ['text/plain'], text: true }])
    deepStrictEqual([at().reads, at().slot, at().body], [undefined, undefined, undefined])
    // Its slot is the load's, and its own operation refuses it, so no call reaches it.
    strictEqual(at('thumb'), undefined)
    strictEqual(plan.find((p: any) => 'load' === p.op && 'thumb' === p.action)!.reads, undefined)
  })

  test('a form that Swagger 2 writes as parameters gives the data as well', () => {
    const def = {
      swagger: '2.0', info: { title: 'cats', version: '1' },
      paths: { '/cats/{cat_id}/frame': { post: {
        consumes: ['multipart/form-data'], produces: ['image/png'],
        parameters: [{ in: 'path', name: 'cat_id', required: true, type: 'string' },
          { in: 'formData', name: 'note', type: 'string' },
          { in: 'formData', name: 'image', required: true, type: 'file' },
          { in: 'formData', name: 'title', required: true, type: 'string', enum: ['Cat'] }],
        responses: { '200': { schema: { type: 'file' } } },
      } } },
    }
    const model = JSON.parse(JSON.stringify(MADE_MODEL))
    const { points } = model.main.kit.entity.cat.op.create
    points.find((pt: any) => 'frame' === pt.q.$action).rb.fields.splice(1, 1)
    const frame = mediaPlan(def, model).find((p: any) => 'frame' === p.action)!
    deepStrictEqual(frame.body, [{ name: 'image', file: 'one' }, { name: 'title', value: 'Cat' }])
  })

  test('a model that records no media type is not checked for one', () => {
    const model = JSON.parse(JSON.stringify(MEDIA_MODEL))
    delete model.main.kit.entity.cat.op.list.points[0].rs
    delete model.main.kit.entity.cat.op.create.points[0].rb
    for (const p of mediaPlan(MEDIA_DEF, model)) {
      strictEqual(p.responseMedia, undefined, p.op)
      strictEqual(p.rawBody, undefined, p.op)
    }
  })

  test('no body is expected where the model and the definition both say so', () => {
    const pat = (point: any, operation: any) => {
      const model = JSON.parse(JSON.stringify(MEDIA_MODEL))
      model.main.kit.entity.cat.op.update.points =
        [MEDIA_POINT('POST', '/cats/{cat_id}/pat', { q: { $action: 'pat', exist: ['id'] }, ...point })]
      const def = { ...MEDIA_DEF, paths: { ...MEDIA_DEF.paths, '/cats/{cat_id}/pat': {
        parameters: MEDIA_DEF.paths['/cats/{cat_id}'].parameters,
        post: { responses: { '204': { description: 'patted' } }, ...operation },
      } } }
      const plan = mediaPlan(def, model)
      deepStrictEqual(plan.filter((p: any) => 'update' !== p.op && p.noBody), [])
      return plan.find((p: any) => 'update' === p.op)!.noBody
    }
    strictEqual(pat({ nb: true }, {}), true)
    // A model from before apidef recorded it, whose SDK sends an empty object.
    strictEqual(pat({}, {}), undefined)
    strictEqual(pat({ nb: true }, { requestBody: { content: { 'application/json': {} } } }), undefined)
    strictEqual(pat({ nb: true }, { parameters: [{ in: 'formData', name: 'note', type: 'string' }] }),
      undefined)
  })
})


// A cat SDK stand-in that sends what the definition expects unless one defect is on.
function mediaSDK(defect: '' | 'accept-none' | 'accept-any' | 'accept-all' |
  'raw-json' | 'raw-type') {
  return class {
    opts: any
    constructor(opts: any) { this.opts = opts }

    Cat() {
      const opts = this.opts
      const send = async (method: string, path: string, headers: any, body?: any) => {
        const res = await opts.system.fetch(opts.base + path, { method, headers, body })
        const text = await res.text()
        return '' === text ? {} : JSON.parse(text)
      }
      const accept = (declared: string) => 'accept-none' === defect ? {} :
        { accept: 'accept-any' === defect ? '*/*' : declared }
      const raw = (data: any, media: string) => ({
        headers: { 'content-type': 'raw-type' === defect ? 'application/json' : media },
        body: 'raw-json' === defect ? JSON.stringify(data.$body) : data.$body,
      })
      const wrap = (rec: any) => ({ data: () => rec })
      return {
        list: async () => (await send('GET', '/cats', accept('application/json'))).map(wrap),
        load: async (m: any) => wrap(await send('GET', '/cats/' + m.id,
          accept('accept-all' === defect ? 'image/jpeg, image/png, text/html, application/json' :
            'application/json'))),
        create: async (d: any) => {
          const r = raw(d, 'text/plain')
          return wrap(await send('POST', '/cats', { ...accept('application/json'), ...r.headers }, r.body))
        },
        update: async (d: any) => {
          const r = raw(d, 'image/png')
          return wrap(await send('PUT', '/cats/' + d.id, { ...accept('image/png'), ...r.headers }, r.body))
        },
        remove: async (m: any) => wrap(await send('DELETE', '/cats/' + m.id, {})),
      }
    }
  }
}


for (const [lang, runner] of [
  ['ts', loadRunner('ts')],
  ['js', loadRunner('js')],
] as [string, any][]) {
  describe(lang + ' definition runner: media types', () => {

    const { runDefinitionPoint } = runner
    const plan = mediaPlan(MEDIA_DEF)
    const point = (op: string) => plan.find((p: any) => op === p.op)!

    test('a correct SDK passes every point', async () => {
      for (const p of plan) {
        await runDefinitionPoint(mediaSDK(''), p)
      }
    })

    test('catches no Accept for a declared response body', async () => {
      await rejects(runDefinitionPoint(mediaSDK('accept-none'), point('load')), /no Accept/)
    })

    test('catches an Accept for a type no response declares', async () => {
      await rejects(runDefinitionPoint(mediaSDK('accept-any'), point('update')),
        /Accept asks for a type no success response declares: \*\/\*/)
    })

    test('catches every type asked for beside the declared JSON', async () => {
      await rejects(runDefinitionPoint(mediaSDK('accept-all'), point('load')),
        /Accept is not the declared JSON type alone/)
    })

    test('catches a raw body sent as JSON', async () => {
      await rejects(runDefinitionPoint(mediaSDK('raw-json'), point('update')),
        /raw body not sent as given/)
      await rejects(runDefinitionPoint(mediaSDK('raw-json'), point('create')),
        /raw body not sent as given/)
    })

    test('catches a raw body sent under an undeclared type', async () => {
      await rejects(runDefinitionPoint(mediaSDK('raw-type'), point('update')),
        /raw body sent as a type the definition does not declare: application\/json/)
    })

    test('catches a body, or a content type, sent where the definition declares no body', async () => {
      const p = { ...point('remove'), op: 'update', method: 'POST', noBody: true }
      const sdk = (init: any) => class {
        opts: any
        constructor(opts: any) { this.opts = opts }
        Cat() {
          return { update: async (d: any) => {
            await this.opts.system.fetch(this.opts.base + '/cats/' + d.id, { method: 'POST', ...init })
            return { data: () => ({}) }
          } }
        }
      }
      await runDefinitionPoint(sdk({ headers: { accept: 'application/json' } }), p)
      await rejects(runDefinitionPoint(sdk({ body: '{}' }), p),
        /a body sent where the definition declares none: \{\}/)
      await rejects(runDefinitionPoint(sdk({ headers: { 'Content-Type': 'application/json' } }), p),
        /a content type sent without a body: application\/json/)
      const own = { ...p, select: { 'Content-Type': 'text/plain' } }
      await runDefinitionPoint(sdk({ headers: { 'content-type': 'text/plain' } }), own)
    })
  })
}


// A cat SDK whose bytes, like the generated one's, are refused by the plain
// operation and move through the slot's handle, which takes its arguments from
// the match, unless one defect is on.
function bytesSDK(defect: '' | 'bytes-lost' | 'match-lost' | 'put-lost' | 'query-lost' |
  'headers-lost') {
  return class {
    opts: any
    binary = { bytes: (data: any, opts: any) => ({ binary$: true, data, type: opts?.type }) }
    constructor(opts: any) { this.opts = opts }

    Cat() {
      const opts = this.opts
      let match: any = {}
      const refused = async () => {
        throw new Error('answers bytes, which never enter the entity\'s data')
      }
      const route = (slot?: string) => '/cats/' + match.id + (null == slot ? '' : '/' + slot)
      const query = (name: string, wire: string) => 'query-lost' === defect || null == match[name] ?
        '' : '?' + wire + '=' + encodeURIComponent(match[name])
      const carried = () => 'headers-lost' === defect ? {} : {
        ...(null == match.trace_id ? {} : { 'x-trace-id': match.trace_id }),
        ...(null == match.theme ? {} : { cookie: 'theme=' + encodeURIComponent(match.theme) }),
      }
      const ent: any = {
        list: async () => {
          const res = await opts.system.fetch(opts.base + '/cats',
            { method: 'GET', headers: { accept: 'application/json' } })
          return (await res.json()).map((rec: any) => ({ data: () => rec }))
        },
        load: refused,
        update: async (d: any) => {
          if (null != d.$action) return refused()
          await opts.system.fetch(opts.base + '/cats/' + d.id, { method: 'PUT',
            headers: { accept: 'image/png', 'content-type': 'image/png' }, body: d.$body })
          return ent
        },
        match: (m?: any) => {
          if (null != m) match = 'match-lost' === defect ? {} : { ...m }
          return match
        },
        data: () => ({}),
        binary: (slot?: string) => ({
          bytes: async () => {
            const res = await opts.system.fetch(opts.base + route(slot) + query('size', 'size'),
              { method: 'GET', headers: { accept: 'image/png', ...carried() } })
            const bytes = new Uint8Array(await res.arrayBuffer())
            return 'bytes-lost' === defect ? bytes.subarray(1) : bytes
          },
          put: async (source: any) => {
            await opts.system.fetch(opts.base + route(slot) + query('label', 'thumb_label'), { method: 'PUT',
              headers: { accept: 'image/png', 'content-type': source.type },
              body: 'put-lost' === defect ? new Uint8Array(0) : source.data })
            return ent
          },
        }),
      }
      return ent
    }
  }
}


for (const [lang, runner] of [
  ['ts', loadRunner('ts')],
  ['js', loadRunner('js')],
] as [string, any][]) {
  describe(lang + ' definition runner: bytes', () => {

    const { runDefinitionPoint } = runner
    const plan = mediaPlan(BYTES_DEF, BYTES_MODEL)
    const at = (op: string, path: string) => plan.find((p: any) => op === p.op && path === p.path)!

    test('a point that answers bytes is read through its slot, with and without an action', async () => {
      for (const p of plan) {
        await runDefinitionPoint(bytesSDK(''), p)
      }
    })

    test('catches bytes read other than as answered', async () => {
      await rejects(runDefinitionPoint(bytesSDK('bytes-lost'), at('load', '/cats/{cat_id}')),
        /bytes not read as answered/)
      await rejects(runDefinitionPoint(bytesSDK('bytes-lost'), at('load', '/cats/{cat_id}/thumb')),
        /bytes not read as answered/)
    })

    test('catches a slot read that drops its path parameters', async () => {
      await rejects(runDefinitionPoint(bytesSDK('match-lost'), at('load', '/cats/{cat_id}/thumb')),
        /route/)
    })

    test('catches a slot read or write that drops its query argument', async () => {
      await rejects(runDefinitionPoint(bytesSDK('query-lost'), at('load', '/cats/{cat_id}/thumb')),
        /query parameter not sent: size/)
      await rejects(runDefinitionPoint(bytesSDK('query-lost'), at('update', '/cats/{cat_id}/thumb')),
        /query parameter not sent: thumb_label/)
    })

    test('catches a slot read that drops its header and its cookie', async () => {
      const thumb = at('load', '/cats/{cat_id}/thumb')
      await rejects(runDefinitionPoint(bytesSDK('headers-lost'), thumb),
        /header parameter not sent as a header: X-Trace-Id/)
      await rejects(runDefinitionPoint(bytesSDK('headers-lost'), { ...thumb, headers: [] }),
        /cookie parameter not sent in the cookie header: theme/)
    })

    test('catches a slot write that drops its bytes', async () => {
      await rejects(runDefinitionPoint(bytesSDK('put-lost'), at('update', '/cats/{cat_id}/thumb')),
        /raw body not sent as given/)
    })
  })
}


// A cat SDK that makes an image from its match, sent as each action's body, unless one defect is on.
function madeSDK(defect: '' | 'field-lost' | 'field-other' | 'file-lost' | 'file-other' | 'raw-lost' | 'bytes-lost') {
  return class {
    opts: any
    binary = { bytes: (data: any, opts: any) => ({ data, name: opts?.name }) }
    constructor(opts: any) { this.opts = opts }

    Cat() {
      const opts = this.opts
      let match: any = {}
      const send = async (method: string, path: string, headers: any, body?: any) => new Uint8Array(await (
        await opts.system.fetch(opts.base + path, { method, headers: { accept: 'image/png', ...headers }, body })).arrayBuffer())
      const form = (data: any) => {
        const out = new FormData()
        for (const [name, value] of Object.entries<any>(data)) {
          for (const one of Array.isArray(value) ? value : [value]) {
            const file = null == one.data ? undefined :
              new File(['file-other' === defect ? 'other' : one.data], one.name)
            if (null == file) out.append(name, one)
            else if ('file-lost' !== defect || 'pages' !== name) out.append(name, file)
          }
        }
        return new Response(out)
      }
      const makes: Record<string, (data: any) => Promise<Uint8Array>> = {
        json: (data) => send('POST', path(), { 'content-type': 'application/json' }, JSON.stringify(data)),
        frame: async (data) => {
          const { headers, body } = await (async (res) => ({ headers: res.headers, body: await res.arrayBuffer() }))(form(data))
          return send('POST', path(), { 'content-type': headers.get('content-type') }, Buffer.from(body))
        },
        run: (data) => send('POST', path(), { 'content-type': 'text/plain' }, 'raw-lost' === defect ? 'lost' : data.$body),
      }
      let slot = ''
      const path = () => '/cats/' + match.id + '/' + slot
      return {
        match: (m: any) => { match = { ...m } },
        binary: (name: string) => ({
          bytes: async () => {
            slot = name
            const { id, ...data } = match
            const first = Object.keys(data)[0]
            if ('field-lost' === defect) delete data[first]
            if ('field-other' === defect) data[first] = 'other'
            const bytes = await (makes[name] ?? makes.json)(data)
            return 'bytes-lost' === defect ? bytes.subarray(1) : bytes
          },
        }),
      }
    }
  }
}


for (const [lang, runner] of [
  ['ts', loadRunner('ts')],
  ['js', loadRunner('js')],
] as [string, any][]) {
  describe(lang + ' definition runner: a file that data makes', () => {

    const { runDefinitionPoint } = runner
    const plan = mediaPlan(MADE_DEF, MADE_MODEL)
    const at = (action: string) => plan.find((p: any) => action === p.action && 'create' === p.op)!

    test('is read through the slot, with its data as JSON, as a form with files and as raw content', async () => {
      for (const action of ['draw', 'shade', 'frame', 'run']) {
        await runDefinitionPoint(madeSDK(''), at(action))
      }
    })

    test('catches data that is lost, or is another\'s', async () => {
      await rejects(runDefinitionPoint(madeSDK('field-lost'), at('draw')), /body field not sent: style/)
      await rejects(runDefinitionPoint(madeSDK('field-other'), at('shade')), /body field not sent: tone/)
      await rejects(runDefinitionPoint(madeSDK('file-lost'), at('frame')), /file not sent in its field: pages/)
      await rejects(runDefinitionPoint(madeSDK('file-other'), at('frame')), /file not sent in its field: image/)
      await rejects(runDefinitionPoint(madeSDK('raw-lost'), at('run')), /raw body not sent as given/)
    })

    test('catches bytes read other than as answered', async () => {
      await rejects(runDefinitionPoint(madeSDK('bytes-lost'), at('draw')), /bytes not read as answered/)
    })
  })
}
