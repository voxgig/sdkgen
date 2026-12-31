import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  liveStrict, liveStrictNote, liveFlowNeeds, liveIdentity, guardFlowSteps,
  liveRepeatsId, liveLoadComparesId, liveUnrouted,
  liveIdKey, liveExampleIds, liveArgs, liveQueryExamples, liveRouteExamples, liveStepExamples,
  flowLoadRoute, flowLoadReadsRecord, flowOwnIdParams, flowRemoveChecked, liveFlowRoutes, liveEntity, liveGetOnly, liveExcludedLines, liveExcludedSummary, LIVE_GETONLY_ENV,
  liveDirectGetOnly, liveFlowPlan, liveGates, directPoint,
} from '../dist/sdkgen'

const model = (global?: boolean, go?: boolean) => ({ main: { kit: {
  test: null == global ? {} : { live: { strict: global } },
  target: { go: null == go ? {} : { test: { live: { strict: go } } }, ts: {} },
} } })

test('live strictness defaults to true and a target overrides the model', () => {
  assert.equal(liveStrict(model(), 'ts'), true)
  assert.equal(liveStrict(model(false), 'ts'), false)
  assert.equal(liveStrict(model(false, true), 'go'), true)
  assert.equal(liveStrict(model(true, false), 'go'), false)
  assert.equal(liveStrict(model(false, true), 'ts'), false)
  assert.equal(liveStrict({}), true)
})

test('the strictness note states the value and what it does', () => {
  assert.equal(liveStrictNote(true, '//', '  '), [
    '  // main.kit.test.live.strict is true (the default is true): a live',
    '  // request that fails, or a live test missing an input it needs,',
    '  // fails the test.',
    '  // An account with no record for a test to read skips it either way.',
  ].join('\n'))
  assert.match(liveStrictNote(false, '#'), /^# main\.kit\.test\.live\.strict is false .*\n.*\n# skips the test with the reason\.\n/)
})

const flow = (...step: any[]) => ({ step })

test('a flow that creates its record needs only the ids its steps bind', () => {
  const entity = { name: 'moon', id: { field: 'id' } }
  assert.deepEqual(liveFlowNeeds(entity, flow(
    { o: 'create', m: { planet_id: 'planet01' } },
    { o: 'list', m: { planet_id: 'planet01', key$: 'm' } },
    { o: 'update', d: { title: 'title' } },
    { o: 'load' }, { o: 'remove' },
  )), { keys: ['planet01', 'title'] })
  assert.deepEqual(liveFlowNeeds(entity, flow({ o: 'create' }, { o: 'patch', d: { kind: 'kind01' } })),
    { keys: ['kind01'] })
})

test('a create-less flow lists its record, or says why it cannot run live', () => {
  const entity = { name: 'metric', id: { field: 'id' } }
  assert.deepEqual(liveFlowNeeds(entity, flow({ o: 'list', m: { account_id: 'account01' } }, { o: 'load' })),
    { keys: ['account01'], discover: { account_id: 'account01' } })
  assert.deepEqual(liveFlowNeeds(entity, flow({ o: 'list' })), { keys: [] })
  assert.deepEqual(liveFlowNeeds(entity, flow({ o: 'load' })),
    { keys: [], blocked: 'the flow loads a metric record it has no list to find' })
  assert.deepEqual(liveFlowNeeds(entity, flow({ o: 'list' }, { o: 'update', d: {} })),
    { keys: [], blocked: 'the flow updates a metric record it did not create' })
  assert.deepEqual(liveFlowNeeds(entity, flow({ o: 'list' }, { o: 'patch', d: {} })),
    { keys: [], blocked: 'the flow updates a metric record it did not create' })
  assert.deepEqual(liveFlowNeeds({ name: 'ambient' }, flow({ o: 'load' })), { keys: [] })
})


test('a step switched off for want of a route is marked for the live harness', () => {
  const action = (name: string) => ({ m: 'GET', o: '/signal/' + name, s: [], q: { $action: name } })
  const model = { main: { kit: {
    entity: { signal: { name: 'signal', fields: {}, op: { list: { points: [action('weak'), action('strong')] } } } },
    flow: { BasicSignalFlow: { entity: 'signal', step: [{ o: 'list' }, { o: 'list', a: false }] } },
  } } }
  assert.deepEqual(guardFlowSteps(model), [{ flow: 'BasicSignalFlow', step: 0, op: 'list' }])
  const [guarded, disabled] = model.main.kit.flow.BasicSignalFlow.step as any[]
  assert.deepEqual([guarded.a, guarded.unreachable], [false, true])
  assert.deepEqual([disabled.a, disabled.unreachable], [false, undefined])
})


const arg = (k: string, n: string, r: boolean, ex?: any) => ({ k, n, r, ...(undefined === ex ? {} : { ex }) })
const route = (o: string, params: any[] = [], query: any[] = [], extra: any = {}) =>
  ({ m: 'GET', o, g: { params, query }, ...extra })

test('a live id key is the one the live harness reads', () => {
  assert.equal(liveIdKey('product', 'id'), 'product01')
  assert.equal(liveIdKey('product', 'board_id'), 'board01')
  assert.equal(liveIdKey('product', 'slug'), 'slug01')
})

test('a direct test defaults each path parameter id to its example', () => {
  const entity = { name: 'product', op: {
    list: { points: [route('/api/{slug}.json', [arg('param', 'slug', true, 'php')])] },
    load: { points: [route('/api/{slug}/{id}', [arg('param', 'slug', true, 'other'),
      arg('param', 'id', true, 7), arg('param', 'shelf_id', true)])] },
  } }
  assert.deepEqual(liveExampleIds(entity), [['product01', 7], ['slug01', 'php']])
  assert.deepEqual(liveExampleIds({ name: 'thread', op: { list: { points: [
    route('/{board}/threads.json', [arg('param', 'board', true)])] } } }), [])
})

// emojihub's group lists by a name it gives no example for, and by no name.
test('a direct test calls the first route examples fill, keeping the primary when they fill it', () => {
  const named = route('/api/all/group/{group-name}', [arg('param', 'group_name', true)])
  const all = route('/api/groups')
  const load = route('/api/random/group/{group-name}', [arg('param', 'group_name', true)])
  const entity = { name: 'group', op: { list: { points: [named, all] }, load: { points: [load] } } }
  assert.equal(directPoint(entity, 'list'), all)
  assert.equal(directPoint(entity, 'load'), load)
  const exemplified = route('/api/all/group/{group-name}', [arg('param', 'group_name', true, 'smileys')])
  assert.equal(directPoint({ name: 'group', op: { list: { points: [exemplified, all] } } }, 'list'),
    exemplified)
  assert.equal(directPoint({ name: 'group', op: { list: { points: [named] } } }, 'list'), named)
  assert.equal(directPoint({ name: 'group', op: {} }, 'list'), undefined)
  assert.deepEqual(liveExampleIds({ name: 'group', op: { list: { points: [named,
    route('/api/groups/{kind}', [arg('param', 'kind', true, 'all')])] } } }), [['kind01', 'all']])
})

test('a live request sends the examples of its required query parameters only', () => {
  assert.deepEqual(liveQueryExamples(route('/offers', [], [
    arg('query', 'asset', true, 'BTC'), arg('query', 'chain', false, 'eth'),
    arg('query', 'limit', true), arg('query', 'ids', true, ['a'])])), [['asset', 'BTC']])
  assert.deepEqual(liveQueryExamples(undefined), [])
})

// direct() sends its query as given, so the key is the definition's name.
test('a live direct query keys each example by the name the API knows', () => {
  assert.deepEqual(liveQueryExamples(route('/elo-calculator', [], [
    { ...arg('query', 'opponent_rating', true, 1400), or: 'opponentRating' },
    { ...arg('query', 'k_factor', false, 32), or: 'kFactor' },
    arg('query', 'result', true, 'win')])), [['opponentRating', 1400], ['result', 'win']])
})

test('a live flow fills the route the live harness takes', () => {
  const release = { name: 'release', op: { list: { points: [
    route('/api/{slug}.json', [arg('param', 'slug', true, 'php')]), route('/api/products.json')] } } }
  assert.deepEqual(liveRouteExamples(release, 'list', []), [['slug', 'php']])
  assert.deepEqual(liveRouteExamples(release, 'list', ['slug']), [])

  const thread = { name: 'thread', op: { list: { points: [
    route('/{board}/threads.json', [arg('param', 'board', true)]), route('/all.json', [], [arg('query', 'q', true, 'x')])] } } }
  assert.deepEqual(liveRouteExamples(thread, 'list', []), [['q', 'x']])
  assert.deepEqual(liveRouteExamples({ name: 'none', op: { list: { points: [
    route('/{board}/threads.json', [arg('param', 'board', true)])] } } }, 'list', []), [])

})

test('a load of a known record fills only its required query', () => {
  const book = { name: 'book', id: { field: 'id' }, op: { load: { points: [
    route('/shelf/{shelf}/book/{id}', [arg('param', 'shelf', true, 's1'), arg('param', 'id', true, 'b1')],
      [arg('query', 'lang', true, 'en')])] } } }
  assert.deepEqual(liveStepExamples(book, { o: 'load' }), [['lang', 'en']])
  assert.deepEqual(liveStepExamples({ ...book, id: undefined }, { o: 'load', m: { shelf: 'shelf01' } }),
    [['id', 'b1'], ['lang', 'en']])
  assert.deepEqual(liveStepExamples(book, { o: 'update' }), [])
})


// proverb-mashup's shape: a record route keyed by the record's own lang
// and id, sorted before a parameter-free one, as apidef sorts them.
const field = (n: string, t = '`$STRING`') => ({ [n]: { n, t } })
const proverb = {
  name: 'proverb', id: { field: 'id', from: { id: 'id', lang: 'lang' }, parts: ['lang', 'id'] },
  fields: { ...field('id'), ...field('lang'), ...field('source', '`$OBJECT`') },
  op: { load: { points: [
    route('/proverbs/{lang}/{id}', [arg('param', 'id', true, 88), arg('param', 'lang', true, 'ro')]),
    route('/proverbs/random')] } },
}

test('a load of a listed record takes the route it can fill from that record', () => {
  const load = { o: 'load', m: {} }
  assert.deepEqual(flowLoadRoute(proverb, load), {
    route: 'GET /proverbs/{lang}/{id}', point: proverb.op.load.points[0],
    args: [{ name: 'lang', field: 'lang', idmap: ['lang'] }], offline: false,
  })
  // A binding is the fallback for a parameter the record carries.
  assert.deepEqual(flowLoadRoute(proverb, { o: 'load', m: { id: 'proverb01', lang: 'lang01' } })?.args,
    [{ name: 'lang', field: 'lang', idmap: ['lang', 'lang01'] }])
  // A parameter neither the record nor the step gives passes the route by.
  const bare = { ...proverb, fields: field('id'), id: { field: 'id' } }
  assert.equal(flowLoadRoute(bare, load), undefined)
  assert.deepEqual(flowLoadRoute(bare, { o: 'load', m: { lang: 'lang01' } })?.args,
    [{ name: 'lang', field: undefined, idmap: ['lang', 'lang01'] }])
  // Only a scalar field fills a route, and a dotted mapping reads into an object.
  assert.equal(flowLoadRoute({ ...bare, fields: { ...field('id'), ...field('lang', '`$OBJECT`') } }, load),
    undefined)
  assert.equal(flowLoadRoute({ ...proverb, id: { field: 'id', from: { lang: 'lang.code' } } }, load),
    undefined)
  // A record route is one that takes the id; an action route is never one.
  assert.equal(flowLoadRoute({ ...proverb, op: { load: { points: [route('/proverbs/random'),
    route('/proverbs/{lang}/{id}', [arg('param', 'id', true), arg('param', 'lang', true)],
      [], { q: { $action: 'one' } })] } } }, load), undefined)
  assert.equal(flowLoadRoute(proverb, { o: 'list' }), undefined)
})

test('a load of a record passes by an endpoint that answers a file, which its slot alone reads', () => {
  const file = { rs: { kind: 'raw', media: 'application/octet-stream', binary: true } }
  const job = { name: 'job', id: { field: 'id' }, fields: { ...field('id'), ...field('key') }, op: { load: { points: [
    route('/jobs/{id}/{key}', [arg('param', 'id', true), arg('param', 'key', true)], [], file),
    route('/jobs/{id}', [arg('param', 'id', true)])] } } }
  assert.deepEqual(flowLoadRoute(job, { o: 'load', m: {} }), {
    route: 'GET /jobs/{id}', point: job.op.load.points[1], args: [], offline: false,
  })
  const read = { o: 'load', m: {}, f: [{ via: 'slot', action: '', dir: 'get' }] }
  assert.equal(flowLoadRoute(job, read)?.route, 'GET /jobs/{id}/{key}')
})

test('a step binds the record\'s own id by the parameter that ends its route, or that its last part starts with', () => {
  const own = (path: string, m: any) => flowOwnIdParams({ name: 'track', op: { load: { points: [route(path, [], [],
    { s: path.slice(1).split('/').map((part) => /^\{\w+\}$/.test(part) ? { var: part.slice(1, -1) } : { lit: part }) },
  )] } } }, { o: 'load', m })
  const bound = { album_id: 'album01', code: 'code01' }
  assert.deepEqual(own('/album/{album_id}/track/{code}', bound), ['code'])
  assert.deepEqual(own('/album/{album_id}/track/{code}.json', bound), ['code'])
  assert.deepEqual(own('/album/{album_id}/track/{code}.{album_id}', bound), ['code'])
  assert.deepEqual(own('/album/{album_id}/track/at-{code}', bound), [])
  assert.deepEqual(own('/album/{album_id}/track/{code}.json', { album_id: 'album01' }), [])
})

test('a removal is checked by a load only where the load answers a record', () => {
  const at = (rs: any) => ({ name: 'job', id: { field: 'id' }, op: { load: { points: [
    route('/jobs/{id}', [arg('param', 'id', true)], [], { q: { exist: ['id'] }, ...rs }), route('/jobs')] } } })
  const remove = { o: 'remove', m: { id: 'job01' } }
  assert.equal(flowRemoveChecked(at({}), remove), true)
  assert.equal(flowRemoveChecked(at({ rs: { kind: 'raw', media: 'text/plain' } }), remove), false)
  assert.equal(flowRemoveChecked(at({ rs: { kind: 'raw', media: 'text/plain', binary: true } }), remove), false)
  assert.equal(flowRemoveChecked(at({}), { o: 'load', m: {} }), false)
})


// college-roi's shape: no id, loaded by a slug its record holds, which the
// fixture's idmap binding names no record by.
const slug = {
  name: 'slug', fields: { ...field('name'), ...field('slug') },
  op: { load: { points: [
    route('/colleges/{slug}.json', [arg('param', 'slug', true)]),
    route('/majors/{slug}.json', [arg('param', 'slug', true)])] } },
}

test('a load of an entity with no id keeps the route its step binds, read from the record offline', () => {
  const load = { o: 'load', m: { slug: 'slug01' } }
  assert.deepEqual(flowLoadRoute(slug, load), {
    route: 'GET /colleges/{slug}.json', point: slug.op.load.points[0],
    args: [{ name: 'slug', field: 'slug', idmap: ['slug', 'slug01'] }], offline: true,
  })
  assert.equal(flowLoadReadsRecord(slug, load), true)
  // A parameter the step does not bind is not added from the record, and an
  // id binding names no parameter of an entity that has no id.
  assert.equal(flowLoadRoute(slug, { o: 'load', m: {} }), undefined)
  assert.equal(flowLoadRoute(slug, { o: 'load', m: { id: 'slug01' } }), undefined)
  assert.equal(flowLoadReadsRecord(slug, { o: 'load', m: {} }), false)
  // A parameter the record holds no scalar for keeps the binding alone.
  const opaque = { ...slug, fields: { ...field('name'), ...field('slug', '`$OBJECT`') } }
  assert.deepEqual(flowLoadRoute(opaque, load)?.args, [{ name: 'slug', field: undefined, idmap: ['slug', 'slug01'] }])
  assert.equal(flowLoadReadsRecord(opaque, load), false)
  // A parameter-free route is the one an unbound step takes.
  assert.deepEqual(flowLoadRoute({ ...proverb, id: undefined }, { o: 'load', m: {} }), {
    route: 'GET /proverbs/random', point: proverb.op.load.points[1], args: [], offline: true,
  })
  // The live harness is not told an offline route, and a live step keeps its binding.
  const steps = [load]
  assert.deepEqual(liveFlowRoutes(slug, { step: steps }).step, steps)
  assert.deepEqual(liveStepExamples(slug, load), [])
})

test('the live harness and a live flow take the route the offline flow takes', () => {
  const steps = [{ o: 'list' }, { o: 'load', m: {} }]
  const annotated = liveFlowRoutes(proverb, { name: 'BasicProverbFlow', step: steps })
  assert.deepEqual(annotated.step, [{ o: 'list' },
    { o: 'load', m: {}, route: 'GET /proverbs/{lang}/{id}', record: { lang: 'lang' } }])
  assert.equal(annotated.name, 'BasicProverbFlow')
  assert.deepEqual(steps[1], { o: 'load', m: {} })

  // The record's route, wherever it sorts, not the first route examples fill.
  const keyed = { ...proverb, op: { load: { points: [
    route('/proverbs/random', [], [arg('query', 'seed', true, 'k3')]),
    route('/proverbs/{lang}/{id}', [arg('param', 'id', true), arg('param', 'lang', true)],
      [arg('query', 'format', true, 'json')])] } } }
  assert.deepEqual(liveStepExamples(keyed, { o: 'load' }), [['format', 'json']])
  assert.deepEqual(liveStepExamples({ ...keyed, id: undefined }, { o: 'load' }), [['seed', 'k3']])
})


const at = (m: string, o: string, extra: any = {}) => ({ points: [{ m, o, ...extra }] })


// The fleet's shapes the live entity harness fills from a route example where
// *_ENTID gives none: deduped's slug, dumabingo's deputy_profile and
// lobbyist, deepstatemap's territory_change, coworkingview's geo and search.
test('a load of an entity with no id takes its bound parameter from its example', () => {
  const slug = { name: 'slug', fields: field('name'), op: { load: { points: [
    route('/repos/{slug}.json', [arg('param', 'slug', true, 'supabase-supabase')])] } } }
  const load = { o: 'load', m: { slug: 'slug01' } }
  assert.deepEqual(liveFlowNeeds(slug, flow(load)), { keys: [], examples: [['slug01', 'supabase-supabase']] })
  assert.deepEqual(liveStepExamples(slug, load, flow(load)), [])
  // With no example, *_ENTID alone can give it.
  const bare = { ...slug, op: { load: { points: [route('/repos/{slug}.json', [arg('param', 'slug', true)])] } } }
  assert.deepEqual(liveFlowNeeds(bare, flow(load)), { keys: ['slug01'] })
  // An id binding names no parameter of an entity with no id, so the route's id takes its example.
  const station = { name: 'station', op: { load: { points: [
    route('/seb/{id}', [arg('param', 'id', true, 77)])] } } }
  const byId = { o: 'load', m: { id: 'station01' } }
  assert.deepEqual(liveStepExamples(station, byId, flow(byId)), [['id', 77]])
  assert.deepEqual(liveFlowNeeds(station, flow(byId)), { keys: [] })
})

test('a load of a record with an id and no list takes the id *_ENTID or its example names', () => {
  const profile = { name: 'deputy_profile', id: { field: 'id', name: 'id' }, op: { load: { points: [
    route('/api/lobbist_detail/{id}/', [arg('param', 'id', true, 4489)], [arg('query', 'locale', true, 'en')])] } } }
  const load = { o: 'load', m: { id: 'deputy_profile01' } }
  assert.deepEqual(liveFlowNeeds(profile, flow(load)),
    { keys: [], examples: [['deputy_profile01', 4489]], record: 'deputy_profile01' })
  assert.deepEqual(liveStepExamples(profile, load, flow(load)), [['locale', 'en']])
  // An unbound id reads the key the live harness reads.
  assert.deepEqual(liveFlowNeeds(profile, flow({ o: 'load' })),
    { keys: [], examples: [['deputy_profile01', 4489]], record: 'deputy_profile01' })
  // An id with no example is *_ENTID's to give, and a parameter nothing gives blocks.
  const bare = { ...profile, op: { load: { points: [route('/p/{id}', [arg('param', 'id', true)])] } } }
  assert.deepEqual(liveFlowNeeds(bare, flow(load)), { keys: ['deputy_profile01'], record: 'deputy_profile01' })
  const nested = { ...profile, op: { load: { points: [
    route('/{chamber}/{id}', [arg('param', 'chamber', true), arg('param', 'id', true, 4489)])] } } }
  assert.deepEqual(liveFlowNeeds(nested, flow(load)),
    { keys: [], blocked: 'the flow loads a deputy_profile record it has no list to find' })
  // A record a list finds or a create makes keeps the load's path to that record.
  const listed = { ...profile, op: { ...profile.op, list: at('GET', '/api/lobbist/') } }
  assert.deepEqual(liveFlowNeeds(listed, flow({ o: 'list' }, load)), { keys: [], discover: {} })
  assert.deepEqual(liveStepExamples(listed, load, flow({ o: 'list' }, load)), [['locale', 'en']])
})

// A create-less load reads the identity of the record it finds from the field
// the model names, and a record lacking one takes *_ENTID's value, else the
// example of the load route's id: PokeAPI's list records carry no id.
test('a create-less load names the field its record holds the identity in, and its fallbacks', () => {
  const pokemon = { name: 'pokemon', id: { field: 'id', name: 'id' }, fields: field('id', '`$INTEGER`'),
    op: { list: at('GET', '/pokemon'), load: { points: [route('/pokemon/{idOrName}', [arg('param', 'id', true, '1')])] } } }
  const listed = flow({ o: 'list' }, { o: 'load', m: { id: 'pokemon01' } })
  assert.deepEqual(liveIdentity(pokemon, listed), { field: 'id', key: 'pokemon01', ex: '1' })
  // The field the model names, though the parameter and the record also carry `id`.
  const venue = { name: 'venue', id: { field: 'slug', name: 'id' }, fields: { ...field('id'), ...field('slug') },
    op: { load: { points: [route('/venues/{slug}', [arg('param', 'id', true)])] } } }
  assert.deepEqual(liveIdentity(venue, flow({ o: 'load' })), { field: 'slug', key: 'venue01' })
  // A record whose schema declares no field for the identity reads `id`.
  assert.equal(liveIdentity({ ...venue, fields: field('name') }, flow({ o: 'load' }))?.field, 'id')
  // An entity with no id, or a flow with no load, reads none.
  assert.equal(liveIdentity({ ...venue, id: undefined }, flow({ o: 'load' })), undefined)
  assert.equal(liveIdentity(pokemon, flow({ o: 'list' })), undefined)
})

// The live entity harness compares a load's identity only where the record's
// own schema declares its field and the load sends it. A field the model adds
// (`syn`) is not the record's: Motivational Spark's quotes answer
// {author, quote}. A route of an identity's parts sends no `id`: FXMacroData's
// announcement is addressed by currency and indicator.
test('a live load compares only an identity the record declares and the load sends', () => {
  const quote = (fields: any) => ({ name: 'quote', id: { field: 'id', name: 'id' }, fields,
    op: { load: { points: [route('/quotes/{index}', [arg('param', 'id', true, 2)])] } } })
  const load = flow({ o: 'load', m: { id: 'quote01' } })
  const added = { ...field('author'), ...field('quote'), id: { n: 'id', t: '`$STRING`', syn: true } }
  assert.equal(liveRepeatsId(quote(added)), false)
  assert.equal(liveLoadComparesId(quote(added), load), false)
  assert.equal(liveLoadComparesId(quote(added), flow({ o: 'list' }, { o: 'load' })), false)
  assert.equal(liveRepeatsId(quote({ ...added, id: { n: 'id', t: '`$STRING`' } })), true)
  assert.equal(liveLoadComparesId(quote({ ...added, id: { n: 'id', t: '`$STRING`' } }), load), true)
  assert.equal(liveRepeatsId(quote({ ...field('author'), ...field('quote') })), false)
  assert.equal(liveRepeatsId({ ...quote(added), id: undefined }), false)

  const announcement = { name: 'announcement',
    id: { field: 'id', name: 'id', parts: ['currency', 'indicator'],
      from: { currency: 'currency', indicator: 'indicator' } },
    fields: { ...field('currency'), ...field('id'), ...field('indicator') },
    op: { load: { points: [route('/announcements/{currency}/{indicator}',
      [arg('param', 'currency', true, 'USD'), arg('param', 'indicator', true, 'inflation')]), route('/latest')] } } }
  assert.equal(liveRepeatsId(announcement), true)
  assert.equal(liveLoadComparesId(announcement, flow({ o: 'load' })), false)
  // A record the flow lists or creates carries its own identity for the load to send.
  assert.equal(liveLoadComparesId({ ...announcement, op: { ...announcement.op, list: at('GET', '/a') } },
    flow({ o: 'list' }, { o: 'load' })), true)
  assert.equal(liveLoadComparesId(announcement, flow({ o: 'create' }, { o: 'load' })), true)
})

// BoneQuest's episode lists by a random count, by one number or by several:
// the live entity harness takes the first route it can fill, so a number the
// step binds that route does not take needs no *_ENTID and is sent only as
// *_ENTID gives it.
test('a live list needs no binding its route does not take, and sends it only as given', () => {
  const routes = [
    route('/episodes/random/{count}', [arg('param', 'count', true, 1)]),
    route('/episode/{episodeNumber}', [arg('param', 'episode_number', true, 420)]),
    route('/episodes/{episodeNumbers}', [arg('param', 'episode_number', true, '666,667')]),
  ]
  const episode = { name: 'episode', fields: field('episode_number'), op: { list: { points: routes } } }
  const list = { o: 'list', m: { episode_number: 'episode_number01' } }
  assert.deepEqual(liveFlowNeeds(episode, flow(list)), { keys: [] })
  assert.deepEqual(liveStepExamples(episode, list), [['count', 1]])
  assert.deepEqual(liveUnrouted(episode, list), [['episode_number', 'episode_number01']])
  // A route that takes the binding fills it from its example.
  const numbered = { ...episode, op: { list: { points: routes.slice(1) } } }
  assert.deepEqual(liveFlowNeeds(numbered, flow(list)), { keys: [], examples: [['episode_number01', 420]] })
  assert.deepEqual(liveUnrouted(numbered, list), [])
  // With no route to take, the binding is still *_ENTID's to give.
  const bare = { ...episode, op: { list: { points: [route('/e/{n}', [arg('param', 'episode_number', true)]),
    route('/r/{count}', [arg('param', 'count', true)])] } } }
  assert.deepEqual(liveFlowNeeds(bare, flow({ o: 'list', m: { other: 'other01' } })), { keys: ['other01'] })
  assert.deepEqual(liveUnrouted(bare, { o: 'list', m: { other: 'other01' } }), [])
  assert.deepEqual(liveUnrouted(episode, { o: 'load', m: { episode_number: 'episode_number01' } }), [])
  // The list that finds a load's record leaves it out the same way.
  const track = { ...episode, name: 'track', id: { field: 'id', name: 'id' },
    op: { list: { points: routes.slice(0, 2) }, load: { points: [route('/t/{id}', [arg('param', 'id', true, 't1')])] } } }
  assert.deepEqual(liveFlowNeeds(track, flow(list, { o: 'load' })), {
    keys: [], discover: { episode_number: 'episode_number01' }, unrouted: [['episode_number', 'episode_number01']],
  })
})

test('a list bound by a path key takes the key from its example', () => {
  const lobbyist = { name: 'lobbyist', id: { field: 'id' }, op: { list: { points: [
    route('/media/dumps/lobbist-small-{chamber}.json', [arg('param', 'chamber', true, 'sf')])] } } }
  const list = { o: 'list', m: { chamber: 'chamber01' } }
  assert.deepEqual(liveFlowNeeds(lobbyist, flow(list)), { keys: [], examples: [['chamber01', 'sf']] })
  assert.deepEqual(liveStepExamples(lobbyist, list), [])
  // The list a load's record is found by sends the same example.
  assert.deepEqual(liveFlowNeeds({ ...lobbyist, op: { ...lobbyist.op, load: at('GET', '/l/{id}') } },
    flow(list, { o: 'load' })), { keys: [], examples: [['chamber01', 'sf']], discover: { chamber: 'chamber01' } })
  const change = { name: 'territory_change', op: { list: { points: [
    route('/api/history/{timestamp}/diff/prev', [arg('param', 'history_id', true, 1792696779)])] } } }
  assert.deepEqual(liveFlowNeeds(change, flow({ o: 'list', m: { history_id: 'history01' } })),
    { keys: [], examples: [['history01', 1792696779]] })
  // A binding a create needs too stays *_ENTID's.
  assert.deepEqual(liveFlowNeeds(lobbyist, flow({ o: 'create', m: { chamber: 'chamber01' } }, list)),
    { keys: ['chamber01'] })
})

test('an operation with only action routes sends its action route\'s examples', () => {
  const geo = { name: 'geo', op: { load: { points: [route('/v1/geo/bootstrap', [],
    [arg('query', 'locale', true, 'en')], { q: { $action: 'bootstrap' } })] } } }
  assert.deepEqual(liveStepExamples(geo, { o: 'load', m: {} }), [['locale', 'en']])
  const search = { name: 'search', op: { list: { points: [route('/v1/search/suggest', [],
    [arg('query', 'locale', true, 'en'), arg('query', 'q', true, 'mitte')], { q: { $action: 'suggest' } })] } } }
  assert.deepEqual(liveRouteExamples(search, 'list', []), [['locale', 'en'], ['q', 'mitte']])
  // A plain route is taken while there is one, and an action route is never a record's.
  const property = { name: 'property', id: { field: 'id' }, op: { list: { points: [
    route('/v1/properties/map', [], [arg('query', 'bounds', true, 'b')], { q: { $action: 'map' } }),
    route('/v1/properties', [], [arg('query', 'locale', true, 'en')])] } } }
  assert.deepEqual(liveRouteExamples(property, 'list', []), [['locale', 'en']])
  assert.equal(flowLoadRoute({ ...geo, id: { field: 'id' }, op: { load: { points: [route('/v1/geo/{id}',
    [arg('param', 'id', true)], [], { q: { $action: 'one' } })] } } }, { o: 'load', m: {} }), undefined)
})


test('a GET-only run leaves out a step no GET route reaches, and a load only it gives a record', () => {
  assert.equal(LIVE_GETONLY_ENV, 'VOXGIG_GETONLY_GUARD')
  const game = { name: 'game', id: { field: 'id' },
    op: { create: at('POST', '/game'), load: at('GET', '/game/{gameId}') } }
  const plan = liveGetOnly(game, flow({ o: 'create' }, { o: 'load', m: { id: 'game01' } }))!
  assert.deepEqual(plan.excluded, [
    { id: 'game.create.0', reason: 'GET-only live run: needs POST /game' },
    { id: 'game.load.1', reason: 'GET-only live run: reads a record only game.create.0 gives' },
  ])
  assert.deepEqual(plan.flow.step, [])
  assert.deepEqual(liveExcludedLines(plan)[0],
    'LIVE STEP {"id":"game.create.0","state":"excluded","attempted":false,' +
    '"reason":"GET-only live run: needs POST /game"}')
  assert.equal(liveExcludedSummary(plan), 'Live coverage incomplete: ' +
    'game.create.0 excluded (GET-only live run: needs POST /game); ' +
    'game.load.1 excluded (GET-only live run: reads a record only game.create.0 gives)')
})

test('a GET-only run keeps the reads a list or nothing at all gives a record', () => {
  const planet = { name: 'planet', id: { field: 'id' }, op: {
    create: at('POST', '/planet'), list: at('GET', '/planet'), update: at('PUT', '/planet/{id}'),
    load: at('GET', '/planet/{id}'), remove: at('DELETE', '/planet/{id}') } }
  const plan = liveGetOnly(planet, flow({ o: 'create' }, { o: 'list' }, { o: 'update' }, { o: 'load' },
    { o: 'remove' }, { o: 'list', v: [{ apply: 'ItemNotExists' }] }))!
  assert.deepEqual(plan.excluded.map(({ id }) => id),
    ['planet.create.0', 'planet.update.2', 'planet.remove.4', 'planet.list.5'])
  assert.equal(plan.excluded[3].reason, 'GET-only live run: checks a removal this run does not make')
  assert.deepEqual(plan.flow.step.map((step: any) => step.o), ['list', 'load'])

  const chart = { name: 'chart', op: { create: at('POST', '/chart'), load: at('GET', '/sky') } }
  const kept = liveGetOnly(chart, flow({ o: 'create' }, { o: 'load' }))!
  assert.deepEqual(kept.excluded.map(({ id }) => id), ['chart.create.0'])
  assert.deepEqual(kept.flow.step.map((step: any) => step.o), ['load'])
})

test('a GET-only run changes nothing a GET can make, and counts steps as the live harness does', () => {
  const search = { name: 'search', op: {
    list: { points: [{ m: 'POST', o: '/search' }, { m: 'GET', o: '/search' }] },
    load: at('GET', '/search/{id}'), create: { points: [{ m: 'POST', o: '/x', a: false }] } } }
  assert.equal(liveGetOnly(search, flow({ o: 'list' }, { o: 'load' }, { o: 'create' })), undefined)

  const signal = { name: 'signal', op: { create: at('POST', '/signal'), list: at('GET', '/signal') } }
  const plan = liveGetOnly(signal, flow({ o: 'list', a: false }, { o: 'list', a: false, unreachable: true },
    { o: 'create' }))!
  assert.deepEqual(plan.excluded.map(({ id }) => id), ['signal.create.1'])
})

test('every live run leaves out a step on an operation the entity lacks, and what it acts on', () => {
  const account = { name: 'account', op: { remove: at('DELETE', '/api/account') } }
  const steps = flow({ o: 'create', a: false, unreachable: true, i: { ref: 'account_ref01' } },
    { o: 'remove', i: { ref: 'account_ref01' } })
  const plan = liveFlowPlan(account, steps)!
  assert.deepEqual(plan.excluded, [
    { id: 'account.create.0', reason: 'account has no create operation' },
    { id: 'account.remove.1', reason: 'acts on the record account.create.0 makes' },
  ])
  assert.deepEqual(plan.flow.step, [])

  const getOnly = liveGetOnly(account, steps)!
  assert.deepEqual(getOnly.excluded, [
    { id: 'account.create.0', reason: 'account has no create operation' },
    { id: 'account.remove.1', reason: 'GET-only live run: needs DELETE /api/account' },
  ])
  assert.deepEqual(liveGates(account, steps).map(({ getOnly, runs }) => [getOnly, runs]),
    [[true, false], [false, false]])

  const moon = { name: 'moon', op: { patch: at('PATCH', '/moon/{id}') } }
  const patched = liveFlowPlan(moon, flow({ o: 'create', a: false, unreachable: true, i: { ref: 'moon_ref01' } },
    { o: 'patch', i: { ref: 'moon_ref01' } }))!
  assert.deepEqual(patched.excluded[1], { id: 'moon.patch.1', reason: 'acts on the record moon.create.0 makes' })
})

test('a flow with no step to run has a plan that skips, and one whose every step runs has none', () => {
  const account = { name: 'account', op: { remove: at('DELETE', '/api/account') } }
  const empty = liveFlowPlan(account, flow())!
  assert.deepEqual([empty.excluded, empty.flow.step], [[], []])
  assert.equal(liveExcludedSummary(empty), 'Live coverage incomplete: the flow has no step to run')
  assert.equal(liveGetOnly(account, flow()), undefined)
  assert.deepEqual(liveGates(account, flow()).map(({ getOnly, runs }) => [getOnly, runs]), [[false, false]])

  const quote = { name: 'quote', op: { list: at('GET', '/quote') } }
  assert.equal(liveFlowPlan(quote, flow({ o: 'list' })), undefined)
  assert.deepEqual(liveGates(quote, flow({ o: 'list' })), [])

  const chart = { name: 'chart', op: { list: at('GET', '/chart'), load: at('GET', '/sky') } }
  const kept = liveFlowPlan(chart, flow({ o: 'create' }, { o: 'list' }, { o: 'load' }))!
  assert.deepEqual(kept.excluded.map(({ id }) => id), ['chart.create.0'])
  assert.deepEqual(liveGates(chart, flow({ o: 'create' }, { o: 'list' }, { o: 'load' }))
    .map(({ getOnly, runs }) => [getOnly, runs]), [[false, true]])
})

test('a required parameter with no example takes the first value its enum allows', () => {
  const parameters = [
    { name: 'asset', in: 'query', schema: { enum: ['BTC', 'ETH'] } },
    { name: 'chain', in: 'query', schema: { enum: ['eth'] } },
    { name: 'ccy', in: 'query', schema: { enum: ['EUR'] } },
    { name: 'kind', in: 'path', enum: ['spot'] },
    { name: 'tags', in: 'query', schema: { enum: [['a']] } },
  ]
  const ctx$ = { meta: { apidef: { operation: () => ({ protocol: 'http', parameters }) } } }
  const quote = { name: 'quote', op: { list: { points: [route('/quote/{kind}', [arg('param', 'kind', true)], [
    arg('query', 'asset', true), arg('query', 'chain', false), arg('query', 'ccy', true, 'USD'),
    arg('query', 'tags', true)])] } } }
  const live = liveEntity(ctx$, quote)
  const point = live.op.list.points[0]
  assert.deepEqual(point.g.params.map((a: any) => a.ex), ['spot'])
  assert.deepEqual(point.g.query.map((a: any) => a.ex), ['BTC', undefined, 'USD', undefined])
  assert.deepEqual(liveQueryExamples(point), [['asset', 'BTC'], ['ccy', 'USD']])
  assert.equal(quote.op.list.points[0].g.query[0].ex, undefined)
  assert.equal(liveEntity({}, quote), quote)
})

test('a live call leaves the client\'s own credential to the client', () => {
  const key = (kind: string) => ({ ...arg(kind, 'my_key', true, 'EX01'), fact: { sent: 'credential' } })
  const asset = arg('query', 'asset', true, 'BTC')
  const point = { ...route('/quote', [], [key('query'), asset]),
    q: { exist: ['my_key', 'asset'] }, fact: { exist: ['asset'] } }
  const quote = { name: 'quote', op: { list: { points: [point] } } }
  assert.deepEqual(liveQueryExamples(point), [['asset', 'BTC']])
  assert.deepEqual(liveRouteExamples(quote, 'list', []), [['asset', 'BTC']])
  assert.deepEqual(liveEntity({}, quote).op.list.points[0],
    { ...route('/quote', [], [asset]), q: { exist: ['asset'] } })

  for (const kind of ['header', 'cookie', 'query']) {
    const g = { params: [arg('param', 'id', true)], header: [], cookie: [], query: [asset] }
    const sent = { ...point, g: { ...g, [kind]: [...(g as any)[kind], key(kind)] } }
    assert.deepEqual(liveArgs(sent), g)
    assert.deepEqual(liveArgs({ ...sent, q: {}, fact: {} }), g)
    // Without the fact, the key is what chooses the point.
    assert.deepEqual(liveArgs({ ...sent, fact: {} }), sent.g)
  }
})


test('a GET-only direct test leaves to *_ENTID only an id that a create alone gives', () => {
  const game = { name: 'game', op: { create: at('POST', '/game'), load: at('GET', '/game/{gameId}') } }
  const seat = { name: 'seat', op: { load: at('GET', '/game/{game_id}/seat/{id}') } }
  const board = { name: 'board', op: { create: at('POST', '/board'), list: at('GET', '/board') } }
  const model = { main: { kit: { entity: { game, seat, board } } } }
  assert.deepEqual(liveDirectGetOnly(model, game, 'direct-load-game', ['game01']), [
    { key: 'game01', id: 'direct-load-game', reason: 'GET-only live run: needs game01, which only POST /game gives' },
  ])
  assert.deepEqual(liveDirectGetOnly(model, seat, 'direct-load-seat', ['game01', 'seat01', 'slug01'])
    .map(({ key }) => key), ['game01'])
  assert.deepEqual(liveDirectGetOnly(model, seat, 'direct-load-seat', ['board01']), [])
  const summary = liveExcludedSummary({ excluded: liveDirectGetOnly(model, game, 'direct-load-game', ['game01']) })
  assert.equal(summary, 'Live coverage incomplete: direct-load-game excluded ' +
    '(GET-only live run: needs game01, which only POST /game gives)')
})
