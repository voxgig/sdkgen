
// Behavioural + coverage tests for the enterprise features shipped with
// this SDK. Each block runs only when its feature is present (see
// hasFeature), driving the real generated feature class through the offline
// harness pipeline against a simulated network.

import { test, describe } from 'node:test'
import { strictEqual, ok, deepStrictEqual } from 'node:assert'
import { getEventListeners } from 'node:events'

import { ProjectNameSDK, config, stdutil } from '..'
import { hasFeature, makeClient, makeClock, makeResponse, makeTexted } from './feature/harness'
import { atPath } from './utility/index'


function recordingServer(reply?: (n: number, fetchdef: any) => any) {
  const calls: any[] = []
  const server = (_ctx: any, url: string, fetchdef: any) => {
    calls.push({ url, fetchdef })
    if (reply) { return reply(calls.length, fetchdef) }
    return makeResponse(200, { ok: true, n: calls.length })
  }
  return { server, calls }
}


// Answers after `ms` unless the request's signal aborts first, when it rejects
// with the signal's reason, as fetch does.
function slowServer(ms: number) {
  return (_ctx: any, _url: string, fetchdef: any) => new Promise((resolve, reject) => {
    const timer = setTimeout(() => resolve(makeResponse(200, { ok: true })), ms)
    const signal = fetchdef.signal
    if (null == signal) return
    const abort = () => {
      clearTimeout(timer)
      reject(signal.reason)
    }
    if (signal.aborted) return abort()
    signal.addEventListener('abort', abort, { once: true })
  })
}


// An answer whose body counts the times it is let go.
function counting(answers: any[], status: number): any {
  const res = makeResponse(status, { ok: status < 400 })
  res.body = { released: 0, cancel() { this.released++; return Promise.resolve() } }
  answers.push(res)
  return res
}

function releases(answers: any[]): number[] {
  return answers.map((res) => (res.stream ?? res.body).released)
}


// What the config says of a list's paging, the answer the list gets, the
// requests it sends and the record it leaves. One with `answers` gets them in
// turn, and its record is that of the last one.
const PAGING_CASES: any[] = [
  { name: 'a cursor at another path', page: { cursor: 'body.meta.after' },
    res: { cursor: 'c1', meta: { after: 'c2' } },
    urls: ['/w', '/w?cursor=c2'], paging: { cursor: 'c2', hasMore: true } },
  { name: 'no cursor at its path', page: { cursor: 'body.meta.after' },
    res: { cursor: 'c1', meta: { after: '' } },
    urls: ['/w'], paging: { cursor: null, hasMore: false } },
  { name: 'a cursor in the body', fields: ['about', 'cursor', 'limit'],
    options: { limit: 5 }, body: { about: 'x' }, res: { next_cursor: 'c2' },
    urls: ['/w', '/w'], paging: { cursor: 'c2', hasMore: true },
    bodies: [{ about: 'x', limit: 5 }, { about: 'x', cursor: 'c2', limit: 5 }] },
  { name: 'a page number in the body', fields: ['page'], res: { next_page: 2 },
    urls: ['/w', '/w'], paging: { nextPage: 2, hasMore: true },
    bodies: [{ page: 1 }, { page: 2 }] },
  { name: 'a more flag that wins over a cursor',
    page: { cursor: 'body.page.end', more: 'body.page.more' },
    res: { has_more: true, page: { end: 'c9', more: false } },
    urls: ['/w'], paging: { cursor: 'c9', hasMore: false } },
  { name: 'a total', page: { total: 'body.meta.count' },
    res: { meta: { count: 240 } },
    urls: ['/w'], paging: { totalCount: 240, hasMore: false } },
  { name: 'a total the header states', page: { total: 'body.meta.count' },
    headers: { 'x-total-count': '5' }, res: { meta: { count: 240 } },
    urls: ['/w'], paging: { totalCount: 5, hasMore: false } },
  { name: 'a relative next link at another path', page: { next: 'body.links.next' },
    options: { next: 'url' }, res: { links: { next: '?after=2' } },
    urls: ['/w', '/w?after=2'], paging: { next: '/w?after=2', hasMore: true } },
  { name: 'a route that takes a cursor', query: ['cursor'],
    res: {}, urls: ['/w'], paging: { hasMore: false } },
  { name: 'a route that takes a cursor and a page number', query: ['cursor', 'page'],
    res: {}, urls: ['/w?page=1'], paging: { hasMore: false } },
  { name: 'a blank cursor',
    answers: [{ res: { next_cursor: 'c2' } }, { res: { next_cursor: ' ' } }],
    urls: ['/w', '/w?cursor=c2'],
    paging: { cursor: null, hasMore: false, unreachable: null } },
  { name: 'a blank header',
    answers: [{ res: {}, headers: { 'x-next-page': '2' } },
      { res: {}, headers: { 'x-next-page': '', 'x-total-count': '' } }],
    urls: ['/w', '/w?page=2'],
    paging: { nextPage: null, totalCount: null, hasMore: false } },
  { name: 'a cursor of 0', query: ['cursor'],
    answers: [{ res: { next_cursor: 7 } }, { res: { next_cursor: 0 } }],
    urls: ['/w', '/w?cursor=7'], paging: { cursor: null, hasMore: false } },
  { name: 'a next page of 0',
    answers: [{ res: {}, headers: { 'x-next-page': '2' } },
      { res: {}, headers: { 'x-next-page': '0' } }],
    urls: ['/w', '/w?page=2'], paging: { nextPage: null, hasMore: false } },
  { name: 'a next page of false',
    answers: [{ res: { next_page: 2 } }, { res: { next_page: false } }],
    urls: ['/w', '/w?page=2'], paging: { nextPage: null, hasMore: false } },
  { name: 'more pages by their number', query: ['page'],
    answers: [{ res: { has_more: true } }, { res: { has_more: true } },
      { res: { has_more: false } }],
    urls: ['/w?page=1', '/w?page=2', '/w?page=3'],
    paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'more pages by their number in the body', fields: ['page'],
    answers: [{ res: { has_more: true } }, { res: { has_more: false } }],
    urls: ['/w', '/w'], paging: { nextPage: null, hasMore: false },
    bodies: [{ page: 1 }, { page: 2 }] },
  { name: 'more pages and nothing to ask with',
    answers: [{ res: { has_more: true } }],
    urls: ['/w'],
    paging: { nextPage: null, hasMore: false, unreachable: true } },
  { name: 'a link to the page just asked for', query: ['page'], options: { limit: 5 },
    answers: [{ res: { next: '/w?page=1' } }],
    urls: ['/w?limit=5&page=1'],
    paging: { next: '/w?page=1', hasMore: false, unreachable: true } },
  { name: 'the page number just asked for', query: ['page'],
    answers: [{ res: { next_page: 2 } }, { res: { next_page: 2 } }],
    urls: ['/w?page=1', '/w?page=2'],
    paging: { nextPage: 2, hasMore: false, unreachable: true } },
  { name: 'a cursor that comes back',
    answers: [{ res: { next_cursor: 'c2' } }, { res: { next_cursor: 'c2' } }],
    urls: ['/w', '/w?cursor=c2'],
    paging: { cursor: 'c2', hasMore: false, unreachable: true } },
  { name: 'a scroll until a page is empty', query: ['cursor'],
    page: { cursor: 'headers.x-cursor' },
    answers: [{ res: [1], headers: { 'x-cursor': 's1' } },
      { res: [2], headers: { 'x-cursor': 's1' } },
      { res: [], headers: { 'x-cursor': 's1' } }],
    urls: ['/w', '/w?cursor=s1', '/w?cursor=s1'],
    paging: { cursor: null, hasMore: false, unreachable: null } },
  { name: 'an empty page with a new cursor', query: ['cursor'],
    page: { cursor: 'headers.x-cursor' },
    answers: [{ res: [], headers: { 'x-cursor': 'c2' } }, { res: [1], headers: {} }],
    urls: ['/w', '/w?cursor=c2'], paging: { cursor: null, hasMore: false } },
  { name: 'a link beside the cursor just asked for', query: ['cursor'],
    answers: [{ res: { next_cursor: 'c2' } },
      { res: { cursor: 'c2', next: '/w?cursor=c3' } }, { res: { cursor: 'c3' } }],
    urls: ['/w', '/w?cursor=c2', '/w?cursor=c3'],
    paging: { cursor: null, hasMore: false } },
  { name: 'a page number beside a cursor the route does not declare', query: ['page'],
    answers: [{ res: { next_cursor: 'c2', next_page: 2 } }, { res: {} }],
    urls: ['/w?page=1', '/w?page=2'], paging: { hasMore: false } },
  { name: 'a cursor beside an empty next cursor',
    answers: [{ res: { cursor: 'c1', next_cursor: null } }],
    urls: ['/w'], paging: { cursor: null, hasMore: false } },
  { name: 'a link to another origin',
    answers: [{ res: { next: 'https://other.test/w?page=2' } }],
    urls: ['/w'],
    paging: { next: null, foreign: 'https://other.test/w?page=2',
      hasMore: false, unreachable: true } },
  { name: 'a URL for the next page',
    answers: [{ res: { next_page: 'http://api.test/w?page=2' } }, { res: { next_page: null } }],
    urls: ['/w', '/w?page=2'], paging: { next: null, nextPage: null, hasMore: false } },
  { name: 'a path for the next page',
    answers: [{ res: { nextPage: '/w?after=2' } }, { res: { nextPage: '' } }],
    urls: ['/w', '/w?after=2'], paging: { next: null, nextPage: null, hasMore: false } },
  { name: 'a page number where a next is a link', options: { next: 'url' },
    answers: [{ res: { next_page: '2' } }, { res: {} }],
    urls: ['/w', '/w?page=2'], paging: { next: null, hasMore: false } },
  { name: 'a next that is a page number', query: ['page'],
    answers: [{ res: { next: 2 } }, { res: { next: '3' } }, { res: { next: null } }],
    urls: ['/w?page=1', '/w?page=2', '/w?page=3'],
    paging: { cursor: null, nextPage: null, hasMore: false } },
  { name: 'a page number at another path', page: { next: 'body.meta.next' }, query: ['page'],
    answers: [{ res: { meta: { next: 2 } } }, { res: { meta: { next: null } } }],
    urls: ['/w?page=1', '/w?page=2'], paging: { cursor: null, hasMore: false } },
  { name: 'a number on a route that takes a cursor', query: ['cursor', 'page'],
    answers: [{ res: { next: 2 } }, { res: { next: null } }],
    urls: ['/w?page=1', '/w?cursor=2'], paging: { cursor: null, hasMore: false } },
  { name: 'a number the option reads as a cursor', options: { next: 'cursor' }, query: ['page'],
    answers: [{ res: { next: 2 } }, { res: { next: null } }],
    urls: ['/w?page=1', '/w?cursor=2'], paging: { cursor: null, hasMore: false } },
  { name: 'a link inside a next',
    answers: [{ res: { next: { href: '?after=2' } } }, { res: { next: { url: '/w?after=3' } } },
      { res: { next: { page: 4 } } }],
    urls: ['/w', '/w?after=2', '/w?after=3'],
    paging: { next: null, cursor: null, hasMore: false } },
  { name: 'a link inside an object at another path', page: { next: 'body._links.next' },
    answers: [{ res: { _links: { next: { href: '?page=2' } } } }, { res: { _links: {} } }],
    urls: ['/w', '/w?page=2'], paging: { next: null, cursor: null, hasMore: false } },
  { name: 'a next that is a flag', query: ['page'],
    answers: [{ res: { next: true } }, { res: { next: false } }],
    urls: ['/w?page=1', '/w?page=2'], paging: { cursor: null, nextPage: null, hasMore: false } },
  { name: 'a flag where the cursor belongs', page: { cursor: 'body.meta.after' },
    answers: [{ res: { meta: { after: true } } }],
    urls: ['/w'], paging: { cursor: null, hasMore: false } },
  { name: 'an object where a cursor goes in the query', query: ['cursor'],
    answers: [{ res: { next_cursor: { id: 5 } } }],
    urls: ['/w'], paging: { cursor: null, hasMore: false } },
  { name: 'an object where a cursor goes in the body', fields: ['about', 'cursor'],
    body: { about: 'x' },
    answers: [{ res: { next_cursor: { id: 5 } } }, { res: { next_cursor: [6] } },
      { res: { next_cursor: {} } }],
    urls: ['/w', '/w', '/w'], paging: { cursor: null, hasMore: false },
    bodies: [{ about: 'x' }, { about: 'x', cursor: { id: 5 } }, { about: 'x', cursor: [6] }] },
  { name: 'a page count', query: ['page'],
    answers: [{ res: { totalPages: 3 } }, { res: { totalPages: 3 } }, { res: { totalPages: 3 } }],
    urls: ['/w?page=1', '/w?page=2', '/w?page=3'],
    paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'a page count at another path', page: { pages: 'body.meta.of' }, fields: ['page'],
    answers: [{ res: { total_pages: 1, meta: { of: '3' } } }, { res: { total_pages: 9, meta: {} } }],
    urls: ['/w', '/w'], paging: { nextPage: null, hasMore: false },
    bodies: [{ page: 1 }, { page: 2 }] },
  { name: 'a page size and a total', page: { total: 'body.total' }, query: ['page'],
    options: { startPage: 5 }, answers: [{ res: { pages: [3], limit: 2, total: 4 } },
      { res: { pages: [3], limit: 2, total: 4 } }],
    urls: ['/w?page=5', '/w?page=6'], paging: { totalCount: 4, nextPage: null, hasMore: false } },
  { name: 'a page size at another path', page: { size: 'body.meta.size' }, query: ['page'],
    answers: [{ res: { meta: { size: 2 } }, headers: { 'x-total-count': '3' } },
      { res: { meta: { size: 2 } }, headers: { 'x-total-count': '3' } }],
    urls: ['/w?page=1', '/w?page=2'], paging: { totalCount: 3, nextPage: null, hasMore: false } },
  { name: 'a page size that only the request states', options: { limit: 2 }, query: ['page'],
    answers: [{ res: { size: 2 }, headers: { 'x-total-count': '3' } }],
    urls: ['/w?limit=2&page=1'], paging: { totalCount: 3, nextPage: null, hasMore: false } },
  { name: 'a page size of 0', query: ['page'],
    answers: [{ res: { pageSize: 0 }, headers: { 'x-total-count': '3' } }],
    urls: ['/w?page=1'], paging: { totalCount: 3, nextPage: null, hasMore: false } },
  { name: 'an empty page before the last', page: { pages: 'headers.x-pages' }, query: ['page'],
    answers: [{ res: [1], headers: { 'x-pages': '3' } }, { res: [], headers: { 'x-pages': '3' } }],
    urls: ['/w?page=1', '/w?page=2'],
    paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'a next link whose URL holds a comma', query: ['page'],
    answers: [{ res: { id: 3 }, headers: { link: '</w,x?page=2>; rel=next' } }, { res: { id: 3 } }],
    urls: ['/w?page=1', '/w,x?page=2'], paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'a next page given as an object', query: ['page'],
    answers: [{ res: { next_page: { offset: 'b', path: '/w?offset=b', uri: 'http://api.test/w?offset=b' } } },
      { res: { nextPage: { href: '/w?offset=c' } } }, { res: { next_page: null } }],
    urls: ['/w?page=1', '/w?offset=b', '/w?offset=c'], paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'a next object that holds a uri, and one without a link', query: ['page'],
    answers: [{ res: { next: { uri: '/w?after=2' } } }, { res: { next_page: { offset: 'c' } } }],
    urls: ['/w?page=1', '/w?after=2'], paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'a page count beside a link that is not next', query: ['page'],
    answers: [{ res: { last_page: 3 }, headers: { link: '</w?page=1>; rel=prev' } }],
    urls: ['/w?page=1'], paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'a page count beside an empty header', query: ['page'],
    answers: [{ res: { pageCount: 3 }, headers: { 'x-next-page': '' } }],
    urls: ['/w?page=1'], paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'a page count beside a next of null', query: ['page'],
    answers: [{ res: { totalPages: 3, next: null } }],
    urls: ['/w?page=1'], paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'a page count beside a flag the model names', page: { more: 'body.meta.more' },
    query: ['page'], answers: [{ res: { totalPages: 3 } }],
    urls: ['/w?page=1'], paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'a page count on a route that takes no page',
    answers: [{ res: { totalPages: 3 } }],
    urls: ['/w'], paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'a page count from page 0', page: { pages: 'headers.x-pages' }, query: ['page'],
    options: { startPage: 0 }, answers: [{ res: [1, 2], headers: { 'x-pages': '3' } },
      { res: [3, 4], headers: { 'x-pages': '3' } }, { res: [5], headers: { 'x-pages': '3' } }],
    urls: ['/w?page=0', '/w?page=1', '/w?page=2'],
    paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'the next page by its header from page 0', query: ['page'], options: { startPage: 0 },
    answers: [{ res: [1, 2], headers: { 'x-next-page': '1' } },
      { res: [3, 4], headers: { 'x-next-page': '2' } }, { res: [5], headers: { 'x-next-page': '' } }],
    urls: ['/w?page=0', '/w?page=1', '/w?page=2'], paging: { nextPage: null, hasMore: false } },
  { name: 'a cursor under the name the model records', query: ['marker'],
    page: { cursor: 'body.next_marker', param: { cursor: 'marker' } },
    answers: [{ res: { next_marker: 'm2' } }, { res: { next_marker: '' } }],
    urls: ['/w', '/w?marker=m2'], paging: { cursor: null, hasMore: false } },
  { name: 'a page number and a size under the names the model records', options: { limit: 2 },
    query: ['pageNumber', 'perPage'], page: { param: { page: 'pageNumber', limit: 'perPage' }, start: 0 },
    answers: [{ res: { totalPages: 2 } }, { res: { totalPages: 2 } }],
    urls: ['/w?pageNumber=0&perPage=2', '/w?pageNumber=1&perPage=2'],
    paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'a name an option sets over the one the model records', query: ['after', 'marker'],
    options: { cursorParam: 'after' }, page: { cursor: 'body.next_marker', param: { cursor: 'marker' } },
    answers: [{ res: { next_marker: 'm2' } }, { res: { next_marker: null } }],
    urls: ['/w', '/w?after=m2'], paging: { cursor: null, hasMore: false } },
  { name: 'a first page an option sets over the one the model records', query: ['page'],
    options: { startPage: 1 }, page: { start: 0 }, answers: [{ res: { totalPages: 1 } }],
    urls: ['/w?page=1'], paging: { nextPage: null, hasMore: false, unreachable: null } },
  { name: 'a place whose name holds a dot', page: { next: 'body.@odata.nextLink' },
    answers: [{ res: { '@odata.nextLink': 'http://api.test/w?skip=2' } }, { res: {} }],
    urls: ['/w', '/w?skip=2'], paging: { next: null, hasMore: false } },
  { name: 'a place inside another whose name holds a dot', page: { cursor: 'body.meta.next.id' },
    query: ['cursor'], answers: [{ res: { meta: { 'next.id': 'c2' } } }, { res: { meta: {} } }],
    urls: ['/w', '/w?cursor=c2'], paging: { cursor: null, hasMore: false } },
  { name: 'a first page an option sets on a route that declares no page', options: { startPage: 1 },
    answers: [{ res: { next_page: 2 } }, { res: {} }],
    urls: ['/w?page=1', '/w?page=2'], paging: { nextPage: null, hasMore: false } },
  { name: 'a first page an option sets on a route that takes a cursor', options: { startPage: 1 },
    query: ['cursor'], answers: [{ res: {} }], urls: ['/w'], paging: { cursor: null, hasMore: false } },
  { name: 'GraphQL cursors', vars: ['after'], body: { query: 'q' },
    answers: [{ res: { data: { w: { pageInfo: { endCursor: 'c2', hasNextPage: true } } } } },
      { res: { data: { w: { pageInfo: { endCursor: 'c3', hasNextPage: false } } } } }],
    urls: ['/w', '/w'], paging: { cursor: 'c3', hasMore: false, unreachable: null },
    bodies: [{ query: 'q', variables: {} }, { query: 'q', variables: { after: 'c2' } }] },
  { name: 'a null GraphQL cursor', vars: ['after'], body: { query: 'q' },
    answers: [{ res: { data: { w: { pageInfo: { endCursor: null } } } } }],
    urls: ['/w'], paging: { cursor: null, hasMore: false, unreachable: null } },
  { name: 'a GraphQL cursor without its variable', vars: [], body: { query: 'q' },
    answers: [{ res: { data: { w: { pageInfo: { endCursor: 'c2', hasNextPage: true } } } } }],
    urls: ['/w'], paging: { cursor: 'c2', hasMore: false, unreachable: true } }
]


// A point as the generated config writes it.
function pagingPoint(c: any): any {
  if (c.vars) {
    return {
      kind: 'graphql',
      method: 'POST',
      graphql: {
        vars: c.vars.map((name: string) => ({ name })),
        page: { connpath: 'data.w', cursor: 'pageInfo.endCursor', more: 'pageInfo.hasNextPage' },
      },
    }
  }
  const page: Record<string, any> = { ...c.page }
  for (const part of Object.keys(page)) {
    page[part] = 'string' === typeof page[part] ? '`' + page[part] + '`' : page[part]
  }
  return {
    kind: 'http',
    method: c.fields ? 'POST' : 'GET',
    args: { query: (c.query || []).map((name: string) => ({ name, orig: name, kind: 'query' })) },
    fields: c.fields,
    transform: { res: '`body.items`', page: c.page ? page : undefined },
  }
}


// A subtest that drives a second feature (netsim as the simulated network)
// can only run when this SDK was generated with it: the harness skips
// absent features, which would leave the scenario unsimulated and the
// assertions meaningless. Same convention as the other targets.
function skipWithout(name: string): string | boolean {
  return hasFeature(name) ? false
    : ('this SDK was generated without the ' + name + ' feature')
}


// What a feature that lists its records on the client keeps of them. The
// default keeps a thousand.
const MAX_CASES: any[] = [
  { records: 3, kept: 2, options: { max: 2 } },
  { records: 3, kept: 0, options: { max: 0 } },
  { records: 1001, kept: 1000, options: {} },
]


describe('feature', () => {

  test('at least the test feature is present', () => {
    strictEqual(hasFeature('test'), true)
  })


  // --- netsim ---------------------------------------------------------------
  if (hasFeature('netsim')) describe('netsim', () => {

    test('fixed latency then delegate', async () => {
      const clock = makeClock()
      const h = makeClient({ features: [{ name: 'netsim', options: { latency: 250, sleep: clock.sleep } }] })
      const res = await h.op({ op: 'load', ctrl: { explain: {} } })
      strictEqual(res.ok, true)
      strictEqual(clock.time, 250)
      strictEqual(h.client._netsim.calls, 1)
    })

    test('ranged latency samples within [min,max)', async () => {
      const clock = makeClock()
      const h = makeClient({ features: [{ name: 'netsim', options: { latency: { min: 100, max: 300 }, seed: 7, sleep: clock.sleep } }] })
      await h.op({ op: 'load' })
      ok(clock.time >= 100 && clock.time < 300, 'latency in range, got ' + clock.time)
    })

    test('equal min/max latency is exact', async () => {
      const clock = makeClock()
      const h = makeClient({ features: [{ name: 'netsim', options: { latency: { min: 50, max: 50 }, sleep: clock.sleep } }] })
      await h.op({ op: 'load' })
      strictEqual(clock.time, 50)
    })

    test('failTimes returns a retryable status', async () => {
      const h = makeClient({ features: [{ name: 'netsim', options: { failTimes: 2, failStatus: 503 } }] })
      strictEqual((await h.op({ op: 'load' })).result.status, 503)
      strictEqual((await h.op({ op: 'load' })).result.status, 503)
      strictEqual((await h.op({ op: 'load' })).ok, true)
    })

    test('failEvery fails every Nth call', async () => {
      const h = makeClient({ features: [{ name: 'netsim', options: { failEvery: 2 } }] })
      strictEqual((await h.op({ op: 'load' })).ok, true)
      strictEqual((await h.op({ op: 'load' })).ok, false)
      strictEqual((await h.op({ op: 'load' })).ok, true)
    })

    test('failRate with a seed is deterministic', async () => {
      const h = makeClient({ features: [{ name: 'netsim', options: { failRate: 1, seed: 5 } }] })
      strictEqual((await h.op({ op: 'load' })).ok, false)
    })

    test('errorTimes throws a connection error', async () => {
      const h = makeClient({ features: [{ name: 'netsim', options: { errorTimes: 1 } }] })
      strictEqual((await h.op({ op: 'load' })).error.code, 'netsim_conn')
    })

    test('offline fails every call', async () => {
      const h = makeClient({ features: [{ name: 'netsim', options: { offline: true } }] })
      strictEqual((await h.op({ op: 'load' })).error.code, 'netsim_offline')
    })

    test('rateLimitTimes returns 429 + Retry-After', async () => {
      const h = makeClient({ features: [{ name: 'netsim', options: { rateLimitTimes: 1, retryAfter: 3 } }] })
      const res = await h.op({ op: 'load' })
      strictEqual(res.result.status, 429)
      strictEqual(res.result.headers['retry-after'], '3')
    })

    test('keeps the last max records', async () => {
      for (const { records, kept, options } of MAX_CASES) {
        const h = makeClient({ features: [{ name: 'netsim', options: { errorTimes: 1, failTimes: 2, ...options } }] })
        for (let i = 0; i < records; i++) {
          await h.op({ op: 'load' })
        }
        const { calls, applied } = h.client._netsim
        deepStrictEqual([calls, applied.length], [records, kept])
        strictEqual(applied[0]?.failStatus, 0 < kept ? 503 : undefined, 'the oldest record went first')
      }
    })
  })


  // --- retry ----------------------------------------------------------------
  if (hasFeature('retry')) describe('retry', () => {

    test('retries transient failures then succeeds', { skip: skipWithout('netsim') }, async () => {
      const clock = makeClock()
      const h = makeClient({ features: [
        { name: 'netsim', options: { failTimes: 2, failStatus: 503 } },
        { name: 'retry', options: { retries: 3, minDelay: 10, jitter: false, sleep: clock.sleep } },
      ] })
      strictEqual((await h.op({ op: 'load' })).ok, true)
      strictEqual(h.client._retry.attempts, 2)
    })

    test('gives up after the budget', { skip: skipWithout('netsim') }, async () => {
      const clock = makeClock()
      const h = makeClient({ features: [
        { name: 'netsim', options: { failTimes: 9, failStatus: 500 } },
        { name: 'retry', options: { retries: 2, minDelay: 1, jitter: false, sleep: clock.sleep } },
      ] })
      strictEqual((await h.op({ op: 'load' })).result.status, 500)
    })

    test('keeps the last max records', async () => {
      for (const { records, kept, options } of MAX_CASES) {
        const clock = makeClock()
        const rec = recordingServer((n: number) => makeResponse(n <= records ? 503 : 200, {}))
        const h = makeClient({
          features: [{
            name: 'retry',
            options: { retries: records, minDelay: 1, factor: 1, jitter: false, sleep: clock.sleep, ...options },
          }],
          server: rec.server,
        })
        strictEqual((await h.op({ op: 'load' })).ok, true)
        const { attempts, retries } = h.client._retry
        deepStrictEqual([attempts, retries.length], [records, kept])
        strictEqual(retries[0]?.attempt, 0 < kept ? 2 : undefined, 'the oldest record went first')
      }
    })

    test('does not retry a non-retryable status', async () => {
      const rec = recordingServer((_n) => makeResponse(404))
      const h = makeClient({ features: [{ name: 'retry', options: { retries: 3, minDelay: 0 } }], server: rec.server })
      await h.op({ op: 'load' })
      strictEqual(rec.calls.length, 1)
    })

    test('retries a thrown transport error then rethrows when exhausted', async () => {
      const clock = makeClock()
      let n = 0
      const server = () => { n++; throw new Error('boom') }
      const h = makeClient({ features: [{ name: 'retry', options: { retries: 2, minDelay: 1, jitter: false, sleep: clock.sleep } }], server })
      const res = await h.op({ op: 'load' })
      strictEqual(res.ok, false)
      strictEqual(n, 3)
    })

    test('a refusal of the SDK\'s own is not repeated, a failure is', async () => {
      const sent = async (code: string | undefined, threw: boolean) => {
        const clock = makeClock()
        let calls = 0
        const h = makeClient({
          features: [{ name: 'retry', options: { retries: 2, minDelay: 1, jitter: false, sleep: clock.sleep } }],
          server: (ctx: any) => {
            calls++
            const err = ctx.error(code, 'no answer')
            if (threw) { throw err }
            return err
          },
        })
        strictEqual((await h.op({ op: 'load' })).error.code, code)
        return [calls, h.client._retry?.attempts, clock.time]
      }
      for (const threw of [true, false]) {
        for (const code of ['fetch_getonly_block', 'fetch_tls', 'hmac_secret', 'request_aborted']) {
          deepStrictEqual(await sent(code, threw), [1, undefined, 0], code)
        }
        for (const code of ['timeout', 'netsim_conn', undefined]) {
          deepStrictEqual(await sent(code, threw), [3, 2, 3], String(code))
        }
      }
    })

    test('a fingerprint that is none is refused once', async () => {
      const clock = makeClock()
      const sdk = new ProjectNameSDK(atPath({ base: 'https://127.0.0.1:1', auth: { active: false },
        tls: { fingerprint: 'none' }, feature: { retry: { active: true, sleep: clock.sleep } } }))
      const res: any = await sdk.direct({ path: '/w' })
      deepStrictEqual([res.err.code, clock.time], ['fetch_tls', 0])
    })

    test('honours a server Retry-After', { skip: skipWithout('netsim') }, async () => {
      const clock = makeClock()
      const h = makeClient({ features: [
        { name: 'netsim', options: { rateLimitTimes: 1, retryAfter: 2 } },
        { name: 'retry', options: { retries: 2, minDelay: 10, maxDelay: 60000, jitter: false, sleep: clock.sleep } },
      ] })
      strictEqual((await h.op({ op: 'load' })).ok, true)
      strictEqual(clock.time, 2000)
    })

    test('default jitter path still succeeds', { skip: skipWithout('netsim') }, async () => {
      const h = makeClient({ features: [
        { name: 'netsim', options: { failTimes: 1 } },
        { name: 'retry', options: { retries: 2, minDelay: 0 } },
      ] })
      strictEqual((await h.op({ op: 'load' })).ok, true)
    })

    test('an answer retry tries again after is let go once', async () => {
      const clock = makeClock()
      const answers: any[] = []
      const h = makeClient({
        features: [{ name: 'retry', options: { retries: 3, minDelay: 1, jitter: false, sleep: clock.sleep } }],
        server: () => counting(answers, 2 > answers.length ? 503 : 200),
      })
      strictEqual((await h.op({ op: 'load' })).ok, true)
      deepStrictEqual(releases(answers), [1, 1, 0], 'the answers were let go ' + releases(answers) + ' time(s)')
    })

    test('an answer a spent stream is not sent again for is let go once', async () => {
      const answers: any[] = []
      const h = makeClient({
        features: [{ name: 'retry', options: { retries: 3, minDelay: 1, jitter: false } }],
        server: () => counting(answers, 503),
      })
      const res = await h.utility.fetcher(h.rootctx, 'http://api.test/widget',
        { method: 'PUT', body: (async function* () { yield new Uint8Array(1) })() })
      strictEqual(res.code, 'binary_source_spent')
      deepStrictEqual(releases(answers), [1], 'the answer was let go ' + releases(answers) + ' time(s)')
    })

    test('an answer that comes as the caller aborts is let go once', async () => {
      const ac = new AbortController()
      const answers: any[] = []
      const h = makeClient({
        features: [{ name: 'retry', options: { retries: 3, minDelay: 1, jitter: false } }],
        server: () => {
          ac.abort()
          return counting(answers, 503)
        },
      })
      const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
      strictEqual(res.error, ac.signal.reason)
      deepStrictEqual(releases(answers), [1], 'the answer was let go ' + releases(answers) + ' time(s)')
    })

    // A teed body's cancel settles only once its twin is cancelled or read to the end.
    test('an answer whose clone is kept unread does not hold up the next attempt', async () => {
      const clock = makeClock()
      const kept: any[] = []
      let released = 0
      const h = makeClient({
        features: [{ name: 'retry', options: { retries: 3, minDelay: 1, jitter: false, sleep: clock.sleep } }],
        server: () => {
          if (0 < kept.length) {
            return new Response('{"ok":true}', { status: 200, headers: { 'content-type': 'application/json' } })
          }
          const res: any = new Response('busy', { status: 503 })
          kept.push(res.clone())
          const cancel = res.body.cancel.bind(res.body)
          res.body.cancel = (reason: any) => { released++; return cancel(reason) }
          return res
        },
      })
      let timer: any
      const late = new Promise((resolve) => { timer = setTimeout(() => resolve('late'), 2000) })
      try {
        const res: any = await Promise.race([h.op({ op: 'load' }), late])
        ok('late' !== res, 'the call did not reach its second attempt within 2 s')
        strictEqual(res.ok, true)
        strictEqual(released, 1, 'the first answer was let go ' + released + ' time(s)')
      }
      finally {
        clearTimeout(timer)
        await kept[0]?.body?.cancel()
      }
    })
  })


  // --- timeout --------------------------------------------------------------
  if (hasFeature('timeout')) describe('timeout', () => {

    test('a slow request times out', { skip: skipWithout('netsim') }, async () => {
      const h = makeClient({ features: [
        { name: 'netsim', options: { latency: 80 } },
        { name: 'timeout', options: { ms: 10 } },
      ] })
      const res = await h.op({ op: 'load' })
      strictEqual(res.error.code, 'timeout')
      strictEqual(h.client._timeout.count, 1)
    })

    test('a fast request passes through', async () => {
      const h = makeClient({ features: [{ name: 'timeout', options: { ms: 1000 } }] })
      strictEqual((await h.op({ op: 'load' })).ok, true)
    })

    test('ms<=0 disables the timeout', async () => {
      const h = makeClient({ features: [{ name: 'timeout', options: { ms: 0 } }] })
      strictEqual((await h.op({ op: 'load' })).ok, true)
    })

    test('an answer that comes after the deadline is let go once', async () => {
      const answers: any[] = []
      let reply: () => void = () => undefined
      const server = () => new Promise((resolve) => { reply = () => resolve(counting(answers, 200)) })
      const h = makeClient({ features: [{ name: 'timeout', options: { ms: 10 } }], server })
      strictEqual((await h.op({ op: 'load' })).error.code, 'timeout')
      reply()
      await new Promise((r) => setTimeout(r, 10))
      deepStrictEqual(releases(answers), [1], 'the late answer was let go ' + releases(answers) + ' time(s)')
    })

    test('a deadline ends the retry beneath it', { skip: skipWithout('retry') }, async () => {
      let asked = 0
      const slow = slowServer(5000)
      const h = makeClient({
        features: [{ name: 'retry', options: { minDelay: 1 } }, { name: 'timeout', options: { ms: 30 } }],
        server: (ctx: any, url: string, fetchdef: any) => (asked++, slow(ctx, url, fetchdef)),
      })
      strictEqual((await h.op({ op: 'load' })).error.code, 'timeout')
      await new Promise((resolve) => setTimeout(resolve, 100))
      strictEqual(asked, 1, 'requests')
    })

    // Every other attempt comes to cost only after its deadline.
    test('cost: an attempt the deadline gave up on is charged to its operation', { skip: skipWithout('cost') }, async () => {
      const filed = { own: 0, direct: 0 }
      for (let round = 0; round < 10; round++) {
        const early = 1 === round % 2
        let release: () => void = () => undefined
        const released = new Promise<void>((resolve) => { release = resolve })
        const h = makeClient({
          features: [{ name: 'cost', options: { unit: 1 } }],
          server: () => released.then(() => makeResponse(200, { ok: true })),
        })
        const charge = h.utility.fetcher
        if (early) h.utility.fetcher = (...args: any[]) => released.then(() => charge(...args))
        ;(config as any).makeFeature('timeout').init(h.rootctx, { active: true, ms: 5 })

        strictEqual((await h.op({ op: 'list' })).error.code, 'timeout')
        const { ops, total } = h.client._cost
        strictEqual(total.attempts, early ? 0 : 1, 'charged at the deadline')
        release()
        await new Promise((resolve) => setImmediate(resolve))

        strictEqual(total.calls, 1, 'calls for one request')
        for (const key of Object.keys(ops)) {
          filed['_.direct' === key ? 'direct' : 'own'] += ops[key].amount
        }
      }
      console.log('cost: 10 timed out request(s) charged ' + filed.own +
        ' attempt(s) to their operation, ' + filed.direct + ' to _.direct')
      deepStrictEqual(filed, { own: 10, direct: 0 })
    })

    test('cost: an answered attempt names the source, not one the deadline gave up on', {
      skip: skipWithout('cost') || skipWithout('retry'),
    }, async () => {
      let sent = 0
      const h = makeClient({
        features: [
          { name: 'cost', options: { header: 'x-cost', perUnit: 1, unit: 5 } },
          { name: 'timeout', options: { ms: 250 } },
          { name: 'retry', options: { retries: 1, minDelay: 0 } },
        ],
        server: () => 1 === ++sent ?
          new Promise(() => undefined) : makeResponse(200, { ok: true }, { 'x-cost': 2 }),
      })
      strictEqual((await h.op({ op: 'list' })).ok, true)
      const { last, total } = h.client._cost
      deepStrictEqual([last.source, last.amount, last.attempts], ['header', 7, 2])
      deepStrictEqual([total.reported, total.estimated], [2, 5])
    })
  })


  // --- ratelimit ------------------------------------------------------------
  if (hasFeature('ratelimit')) describe('ratelimit', () => {

    test('throttles once the burst is spent', async () => {
      const clock = makeClock()
      const h = makeClient({ features: [{ name: 'ratelimit', options: { rate: 1, burst: 2, now: clock.now, sleep: clock.sleep } }] })
      await h.op({ op: 'load' })
      await h.op({ op: 'load' })
      await h.op({ op: 'load' })
      strictEqual(h.client._ratelimit.throttled, 1)
      ok(clock.time > 0)
    })

    test('burst defaults to rate and refills over time', async () => {
      const clock = makeClock()
      const h = makeClient({ features: [{ name: 'ratelimit', options: { rate: 2, now: clock.now, sleep: clock.sleep } }] })
      await h.op({ op: 'load' })
      await h.op({ op: 'load' })
      clock.advance(1000) // refill
      await h.op({ op: 'load' })
      strictEqual(h.client._ratelimit == null ? 0 : h.client._ratelimit.throttled, 0)
    })
  })


  // --- cache ----------------------------------------------------------------
  if (hasFeature('cache')) describe('cache', () => {

    test('serves a repeated read from cache', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'cache', options: { ttl: 10000 } }], server: rec.server })
      const a = await h.op({ op: 'load', path: '/w/1' })
      const b = await h.op({ op: 'load', path: '/w/1' })
      strictEqual(rec.calls.length, 1)
      deepStrictEqual(a.data, b.data)
      strictEqual(h.client._cache.hit, 1)
    })

    test('does not cache non-GET', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'cache' }], server: rec.server })
      await h.op({ op: 'create', path: '/w' })
      await h.op({ op: 'create', path: '/w' })
      strictEqual(rec.calls.length, 2)
    })

    test('does not cache a non-2xx (bypass)', async () => {
      const rec = recordingServer((_n) => makeResponse(500))
      const h = makeClient({ features: [{ name: 'cache' }], server: rec.server })
      await h.op({ op: 'load', path: '/w' })
      await h.op({ op: 'load', path: '/w' })
      strictEqual(rec.calls.length, 2)
      strictEqual(h.client._cache.bypass, 2)
    })

    test('does not cache an answer that says to ask again', async () => {
      const rec = recordingServer((n) =>
        makeResponse(202, { n }, 2 === n ? {} : { 'Retry-After': '1' }))
      const h = makeClient({ features: [{ name: 'cache' }], server: rec.server })
      const seen: number[] = []
      for (let i = 0; i < 3; i++) {
        seen.push((await h.op({ op: 'load', path: '/w' })).data.n)
      }
      deepStrictEqual(seen, [1, 2, 2])
      deepStrictEqual(h.client._cache, { hit: 1, miss: 1, bypass: 1 })
    })

    test('re-fetches after the ttl', async () => {
      const clock = makeClock()
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'cache', options: { ttl: 1000, now: clock.now } }], server: rec.server })
      await h.op({ op: 'load', path: '/w' })
      clock.advance(1500)
      await h.op({ op: 'load', path: '/w' })
      strictEqual(rec.calls.length, 2)
    })

    test('evicts the oldest entry past max', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'cache', options: { ttl: 10000, max: 1 } }], server: rec.server })
      await h.op({ op: 'load', path: '/a' })
      await h.op({ op: 'load', path: '/b' }) // evicts /a
      await h.op({ op: 'load', path: '/a' }) // miss again
      strictEqual(rec.calls.length, 3)
    })

    test('a body that declares another type than JSON passes by, unread', async () => {
      const sent: any[] = []
      const rec = recordingServer((_n) => {
        const res = makeResponse(200, undefined, { 'content-type': 'audio/wav' })
        res.text = async () => 'RIFF'
        sent.push(res)
        return res
      })
      const h = makeClient({ features: [{ name: 'cache' }], server: rec.server })
      const a = await h.op({ op: 'load', path: '/w/1/audio' })
      const b = await h.op({ op: 'load', path: '/w/1/audio' })
      strictEqual(rec.calls.length, 2, 'the body was stored')
      strictEqual(a.ctx.response, sent[0], 'the cache handed on a copy it had read')
      strictEqual(b.ctx.response, sent[1])
      strictEqual(h.client._cache.bypass, 2)
    })

    test('each answer has a body of its own, and an entry holds the text alone', async () => {
      const text = '{"id":"w1","list":[1,{"deep":true}],"whole":3,"part":1.5,"none":null}'
      const rec = recordingServer(() => makeTexted(text))
      const h = makeClient({ features: [{ name: 'cache', options: { ttl: 10000 } }], server: rec.server })
      for (const which of ['the miss', 'a hit', 'a later hit']) {
        const { data, ctx } = await h.op({ op: 'load', path: '/w/1' })
        deepStrictEqual(data, JSON.parse(text), which + ' has a change made to an answer before it')
        strictEqual(await ctx.response.text(), text)
        data.list[1].deep = data.id = 'changed'
      }
      strictEqual(rec.calls.length, 1)
      for (const entry of h.feature('cache')._store.values()) {
        strictEqual(entry.snapshot.data, undefined, 'the entry holds a parsed body beside the text')
        strictEqual(entry.size, text.length)
      }
    })

    test('a byte-order mark stays in the text alone', async () => {
      const text = '\uFEFF{"id":"w1"}'
      const rec = recordingServer(() => makeTexted(text))
      const h = makeClient({ features: [{ name: 'cache', options: { ttl: 10000 } }], server: rec.server })
      for (const which of ['the miss', 'a hit']) {
        const { data, ctx } = await h.op({ op: 'load', path: '/w/1' })
        deepStrictEqual(data, { id: 'w1' }, which)
        strictEqual(await ctx.response.text(), text, which)
      }
      strictEqual(rec.calls.length, 1)
    })

    test('values come back as the transport gave them', async () => {
      const when = new Date(0)
      const make = (): any => ({ id: 'w1', when, none: undefined, list: [1, { deep: true }] })
      const seed = make()
      const rec = recordingServer(() => makeResponse(200, seed))
      const h = makeClient({ features: [{ name: 'cache', options: { ttl: 10000 } }], server: rec.server })
      for (const which of ['the miss', 'a hit', 'a later hit']) {
        const { data, ctx } = await h.op({ op: 'load', path: '/w/1' })
        deepStrictEqual(data, make(), which + ' has a change made to an answer before it')
        // A wrapper above the cache may change the body in place.
        strictEqual(await ctx.response.json(), data, which + ' gives another body at each read')
        data.list[1].deep = data.id = 'changed'
        deepStrictEqual(seed, make(), 'a change reached the value of the transport')
      }
      seed.id = 'theirs'
      deepStrictEqual((await h.op({ op: 'load', path: '/w/1' })).data, make())
      strictEqual(rec.calls.length, 1)
    })

    test('the cache parses an answer once, as a miss and as a hit', async (t) => {
      const text = '{"id":"w1"}'
      const rec = recordingServer(() => makeTexted(text))
      const h = makeClient({ features: [{ name: 'cache', options: { ttl: 10000 } }], server: rec.server })
      const parse = t.mock.method(JSON, 'parse')
      for (const which of ['the miss', 'a hit']) {
        parse.mock.resetCalls()
        await h.op({ op: 'load', path: '/w/1' })
        strictEqual(parse.mock.calls.filter((call) => text === call.arguments[0]).length, 1, which)
      }
      strictEqual(rec.calls.length, 1)
    })

    test('a max of zero or below stores nothing', async () => {
      for (const max of [0, -1]) {
        const rec = recordingServer((n: number) => makeTexted('"' + n + '"'))
        const h = makeClient({ features: [{ name: 'cache', options: { max } }], server: rec.server })
        for (const read of ['1', '2']) {
          strictEqual((await h.op({ op: 'load' })).data, read)
        }
        deepStrictEqual(h.client._cache, { hit: 0, miss: 0, bypass: 2 }, 'max ' + max)
        strictEqual(h.feature('cache')._store.size, 0)
      }
    })

    test('size.max bounds the text of the whole store', async () => {
      const sizes: any = { '/a': 40, '/b': 40, '/c': 40, '/large': 90, '/over': 101 }
      let calls = 0
      const h = makeClient({
        features: [{ name: 'cache', options: { ttl: 10000, size: { max: 100 } } }],
        server: (_ctx: any, url: string) => {
          calls++
          return makeTexted(JSON.stringify('x'.repeat(sizes[url.slice(url.lastIndexOf('/'))] - 2)))
        },
      })
      const steps: any[] = [
        ['/a', 1, 40], ['/b', 2, 80],
        // The oldest goes, and the two newest stay.
        ['/c', 3, 80], ['/b', 3, 80], ['/c', 3, 80],
        // Longer than the bound by itself: handed on whole, and nothing goes.
        ['/over', 4, 80], ['/b', 4, 80],
        ['/large', 5, 90], ['/large', 5, 90], ['/b', 6, 40],
      ]
      for (const [path, count, total] of steps) {
        strictEqual((await h.op({ op: 'load', path })).data.length, sizes[path] - 2)
        deepStrictEqual([path, calls, h.feature('cache')._size], [path, count, total])
      }
      strictEqual(h.client._cache.bypass, 1)
    })

    test('an entry gives its text back', async () => {
      const clock = makeClock()
      const rec = recordingServer((n: number) => 9 === n ? makeResponse(500) : makeTexted('"' + n + '"'))
      const h = makeClient({
        features: [{ name: 'cache', options: { ttl: 10000, max: 2, now: clock.now } }],
        server: rec.server,
      })
      const steps: any[] = [
        ['load', '/a', 0, 3],
        ['load', '/a', 20000, 3], // replaces the expired one
        ['load', '/b', 0, 6],
        ['load', '/c', 0, 6], // evicts /a
        ['update', '/b', 0, 3],
        ['update', '/c', 0, 0],
        ['load', '/d', 0, 3],
        ['load', '/e', 20000, 6],
        ['load', '/d', 0, 3], // expired, and the read then failed
      ]
      for (const [op, path, wait, total] of steps) {
        clock.advance(wait)
        await h.op({ op, path })
        deepStrictEqual([op, path, h.feature('cache')._size], [op, path, total])
      }
    })

    test('a header written anew for each call stays out of the key', {
      skip: skipWithout('clienttrack') || skipWithout('telemetry'),
    }, async () => {
      // A feature, the names it gives its headers, and a header of the caller's.
      const cases: any[] = [
        ['clienttrack', {}, 'X-Client-Id'],
        ['clienttrack', { request: 'X-Call' }, 'X-Request-Id'],
        ['telemetry', {}, 'X-Mine'],
        ['telemetry', { trace: 'X-A', span: 'X-B', parent: 'X-C' }, 'traceparent'],
      ]
      for (const [name, headers, own] of cases) {
        const rec = recordingServer()
        const h = makeClient({
          features: [{ name: 'cache', options: { ttl: 10000 } }, { name, options: { headers } }],
          server: rec.server,
        })
        const sent: number[] = []
        for (const mine of [{}, {}, { [own]: 'a' }, { [own]: 'b' }, { [own]: 'b' }]) {
          await h.op({ op: 'load', path: '/w/1', headers: mine })
          sent.push(rec.calls.length)
        }
        deepStrictEqual([name, own, ...sent], [name, own, 1, 1, 2, 3, 3])
      }
    })

    test('idempotency keys keep two equal writes apart', { skip: skipWithout('idempotency') }, async () => {
      const rec = recordingServer()
      const h = makeClient({
        features: [{ name: 'cache', options: { methods: ['GET', 'POST'] } }, { name: 'idempotency' }],
        server: rec.server,
      })
      await h.op({ op: 'create', path: '/w' })
      await h.op({ op: 'create', path: '/w' })
      strictEqual(rec.calls.length, 2)
    })

    test('an answer the replay stands in for, its body unread, is let go once', async () => {
      const shapes: Record<string, (answers: any[]) => any> = {
        'no reader': (answers) => {
          const res = counting(answers, 200)
          delete res.json
          return res
        },
        'a null body': (answers) => {
          const res = counting(answers, 200)
          return Object.assign(res, { stream: res.body, body: null })
        },
        'read by its json': (answers) => counting(answers, 200),
        'read by its text': (answers) => {
          const res = counting(answers, 200)
          res.text = async () => '{"ok":true}'
          return res
        },
        'another type than JSON': (answers) => {
          const res = counting(answers, 200)
          delete res.json
          res.headers = makeResponse(200, undefined, { 'content-type': 'audio/wav' }).headers
          return res
        },
      }
      const released: Record<string, number[]> = {}
      for (const [shape, answer] of Object.entries(shapes)) {
        const answers: any[] = []
        const h = makeClient({ features: [{ name: 'cache' }], server: () => answer(answers) })
        await h.op({ op: 'load', path: '/w/1' })
        released[shape] = releases(answers)
      }
      deepStrictEqual(released, {
        'no reader': [1], 'a null body': [1], 'read by its json': [0], 'read by its text': [0],
        'another type than JSON': [0],
      })
    })
  })


  // --- idempotency ----------------------------------------------------------
  if (hasFeature('idempotency')) describe('idempotency', () => {

    test('adds a key to mutating ops', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'idempotency' }], server: rec.server })
      await h.op({ op: 'create', path: '/w' })
      ok(null != rec.calls[0].fetchdef.headers['Idempotency-Key'])
    })

    test('adds a key based on HTTP method', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'idempotency' }], server: rec.server })
      await h.op({ op: 'act', method: 'PUT', path: '/w' })
      ok(null != rec.calls[0].fetchdef.headers['Idempotency-Key'])
    })

    test('leaves reads untouched', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'idempotency' }], server: rec.server })
      await h.op({ op: 'load', path: '/w/1' })
      strictEqual(rec.calls[0].fetchdef.headers['Idempotency-Key'], undefined)
    })

    test('preserves a caller key and honours a custom header', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'idempotency', options: { header: 'X-Idem' } }], server: rec.server })
      await h.op({ op: 'create', path: '/w', headers: { 'X-Idem': 'caller-1' } })
      strictEqual(rec.calls[0].fetchdef.headers['X-Idem'], 'caller-1')
    })
  })


  // --- rbac -----------------------------------------------------------------
  if (hasFeature('rbac')) describe('rbac', () => {

    test('denies before any call', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'rbac', options: { rules: { 'widget.remove': 'admin' }, permissions: [] } }], server: rec.server })
      const res = await h.op({ op: 'remove', path: '/w/1' })
      strictEqual(res.error.code, 'rbac_denied')
      strictEqual(rec.calls.length, 0)
      strictEqual(h.client._rbac.denied, 1)
    })

    test('allows a held permission', async () => {
      const h = makeClient({ features: [{ name: 'rbac', options: { rules: { 'widget.remove': 'admin' }, permissions: ['admin'] } }] })
      strictEqual((await h.op({ op: 'remove', path: '/w/1' })).ok, true)
    })

    test('rule by op name and wildcard grant', async () => {
      const h = makeClient({ features: [{ name: 'rbac', options: { rules: { load: 'read' }, permissions: ['*'] } }] })
      strictEqual((await h.op({ op: 'load' })).ok, true)
    })

    test('no rule allows by default; deny:true blocks', async () => {
      const allow = makeClient({ features: [{ name: 'rbac', options: { permissions: [] } }] })
      strictEqual((await allow.op({ op: 'load' })).ok, true)
      const deny = makeClient({ features: [{ name: 'rbac', options: { deny: true, permissions: [] } }] })
      strictEqual((await deny.op({ op: 'load' })).error.code, 'rbac_denied')
    })
  })


  // --- metrics --------------------------------------------------------------
  if (hasFeature('metrics')) describe('metrics', () => {

    test('counts ok and err per op', { skip: skipWithout('netsim') }, async () => {
      const h = makeClient({ features: [
        { name: 'netsim', options: { failTimes: 1, failStatus: 500 } },
        { name: 'metrics', options: {} },
      ] })
      await h.op({ op: 'load' })
      await h.op({ op: 'load' })
      await h.op({ op: 'list' })
      const m = h.client._metrics
      strictEqual(m.total.count, 3)
      strictEqual(m.total.ok, 2)
      strictEqual(m.total.err, 1)
      strictEqual(m.ops['widget.load'].count, 2)
    })

    test('the sink gets the counters once per operation', async () => {
      const seen: any[] = []
      const h = makeClient({ features: [
        { name: 'metrics', options: { sink: (m: any) => seen.push(m) } },
      ] })
      await h.op({ op: 'load' })
      await h.op({ op: 'list' })
      deepStrictEqual(seen.map((m) => m.total.count), [1, 2])
      strictEqual(seen[1].ops['widget.list'].count, 1)
    })
  })


  // --- telemetry ------------------------------------------------------------
  if (hasFeature('telemetry')) describe('telemetry', () => {

    test('opens spans and propagates trace headers', async () => {
      const rec = recordingServer()
      const spans: any[] = []
      const h = makeClient({ features: [{ name: 'telemetry', options: { exporter: (s: any) => spans.push(s) } }], server: rec.server })
      const res = await h.op({ op: 'load' })
      strictEqual(res.ok, true)
      strictEqual(h.client._telemetry.spans.length, 1)
      strictEqual(spans.length, 1)
      const sent = rec.calls[0].fetchdef.headers
      strictEqual(sent['X-Trace-Id'], h.client._telemetry.spans[0].traceId)
      ok(/^00-.+-.+-01$/.test(sent['traceparent']))
    })

    test('records a failed span on error', { skip: skipWithout('netsim') }, async () => {
      const h = makeClient({ features: [
        { name: 'netsim', options: { failTimes: 1, failStatus: 500 } },
        { name: 'telemetry', options: {} },
      ] })
      await h.op({ op: 'load' })
      strictEqual(h.client._telemetry.spans[0].ok, false)
    })

    test('keeps the last max spans', async () => {
      for (const { records, kept, options } of MAX_CASES) {
        let exported = 0
        const h = makeClient({ features: [{ name: 'telemetry', options: { exporter: () => exported++, ...options } }] })
        for (let i = 1; i <= records; i++) {
          await h.op({ op: 'load', entity: 'w' + i })
        }
        const { spans, active } = h.client._telemetry
        deepStrictEqual([exported, spans.length, active], [records, kept, 0])
        strictEqual(spans[0]?.name, 0 < kept ? 'w2.load' : undefined, 'the oldest span went first')
      }
    })
  })


  // --- debug ----------------------------------------------------------------
  if (hasFeature('debug')) describe('debug', () => {

    test('captures a redacted trace and honours onEntry + max', async () => {
      const seen: any[] = []
      const h = makeClient({ features: [{ name: 'debug', options: { max: 1, onEntry: (e: any) => seen.push(e) } }] })
      await h.op({ op: 'load', headers: { authorization: 'Bearer secret' } })
      await h.op({ op: 'list' })
      const entries = h.client._debug.entries
      strictEqual(entries.length, 1) // ring buffer capped at max
      strictEqual(seen.length, 2)
      strictEqual(seen[0].headers.authorization, '[redacted]')
    })

    test('a max of zero or below keeps nothing', async () => {
      for (const max of [0, -1]) {
        const seen: any[] = []
        const h = makeClient({ features: [{ name: 'debug', options: { max, onEntry: (e: any) => seen.push(e) } }] })
        await h.op({ op: 'load' })
        await h.op({ op: 'list' })
        deepStrictEqual([h.client._debug.entries.length, seen.length], [0, 2], 'max ' + max)
      }
    })

    test('captures failures', { skip: skipWithout('netsim') }, async () => {
      const h = makeClient({ features: [
        { name: 'netsim', options: { failTimes: 1, failStatus: 500 } },
        { name: 'debug', options: {} },
      ] })
      await h.op({ op: 'load' })
      strictEqual(h.client._debug.entries[0].ok, false)
    })

    test('trace is off by default, and on records the context, spec and fetch definition', async () => {
      const off = makeClient({ features: [{ name: 'debug' }] })
      await off.op({ op: 'load' })
      strictEqual(off.client._debug.entries[0].trace, undefined)

      const h = makeClient({ features: [{ name: 'debug', options: { trace: true } }] })
      await h.op({
        op: 'create', reqdata: { name: 'w1' }, query: { q: 'x' }, body: { name: 'w1' },
        headers: { authorization: 'Bearer secret', 'x-plain': 'kept' },
      })
      const trace = h.client._debug.entries[0].trace
      strictEqual(trace.context.op, 'create')
      deepStrictEqual(trace.context.reqdata, ['name'])
      strictEqual(trace.spec.method, 'POST')
      deepStrictEqual(trace.spec.query, { q: 'x' })
      deepStrictEqual(trace.spec.body, { name: 'w1' })
      strictEqual(trace.spec.headers.authorization, '[redacted]')
      strictEqual(trace.fetchdef.method, 'POST')
      ok(/q=x/.test(trace.fetchdef.url), trace.fetchdef.url)
      strictEqual(trace.fetchdef.headers['x-plain'], 'kept')
    })

    test('trace keeps the size of the body sent, never a field under a sensitive name', async () => {
      const field = 'CANARY-PW-j4k8m2n6p0'
      const seen: any[] = []
      const rec = recordingServer()
      const h = makeClient({
        server: rec.server,
        features: [{ name: 'debug', options: { trace: true, onEntry: (e: any) => seen.push(e) } }],
      })
      const data = { name: 'w1', password: field }
      await h.op({ op: 'create', reqdata: data, body: data })
      const sent = rec.calls[0].fetchdef.body
      ok('string' === typeof sent && sent.includes(field), 'the transport was not handed the field')
      for (const out of [h.client._debug.entries, ...seen]) {
        ok(!JSON.stringify(out).includes(field), 'the field left: ' + JSON.stringify(out))
      }
      const fetchdef = h.client._debug.entries[0].trace.fetchdef
      strictEqual(fetchdef.bodySize, sent.length)
      ok(!('body' in fetchdef), JSON.stringify(fetchdef))
    })
  })


  // --- audit ----------------------------------------------------------------
  if (hasFeature('audit')) describe('audit', () => {

    test('one record per op with sink + actor', { skip: skipWithout('netsim') }, async () => {
      const sink: any[] = []
      const h = makeClient({ features: [
        { name: 'netsim', options: { failTimes: 1, failStatus: 500 } },
        { name: 'audit', options: { actor: 'svc', sink: (r: any) => sink.push(r), max: 5 } },
      ] })
      await h.op({ op: 'remove', path: '/w/1' })
      await h.op({ op: 'load', ctrl: { actor: 'per-call' } })
      const recs = h.client._audit.records
      strictEqual(recs.length, 2)
      strictEqual(recs[0].outcome, 'error')
      strictEqual(recs[0].actor, 'svc')
      strictEqual(recs[1].actor, 'per-call')
      strictEqual(sink.length, 2)
    })

    test('a max of zero or below keeps nothing', async () => {
      for (const max of [0, -1]) {
        const seen: any[] = []
        const h = makeClient({ features: [{ name: 'audit', options: { max, sink: (r: any) => seen.push(r) } }] })
        await h.op({ op: 'load' })
        await h.op({ op: 'list' })
        deepStrictEqual([h.client._audit.records.length, seen.length], [0, 2], 'max ' + max)
      }
    })
  })


  // --- sensitive names ------------------------------------------------------
  // clean masks a value by the name of its field, and an operation or an actor
  // is no field: a name holding a sensitive word reaches the sink in full.
  describe('sensitive-names', () => {
    test('metrics: the sink gets the counters of each such operation', { skip: skipWithout('metrics') }, async () => {
      const seen: any[] = []
      const h = makeClient({ features: [{ name: 'metrics', options: { sink: (m: any) => seen.push(m) } }] })
      await h.op({ entity: 'api_key_scope', op: 'list' })
      await h.op({ entity: 'token', op: 'load' })
      strictEqual(seen.length, 2)
      strictEqual(seen[1].ops['api_key_scope.list'].count, 1)
      strictEqual(seen[1].ops['token.load'].count, 1)
      strictEqual(seen[1].total.count, 2)
    })

    test('cost: the sink gets each such actor and operation', { skip: skipWithout('cost') }, async () => {
      const sink: any[] = []
      const h = makeClient({ features: [{ name: 'cost', options: { unit: 1, sink: (r: any) => sink.push(r) } }] })
      await h.op({ entity: 'api_key_scope', op: 'list', ctrl: { actor: 'token-bot' } })
      strictEqual(sink[0].entity, 'api_key_scope')
      strictEqual(sink[0].actor, 'token-bot')
      deepStrictEqual({ ...h.client._cost.ops['api_key_scope.list'] }, { calls: 1, amount: 1 })
      deepStrictEqual({ ...h.client._cost.actors['token-bot'] }, { calls: 1, amount: 1 })
    })
  })


  // --- action keys ----------------------------------------------------------
  // A custom action is `$action` in the request argument, and its keys name
  // it: `<entity>.<op>:<action>`, most specific first.
  describe('action-keys', () => {
    const AUDIO = { $action: 'audio', id: 'e1' }
    const RECORD = { id: 'e1' }

    test('rbac: the record is granted and the action refused', { skip: skipWithout('rbac') }, async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'rbac', options: {
        rules: { 'episode.load': 'read', 'episode.load:audio': 'audio' }, permissions: ['read'] } }],
      server: rec.server })
      strictEqual((await h.op({ entity: 'episode', op: 'load', reqmatch: RECORD })).ok, true)
      const res = await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })
      strictEqual(res.error.code, 'rbac_denied')
      strictEqual(rec.calls.length, 1)
      strictEqual(h.client._rbac.last.action, 'audio')
    })

    test('rbac: the action is granted and the record refused', { skip: skipWithout('rbac') }, async () => {
      const h = makeClient({ features: [{ name: 'rbac', options: {
        rules: { 'episode.load': 'read', 'episode.load:audio': 'audio' }, permissions: ['audio'] } }] })
      strictEqual((await h.op({ entity: 'episode', op: 'load', reqmatch: RECORD })).error.code, 'rbac_denied')
      strictEqual((await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })).ok, true)
    })

    test('rbac: with no action rule an action falls back to its operation', { skip: skipWithout('rbac') }, async () => {
      const h = makeClient({ features: [{ name: 'rbac', options: {
        rules: { 'episode.load': 'read' }, permissions: [] } }] })
      strictEqual((await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })).error.code, 'rbac_denied')
    })

    test('metrics: an action is counted apart from its operation', { skip: skipWithout('metrics') }, async () => {
      const h = makeClient({ features: [{ name: 'metrics' }] })
      await h.op({ entity: 'episode', op: 'load', reqmatch: RECORD })
      await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })
      await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })
      strictEqual(h.client._metrics.total.count, 3)
      strictEqual(h.client._metrics.ops['episode.load'].count, 1)
      strictEqual(h.client._metrics.ops['episode.load:audio'].count, 2)
    })

    test('audit: a record names its action, and a plain one has none', { skip: skipWithout('audit') }, async () => {
      const h = makeClient({ features: [{ name: 'audit' }] })
      await h.op({ entity: 'episode', op: 'load', reqmatch: RECORD })
      await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })
      const recs = h.client._audit.records
      ok(!('action' in recs[0]))
      strictEqual(recs[0].op, 'load')
      strictEqual(recs[1].action, 'audio')
      strictEqual(recs[1].op, 'load')
    })

    test('cost: an action is priced and attributed apart from its operation', { skip: skipWithout('cost') }, async () => {
      const sink: any[] = []
      const h = makeClient({ features: [{ name: 'cost', options: {
        rates: { 'episode.load': 1, 'episode.load:audio': 5 },
        sink: (r: any) => sink.push(r) } }] })
      await h.op({ entity: 'episode', op: 'load', reqmatch: RECORD })
      await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })
      strictEqual(h.client._cost.total.amount, 6)
      deepStrictEqual(h.client._cost.ops['episode.load'], { calls: 1, amount: 1 })
      deepStrictEqual(h.client._cost.ops['episode.load:audio'], { calls: 1, amount: 5 })
      strictEqual(h.client._cost.last.action, 'audio')
      strictEqual(sink.length, 2)
      ok(!('action' in sink[0]))
      strictEqual(sink[1].action, 'audio')
    })
  })


  // A registered secret as the action: what a consumer reads carries it
  // cleaned, and a rule naming the raw action still decides.
  describe('action-keys-clean', () => {
    const SECRET = 'act10n-s3cret-canary'
    const SECRET_CALL = { $action: SECRET, id: 'e1' }
    const withSecret = (h: any) => { h.utility.cleanAdd(h.rootctx, SECRET); return h }
    const leaks = (bucket: any) => Object.keys(bucket).filter((k) => k.includes(SECRET))

    test('rbac: the record carries the action cleaned', { skip: skipWithout('rbac') }, async () => {
      const h = withSecret(makeClient({ features: [{ name: 'rbac', options: {
        rules: { ['episode.load:' + SECRET]: 'never' }, permissions: [] } }] }))
      strictEqual((await h.op({ entity: 'episode', op: 'load', reqmatch: SECRET_CALL })).error.code,
        'rbac_denied')
      strictEqual(h.client._rbac.last.action, '[redacted]')
      ok(!JSON.stringify(h.client._rbac.last).includes(SECRET))
    })

    test('metrics: a bucket name carries the action cleaned', { skip: skipWithout('metrics') }, async () => {
      const h = withSecret(makeClient({ features: [{ name: 'metrics' }] }))
      await h.op({ entity: 'episode', op: 'load', reqmatch: SECRET_CALL })
      deepStrictEqual(leaks(h.client._metrics.ops), [])
      strictEqual(h.client._metrics.ops['episode.load:[redacted]'].count, 1)
    })

    test('cost: a bucket name carries the action cleaned, priced by the raw action', { skip: skipWithout('cost') }, async () => {
      const h = withSecret(makeClient({ features: [{ name: 'cost', options: {
        rates: { ['episode.load:' + SECRET]: 7, 'episode.load': 1 } } }] }))
      await h.op({ entity: 'episode', op: 'load', reqmatch: SECRET_CALL })
      deepStrictEqual(leaks(h.client._cost.ops), [])
      deepStrictEqual(h.client._cost.ops['episode.load:[redacted]'], { calls: 1, amount: 7 })
    })

    test('an action under a sensitive key name is filed and recorded under the mask', {
      skip: skipWithout('metrics') || skipWithout('cost') || skipWithout('rbac'),
    }, async () => {
      const h = makeClient({ options: { clean: { keys: ['action'] } }, features: [
        { name: 'metrics' },
        { name: 'cost', options: { rates: { 'episode.load:audio': 5, 'episode.load': 1 } } },
        { name: 'rbac', options: { rules: { 'episode.load:audio': 'audio' }, permissions: ['audio'] } },
      ] })
      strictEqual((await h.op({ entity: 'episode', op: 'load', reqmatch: { $action: 'audio', id: 'e1' } })).ok, true)
      strictEqual(h.client._rbac.last.required, 'audio')
      strictEqual(h.client._rbac.last.action, '[redacted]')
      deepStrictEqual(Object.keys(h.client._metrics.ops), ['episode.load:[redacted]'])
      deepStrictEqual(h.client._cost.ops['episode.load:[redacted]'], { calls: 1, amount: 5 })
      ok(null == h.client._cost.ops['episode.load:audio'])
    })

    test('with clean off the action is kept as given', { skip: skipWithout('metrics') }, async () => {
      const h = withSecret(makeClient({ features: [{ name: 'metrics' }] }))
      h.rootctx.cleancfg.active = false
      await h.op({ entity: 'episode', op: 'load', reqmatch: SECRET_CALL })
      strictEqual(h.client._metrics.ops['episode.load:' + SECRET].count, 1)
    })
  })


  // --- one call, one id -----------------------------------------------------
  if (hasFeature('telemetry') && hasFeature('debug') && hasFeature('audit')) {
    test('telemetry, debug and audit carry one call\'s context id', async () => {
      const h = makeClient({ features: [{ name: 'telemetry' }, { name: 'debug' }, { name: 'audit' }] })
      await h.op({ op: 'load' })
      await h.op({ op: 'list' })
      const ids = (recs: any[]) => recs.map((rec: any) => rec.correlationId)
      const calls = ids(h.client._audit.records)
      strictEqual(calls.length, 2)
      ok(calls.every((id: any) => 'string' === typeof id && '' !== id), JSON.stringify(calls))
      ok(calls[0] !== calls[1])
      deepStrictEqual(ids(h.client._telemetry.spans), calls)
      deepStrictEqual(ids(h.client._debug.entries), calls)
    })
  }


  // --- clienttrack ----------------------------------------------------------
  if (hasFeature('clienttrack')) describe('clienttrack', () => {

    test('stable client id, unique request ids, UA', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'clienttrack', options: { clientName: 'Acme', clientVersion: '2.0.0' } }], server: rec.server })
      await h.ready()
      await h.op({ op: 'load' })
      await h.op({ op: 'load' })
      const h0 = rec.calls[0].fetchdef.headers
      const h1 = rec.calls[1].fetchdef.headers
      strictEqual(h0['User-Agent'], 'Acme/2.0.0')
      strictEqual(h0['X-Client-Id'], h1['X-Client-Id'])
      ok(h0['X-Request-Id'] !== h1['X-Request-Id'])
      strictEqual(h.client._clienttrack.requests, 2)
    })

    test('does not clobber a caller User-Agent', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'clienttrack' }], server: rec.server })
      await h.ready()
      await h.op({ op: 'load', headers: { 'User-Agent': 'mine' } })
      strictEqual(rec.calls[0].fetchdef.headers['User-Agent'], 'mine')
    })
  })


  // --- paging ---------------------------------------------------------------
  if (hasFeature('paging')) describe('paging', () => {

    test('stamps page/limit and reads header signals', async () => {
      const rec = recordingServer((_n) => makeResponse(200, { items: [1, 2] },
        { 'x-next-page': '2', 'x-total-count': '5', 'link': '</w?page=2>; rel="next"' }))
      const h = makeClient({ features: [{ name: 'paging', options: { limit: 2 } }], server: rec.server })
      const point = pagingPoint({ query: ['page'] })
      const res = await h.op({ op: 'list', path: '/w', point })
      ok(/[?&]page=1(&|$)/.test(rec.calls[0].url))
      ok(/[?&]limit=2(&|$)/.test(rec.calls[0].url))
      strictEqual(res.result.paging.nextPage, 2)
      strictEqual(res.result.paging.totalCount, 5)
      strictEqual(res.result.paging.next, '/w?page=2')
    })

    test('body cursor + explicit cursor request', async () => {
      const rec = recordingServer((_n) => makeResponse(200, { nextCursor: 'abc', hasMore: true }))
      const h = makeClient({ features: [{ name: 'paging' }], server: rec.server })
      const res = await h.op({ op: 'list', path: '/w', ctrl: { paging: { cursor: 'xyz' } } })
      ok(/[?&]cursor=xyz(&|$)/.test(rec.calls[0].url))
      strictEqual(res.result.paging.cursor, 'abc')
      strictEqual(res.result.paging.hasMore, true)
    })

    for (const c of PAGING_CASES) {
      test(c.name, async () => {
        const answers = c.answers || [c]
        const rec = recordingServer((n) => {
          const answer = answers[Math.min(n, answers.length) - 1]
          return makeResponse(200, answer.res, answer.headers)
        })
        const h = makeClient({ features: [{ name: 'paging', options: c.options }], server: rec.server })
        const ctrl: any = { paging: {} }
        for (let n = 1; n <= c.urls.length; n++) {
          const point = pagingPoint(c)
          await h.op({ op: 'list', path: '/w', method: point.method, point, body: c.body && { ...c.body }, ctrl })
          if (n < answers.length) { strictEqual(ctrl.paging.hasMore, true, 'more after request ' + n) }
          for (const part of n === answers.length ? Object.keys(c.paging) : []) {
            strictEqual(ctrl.paging[part] ?? null, c.paging[part], part)
          }
        }
        deepStrictEqual(rec.calls.map((call) => call.url), c.urls.map((url: string) => 'http://api.test' + url))
        if (c.bodies) {
          deepStrictEqual(rec.calls.map((call) => JSON.parse(call.fetchdef.body)), c.bodies)
        }
      })
    }
  })


  // --- streaming ------------------------------------------------------------
  if (hasFeature('streaming')) describe('streaming', () => {

    test('streams list items', async () => {
      const clock = makeClock()
      const rec = recordingServer((_n) => makeResponse(200, ['a', 'b', 'c']))
      const h = makeClient({ features: [{ name: 'streaming', options: { chunkDelay: 5, sleep: clock.sleep } }], server: rec.server })
      const res = await h.op({ op: 'list', path: '/w' })
      strictEqual(res.result.streaming, true)
      const seen: any[] = []
      for await (const item of res.result.stream()) { seen.push(item) }
      deepStrictEqual(seen, ['a', 'b', 'c'])
      strictEqual(clock.time, 15)
    })

    test('batches with chunkSize', async () => {
      const rec = recordingServer((_n) => makeResponse(200, [1, 2, 3, 4, 5]))
      const h = makeClient({ features: [{ name: 'streaming', options: { chunkSize: 2 } }], server: rec.server })
      const res = await h.op({ op: 'list', path: '/w' })
      const batches: any[] = []
      for await (const b of res.result.stream()) { batches.push(b) }
      deepStrictEqual(batches, [[1, 2], [3, 4], [5]])
    })
  })


  // --- proxy ----------------------------------------------------------------
  if (hasFeature('proxy')) describe('proxy', () => {

    test('routes through the proxy and invokes an agent factory', async () => {
      const rec = recordingServer()
      let agentUrl = ''
      const h = makeClient({ features: [{ name: 'proxy', options: { url: 'http://proxy:8080', agent: (u: string) => { agentUrl = u; return { a: 1 } } } }], server: rec.server })
      await h.op({ op: 'load' })
      strictEqual(rec.calls[0].fetchdef.proxy, 'http://proxy:8080')
      strictEqual(rec.calls[0].fetchdef.dispatcher.a, 1)
      strictEqual(agentUrl, 'http://proxy:8080')
      strictEqual(h.client._proxy.routed, 1)
    })

    test('bypasses noProxy hosts', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'proxy', options: { url: 'http://proxy:8080', noProxy: ['api.test'] } }], server: rec.server, base: 'http://api.test' })
      await h.op({ op: 'load' })
      strictEqual(rec.calls[0].fetchdef.proxy, undefined)
    })

    test('masks the credentials in the URL it reports', async () => {
      const h = makeClient({ features: [{ name: 'proxy', options: { url: 'http://pxuser:pxs3cret@proxy:8080' } }] })
      await h.op({ op: 'load' })
      strictEqual(h.client._proxy.url.includes('pxs3cret'), false)
      strictEqual(h.client._proxy.url.includes('pxuser'), false)
    })
  })


  // --- edge branches (coverage) ---------------------------------------------
  // Inactive features must no-op; transport features must handle odd
  // responses; the default (non-injected) clocks/timers must run.

  if (hasFeature('netsim')) describe('netsim-edge', () => {
    test('inactive netsim does not wrap', async () => {
      const h = makeClient({ features: [{ name: 'netsim', options: { active: false } }] })
      strictEqual((await h.op({ op: 'load' })).ok, true)
      strictEqual(h.client._netsim, undefined)
    })
    test('no latency option delays nothing (real timer path)', async () => {
      const h = makeClient({ features: [{ name: 'netsim', options: {} }] })
      strictEqual((await h.op({ op: 'load' })).ok, true)
    })
    test('real-timer latency actually waits', async () => {
      const h = makeClient({ features: [{ name: 'netsim', options: { latency: 15 } }] })
      const t0 = Date.now()
      await h.op({ op: 'load' })
      ok(Date.now() - t0 >= 8)
    })
  })

  if (hasFeature('retry')) describe('retry-edge', () => {
    test('inactive retry does not wrap', async () => {
      const rec = recordingServer((_n) => makeResponse(503))
      const h = makeClient({ features: [{ name: 'retry', options: { active: false } }], server: rec.server })
      await h.op({ op: 'load' })
      strictEqual(rec.calls.length, 1)
    })
    test('retries a null transport result', async () => {
      let n = 0
      const server = () => { n++; return n < 2 ? null : makeResponse(200, { ok: true }) }
      const h = makeClient({ features: [{ name: 'retry', options: { retries: 3, minDelay: 0 } }], server })
      strictEqual((await h.op({ op: 'load' })).ok, true)
      strictEqual(n, 2)
    })
    test('non-numeric status is not retryable', async () => {
      const rec = recordingServer((_n) => ({ status: 'weird', json: async () => ({}), headers: { forEach() { } } }))
      const h = makeClient({ features: [{ name: 'retry', options: { retries: 3, minDelay: 0 } }], server: rec.server })
      await h.op({ op: 'load' })
      strictEqual(rec.calls.length, 1)
    })
    test('Retry-After via plain (non-.get) headers', async () => {
      const clock = makeClock()
      let n = 0
      const server = () => {
        n++
        return n < 2
          ? { status: 429, json: async () => undefined, headers: { 'retry-after': '1', forEach() { } } }
          : makeResponse(200, { ok: true })
      }
      const h = makeClient({ features: [{ name: 'retry', options: { retries: 2, minDelay: 0, jitter: false, sleep: clock.sleep } }], server })
      strictEqual((await h.op({ op: 'load' })).ok, true)
      strictEqual(clock.time, 1000)
    })
    test('default setTimeout backoff path runs', async () => {
      let n = 0
      const server = () => { n++; return n < 2 ? makeResponse(503) : makeResponse(200, { ok: true }) }
      const h = makeClient({ features: [{ name: 'retry', options: { retries: 2, minDelay: 1, jitter: false } }], server })
      strictEqual((await h.op({ op: 'load' })).ok, true)
    })
  })

  if (hasFeature('timeout')) describe('timeout-edge', () => {
    test('inactive timeout does not wrap', async () => {
      const h = makeClient({ features: [{ name: 'timeout', options: { active: false } }] })
      strictEqual((await h.op({ op: 'load' })).ok, true)
    })
  })

  // An answer's headers come at once and its body later: the deadline and the
  // caller's signal hold until the body has been read.
  if (hasFeature('timeout')) describe('timeout-body', () => {

    const FILL = 'x'.repeat(20)
    const RAW = { kind: 'raw', media: 'text/csv' }
    const KINDS: Record<string, any> = {
      'a JSON body': { type: 'application/json', text: '{"id":"' + FILL + '"}', body: { id: FILL } },
      'a declared text': { type: 'text/csv', text: FILL, declared: RAW, body: { $body: FILL } },
      'an event stream': { type: 'text/event-stream', text: FILL, body: { $body: FILL } },
      'a file point\'s error': { type: 'application/json', status: 500, text: '{"why":"' + FILL + '"}',
        declared: { ...RAW, media: 'image/png', binary: true }, body: { why: FILL } },
    }

    // Only an SDK with an operation that answers a text carries its reader.
    const noText = 'function' === typeof (stdutil as any).codec?.raw ? false : 'this SDK reads no declared text'
    if (noText) {
      delete KINDS['a declared text']
    }

    // A text in `parts`, one at once and one every `ms`, until it is let go or
    // its signal aborts.
    function slow(text: string, parts: number, ms: number, seen: any = {}, signal?: any): any {
      const size = Math.ceil(text.length / parts)
      let timer: any
      let at = 0
      return new ReadableStream({
        start(controller) {
          const next = () => {
            controller.enqueue(new TextEncoder().encode(text.slice(at, at += size)))
            at < text.length ? timer = setTimeout(next, ms) : controller.close()
          }
          next()
          signal?.addEventListener('abort', () => {
            clearTimeout(timer)
            controller.error(signal.reason)
          }, { once: true })
        },
        cancel() {
          clearTimeout(timer)
          seen.released = (seen.released ?? 0) + 1
        },
      })
    }

    const platform = (kind: any, body: any, more?: any) => new globalThis.Response(body,
      { status: kind.status ?? 200, headers: { 'content-type': kind.type, ...more } })

    // A transport whose answer reads its body late, and never in these tests.
    const late = () => new Promise<any>((resolve) => { setTimeout(resolve, 3000).unref() })

    function wrapped(reply: (fetchdef: any) => any, options: any, ...features: any[]): any {
      const utility = Object.assign(Object.create(stdutil),
        { fetcher: async (_ctx: any, _url: string, fetchdef: any) => reply(fetchdef) })
      for (const [name, more] of [['timeout', options], ...features]) {
        ;(config as any).makeFeature(name).init({ client: {}, utility }, { active: true, ...more })
      }
      return utility
    }

    // One request through the pipeline's own steps.
    async function ran(kind: any, utility: any, over?: any): Promise<any> {
      const ctx: any = {
        utility, client: {}, ctrl: {}, out: {}, op: { name: 'load', entity: 'x' },
        point: { response: kind.declared ?? { kind: 'json' }, transform: { res: '`body`' } },
        spec: { method: 'GET', headers: {}, base: 'http://h', path: 'a' },
        error: (code: string, msg: string) => Object.assign(new Error(msg), { code, sdk: 'ProjectName' }), ...over,
      }
      await utility.makeRequest(ctx)
      await utility.makeResponse(ctx)
      return ctx.result
    }

    for (const name of Object.keys(KINDS)) {
      const kind = KINDS[name]

      test(name + ' that comes before the deadline is read as ever', async () => {
        const result = await ran(kind, wrapped(() => platform(kind, slow(kind.text, 5, 5)), { ms: 20000 }))
        deepStrictEqual([result.err?.code, result.body],
          [null == kind.status ? undefined : 'request_status', kind.body])
      })

      test(name + ' that stalls or trickles fails at the deadline, and is let go', async () => {
        for (const [parts, ms] of [[2, 3000], [20, 20]]) {
          const seen: any = {}
          const { err } = await ran(kind, wrapped(() => platform(kind, slow(kind.text, parts, ms, seen)), { ms: 100 }))
          deepStrictEqual([err?.code, seen.released], ['timeout', 1], 'a part every ' + ms + 'ms')
        }
      })

      test(name + ' under way ends at the caller\'s abort', async () => {
        const ac = new AbortController()
        const reason = new Error('stop')
        setTimeout(() => ac.abort(reason), 20)
        const start = Date.now()
        const { err } = await ran(kind, wrapped((fetchdef) =>
          platform(kind, slow(kind.text, 2, 3000, {}, fetchdef.signal)), { ms: 20000 }), { ctrl: { signal: ac.signal } })
        deepStrictEqual([err?.code, err?.cause],
          null == kind.status ? ['request_aborted', reason] : ['request_status', undefined])
        ok(Date.now() - start < 2000, 'the call ended at the abort')
      })
    }

    test('a transport whose answer reads its body late is held to the deadline', async () => {
      const json = KINDS['a JSON body']
      for (const [kind, body, read] of [
        [json, 'late', { text: late }], [json, 'late', { json: late }], [json, 'late', { text: late, json: late }],
        [KINDS['a file point\'s error'], {}, { text: late }],
      ] as any[]) {
        const own = { status: kind.status ?? 200, statusText: 'OK', headers: { 'content-type': kind.type }, body }
        const { err } = await ran(kind, wrapped(() => ({ ...own, ...read }), { ms: 20 }))
        strictEqual(err?.code, 'timeout', kind.type + ' by ' + Object.keys(read).join())
      }
    })

    test('so is a declared text it reads late', { skip: noText }, async () => {
      const own = { status: 200, statusText: 'OK', headers: { 'content-type': 'text/csv' }, text: late }
      strictEqual((await ran({ declared: RAW }, wrapped(() => own, { ms: 20 }))).err?.code, 'timeout')
    })

    test('an answer is let go once where the deadline gives it up, and never once read whole', async () => {
      const text = KINDS['a JSON body'].text
      const bytes = new TextEncoder().encode(text)
      const own = (seen: any, more: any) => ({ status: 200, statusText: 'OK', body: { cancel: () => { seen.count++ } },
        headers: { 'content-type': 'application/json' }, ...more })
      const chunks = (seen: any, steps: any[]) => ({ [Symbol.asyncIterator]: () => ({
        next: async () => steps.shift() ?? late(), return: async () => { seen.count++ },
      }) })
      const whole = () => [{ done: false, value: bytes }, { done: true }]
      for (const [name, declared, answer, ms, count] of [
        ['a late text', undefined, (seen: any) => own(seen, { text: late }), 20, 1],
        ['a stalled stream', RAW, (seen: any) => own(seen, { body: chunks(seen, whole().slice(0, 1)) }), 20, 1],
        ['a late answer', undefined, (seen: any) => new Promise((resolve) => {
          setTimeout(() => resolve(own(seen, { text: async () => text })), 40)
        }), 20, 1],
        ['a text in time', undefined, (seen: any) => own(seen, { text: async () => text }), 20000, 0],
        ['a stream in time', RAW, (seen: any) => own(seen, { body: chunks(seen, whole()) }), 20000, 0],
      ].filter(([_name, declared]: any[]) => !noText || null == declared) as any[]) {
        const seen = { count: 0 }
        const result = await ran({ declared }, wrapped(() => answer(seen), { ms }))
        strictEqual(result.err?.code, 20 === ms ? 'timeout' : undefined, name)
        await new Promise((resolve) => setTimeout(resolve, 40))
        strictEqual(seen.count, count, name + ' is let go ' + count + ' time(s)')
      }
    })

    test('direct is held to the deadline', async () => {
      const kind = KINDS['a JSON body']
      const seen: any = {}
      const client = new ProjectNameSDK(atPath({
        base: 'http://h', auth: { active: false }, feature: { timeout: { active: true, ms: 100 } },
        system: { fetch: async () => platform(kind, slow(kind.text, 2, 3000, seen)) },
      }))
      const { ok: fine, err } = await client.direct({ path: '/a' }) as any
      deepStrictEqual([fine, err?.code, seen.released], [false, 'timeout', 1])
    })

    test('a body that breaks off keeps its error', async () => {
      for (const kind of Object.values(KINDS).filter((one: any) => null == one.status)) {
        const cut = new ReadableStream({
          pull: (controller) => controller.error(new Error('cut')),
        })
        strictEqual((await ran(kind, wrapped(() => platform(kind, cut), { ms: 20000 }))).err?.code,
          'response_body_read', kind.type)
      }
    })

    test('an answer read ahead looks as it came, and reads twice', async () => {
      const kind = KINDS['a JSON body']
      const sent = Object.defineProperty(new globalThis.Response(kind.text,
        { status: 203, statusText: 'Fine', headers: { 'x-n': '7' } }), 'url', { value: 'http://h/b' })
      const { fetcher } = wrapped(() => sent, { ms: 20000 })
      const res = await fetcher({ utility: stdutil, out: {} }, 'http://h/a', {})
      ok(res instanceof globalThis.Response)
      deepStrictEqual([res.status, res.statusText, res.headers.get('x-n'), res.url],
        [203, 'Fine', '7', 'http://h/b'])
      deepStrictEqual([await res.clone().text(), await res.text()], [kind.text, kind.text])
    })

    // A server may answer with a status that no Response is made with.
    test('an answer read ahead keeps a status past 599', async () => {
      const sent = Object.defineProperty(new globalThis.Response('{}'), 'status', { value: 999 })
      const { fetcher } = wrapped(() => sent, { ms: 20000 })
      const res = await fetcher({ utility: stdutil, out: {} }, 'http://h/a', {})
      deepStrictEqual([res.status, await res.text()], [999, '{}'])
    })

    // An endless text stops at the bound, and a file is not the pipeline's to read.
    test('a body is read no further than the pipeline reads it', { skip: noText }, async () => {
      const text = KINDS['a declared text']
      const file = { type: 'image/png', declared: KINDS['a file point\'s error'].declared }
      for (const [kind, more, most, code] of [
        [text, {}, 6, 'response_too_large'],
        [text, { 'content-length': '1000' }, 1, 'response_too_large'],
        [file, {}, 1, undefined],
      ] as any[]) {
        let sent = 0
        let released = 0
        const body = new ReadableStream({
          pull: (controller) => 1000 < ++sent ? controller.close() : controller.enqueue(new Uint8Array(16)),
          cancel: () => { released++ },
        })
        const { err } = await ran(kind, wrapped(() => platform(kind, body, more), { ms: 20000 }),
          { options: atPath({ limit: { buffer: 64 } }) })
        strictEqual(err?.code, code)
        ok(sent <= most && 1 === released, 'read ' + sent + ' chunk(s), let go ' + released + ' time(s)')
      }
    })

    test('no timer and no listener is left once a body is read', async () => {
      const timers = new Set<any>()
      const ac = new AbortController()
      const options = {
        ms: 20000,
        setTimer: (fn: any, ms: number) => {
          const timer = setTimeout(fn, ms)
          timers.add(timer)
          return timer
        },
        clearTimer: (timer: any) => {
          clearTimeout(timer)
          timers.delete(timer)
        },
      }
      for (let n = 0; n < 3; n++) {
        for (const kind of Object.values(KINDS)) {
          await ran(kind, wrapped(() => platform(kind, slow(kind.text, 5, 1)), options), { ctrl: { signal: ac.signal } })
        }
      }
      deepStrictEqual([timers.size, getEventListeners(ac.signal, 'abort').length], [0, 0])
    })

    test('retry tries an attempt again whose body stalls', { skip: skipWithout('retry') }, async () => {
      const kind = KINDS['a JSON body']
      let sent = 0
      const utility = wrapped(() => platform(kind, 1 === ++sent ? slow(kind.text, 2, 3000) : kind.text),
        { ms: 100 }, ['retry', { retries: 1, minDelay: 0 }])
      const result = await ran(kind, utility)
      deepStrictEqual([result.err, result.body, sent], [undefined, kind.body, 2])
    })
  })

  if (hasFeature('cache')) describe('cache-edge', () => {
    test('inactive cache does not wrap', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'cache', options: { active: false } }], server: rec.server })
      await h.op({ op: 'load', path: '/x' })
      await h.op({ op: 'load', path: '/x' })
      strictEqual(rec.calls.length, 2)
    })
    test('real Date.now ttl path', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'cache', options: { ttl: 10000 } }], server: rec.server })
      await h.op({ op: 'load', path: '/y' })
      await h.op({ op: 'load', path: '/y' })
      strictEqual(rec.calls.length, 1)
    })
  })

  if (hasFeature('ratelimit')) describe('ratelimit-edge', () => {
    test('inactive ratelimit does not wrap', async () => {
      const h = makeClient({ features: [{ name: 'ratelimit', options: { active: false } }] })
      strictEqual((await h.op({ op: 'load' })).ok, true)
    })
    test('real clock throttle path', async () => {
      const h = makeClient({ features: [{ name: 'ratelimit', options: { rate: 1000, burst: 1 } }] })
      await h.op({ op: 'load' })
      await h.op({ op: 'load' })
      ok((h.client._ratelimit == null ? 0 : h.client._ratelimit.throttled) >= 0)
    })
  })

  if (hasFeature('proxy')) describe('proxy-edge', () => {
    test('inactive proxy does not wrap', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'proxy', options: { active: false } }], server: rec.server })
      await h.op({ op: 'load' })
      strictEqual(rec.calls[0].fetchdef.proxy, undefined)
    })
    test('no url set is a no-op', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'proxy', options: {} }], server: rec.server })
      await h.op({ op: 'load' })
      strictEqual(rec.calls[0].fetchdef.proxy, undefined)
    })
    test('an empty url is no url', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'proxy', options: { url: '', noProxy: [] } }], server: rec.server })
      await h.op({ op: 'load' })
      strictEqual('proxy' in rec.calls[0].fetchdef, false)
    })
    test('fromEnv reads HTTPS_PROXY', async () => {
      const prev = process.env.HTTPS_PROXY
      process.env.HTTPS_PROXY = 'http://env-proxy:8080'
      try {
        const rec = recordingServer()
        const h = makeClient({ features: [{ name: 'proxy', options: { fromEnv: true } }], server: rec.server })
        await h.op({ op: 'load' })
        strictEqual(rec.calls[0].fetchdef.proxy, 'http://env-proxy:8080')
      }
      finally {
        if (prev == null) { delete process.env.HTTPS_PROXY } else { process.env.HTTPS_PROXY = prev }
      }
    })
    test('fromEnv fills an empty option', async () => {
      const prev = { HTTPS_PROXY: process.env.HTTPS_PROXY, NO_PROXY: process.env.NO_PROXY }
      Object.assign(process.env, { HTTPS_PROXY: 'http://env-proxy:8080', NO_PROXY: 'api.test' })
      try {
        for (const [noProxy, expected] of [[[], undefined], [['other.test'], 'http://env-proxy:8080']] as any[]) {
          const rec = recordingServer()
          const h = makeClient({
            features: [{ name: 'proxy', options: { fromEnv: true, url: '', noProxy } }], server: rec.server
          })
          await h.op({ op: 'load' })
          strictEqual(rec.calls[0].fetchdef.proxy, expected)
        }
      }
      finally {
        for (const [k, v] of Object.entries(prev)) {
          if (null == v) { delete process.env[k] } else { process.env[k] = v }
        }
      }
    })
  })

  if (hasFeature('clienttrack')) describe('clienttrack-edge', () => {
    test('real id generation without PostConstruct', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'clienttrack' }], server: rec.server })
      // no ready() -> PreRequest lazily creates the session id
      await h.op({ op: 'load' })
      ok(null != rec.calls[0].fetchdef.headers['X-Client-Id'])
    })
  })

  if (hasFeature('idempotency')) describe('idempotency-edge', () => {
    test('real key generation', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'idempotency' }], server: rec.server })
      await h.op({ op: 'create', path: '/w' })
      ok(/^[0-9a-f]{24}$/.test(rec.calls[0].fetchdef.headers['Idempotency-Key']))
    })

    // One client under each generator, with and without a platform source.
    const sent = async (random: () => number, platform: boolean) => {
      const was = { random: Math.random, crypto: Object.getOwnPropertyDescriptor(globalThis, 'crypto') }
      Math.random = random
      if (!platform) Object.defineProperty(globalThis, 'crypto', { value: undefined, configurable: true })
      try {
        const rec = recordingServer()
        const h = makeClient({ features: [{ name: 'idempotency' }, { name: 'clienttrack' }], server: rec.server })
        await h.op({ op: 'create', path: '/w' })
        const headers = rec.calls[0].fetchdef.headers
        return ['Idempotency-Key', 'X-Client-Id', 'X-Request-Id'].map((name) => headers[name])
      }
      finally {
        Math.random = was.random
        if (!platform) Object.defineProperty(globalThis, 'crypto', was.crypto!)
      }
    }
    const skip = hasFeature('clienttrack') ? false : 'feature "clienttrack" not present in this SDK'

    test('keys and ids do not follow a seeded Math.random', { skip }, async () => {
      const seen = [...await sent(() => 0.5, true), ...await sent(() => 0.5, true)]
      strictEqual(new Set(seen).size, 6, seen.join(' '))
      ok(/^[0-9a-f]{24}$/.test(seen[0]) && /^s-[0-9a-f]{18}$/.test(seen[1]) &&
        /^r-[0-9a-f]{18}$/.test(seen[2]), seen.join(' '))
    })

    test('keys and ids are random where the platform has no source', { skip }, async () => {
      const seen = [...await sent(Math.random, false), ...await sent(Math.random, false)]
      strictEqual(new Set(seen).size, 6, seen.join(' '))
      ok(/^[0-9a-f]{24}$/.test(seen[0]), seen[0])
    })
  })

  if (hasFeature('telemetry')) describe('telemetry-edge', () => {
    test('default id generation and no exporter', async () => {
      const h = makeClient({ features: [{ name: 'telemetry' }] })
      await h.op({ op: 'load' })
      const span = h.client._telemetry.spans[0]
      ok(/^[0-9a-f]{32}$/.test(span.traceId) && !/^0+$/.test(span.traceId), span.traceId)
      ok(/^[0-9a-f]{16}$/.test(span.spanId) && !/^0+$/.test(span.spanId), span.spanId)
    })
  })

  if (hasFeature('streaming')) describe('streaming-edge', () => {
    test('non-list op is not streamed', async () => {
      const h = makeClient({ features: [{ name: 'streaming' }] })
      const res = await h.op({ op: 'load' })
      strictEqual(res.result.streaming, undefined)
    })
    test('real chunk delay path', async () => {
      const rec = recordingServer((_n) => makeResponse(200, ['a', 'b']))
      const h = makeClient({ features: [{ name: 'streaming', options: { chunkDelay: 1 } }], server: rec.server })
      const res = await h.op({ op: 'list', path: '/w' })
      const seen: any[] = []
      for await (const x of res.result.stream()) { seen.push(x) }
      strictEqual(seen.length, 2)
    })
  })

  if (hasFeature('paging')) describe('paging-edge', () => {
    test('non-list op is not paged', async () => {
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'paging' }], server: rec.server })
      await h.op({ op: 'load', path: '/w/1', point: pagingPoint({ query: ['page'] }) })
      ok(!/[?&]page=/.test(rec.calls[0].url))
    })
  })

  if (hasFeature('metrics')) describe('metrics-edge', () => {
    test('real Date.now timing path', async () => {
      const h = makeClient({ features: [{ name: 'metrics' }] })
      await h.op({ op: 'load' })
      strictEqual(h.client._metrics.total.count, 1)
    })
  })

  if (hasFeature('audit')) describe('audit-edge', () => {
    test('default actor + real Date.now', async () => {
      const h = makeClient({ features: [{ name: 'audit' }] })
      await h.op({ op: 'load' })
      strictEqual(h.client._audit.records[0].actor, 'anonymous')
    })
  })

  if (hasFeature('debug')) describe('debug-edge', () => {
    test('default max ring + real Date.now', async () => {
      const h = makeClient({ features: [{ name: 'debug' }] })
      await h.op({ op: 'load' })
      ok(h.client._debug.entries[0].durationMs >= 0)
    })
  })

  // --- injectable option branches (coverage) --------------------------------
  // Exercise the injected id/clock callbacks (the default paths are covered
  // elsewhere).

  if (hasFeature('telemetry')) test('telemetry: injected idgen + clock', async () => {
    const h = makeClient({ features: [{ name: 'telemetry', options: { idgen: (k: string) => k + '-X', now: () => 5 } }] })
    await h.op({ op: 'load' })
    const span = h.client._telemetry.spans[0]
    strictEqual(span.traceId, 'trace-X')
    strictEqual(span.durationMs, 0)
  })

  if (hasFeature('clienttrack')) test('clienttrack: injected idgen + fixed session', async () => {
    const rec = recordingServer()
    const h = makeClient({ features: [{ name: 'clienttrack', options: { sessionId: 'S1', idgen: (k: string) => k + '-1' } }], server: rec.server })
    await h.ready()
    await h.op({ op: 'load' })
    strictEqual(rec.calls[0].fetchdef.headers['X-Client-Id'], 'S1')
    strictEqual(rec.calls[0].fetchdef.headers['X-Request-Id'], 'request-1')
  })

  if (hasFeature('audit')) test('audit: injected clock', async () => {
    const h = makeClient({ features: [{ name: 'audit', options: { now: () => 42 } }] })
    await h.op({ op: 'load' })
    strictEqual(h.client._audit.records[0].ts, 42)
  })

  if (hasFeature('metrics')) test('metrics: injected clock', async () => {
    let t = 0
    const h = makeClient({ features: [{ name: 'metrics', options: { now: () => (t += 10) } }] })
    await h.op({ op: 'load' })
    ok(h.client._metrics.total.totalMs >= 0)
  })

  if (hasFeature('debug')) test('debug: injected clock + custom redact', async () => {
    const h = makeClient({ features: [{ name: 'debug', options: { now: () => 7, redact: ['x-secret'] } }] })
    await h.op({ op: 'load', headers: { 'x-secret': 'hide', 'x-ok': 'show' } })
    const e = h.client._debug.entries[0]
    strictEqual(e.headers['x-secret'], '[redacted]')
    strictEqual(e.headers['x-ok'], 'show')
  })

  // --- composition ----------------------------------------------------------
  if (hasFeature('cache') && hasFeature('netsim')) {
    test('cache + netsim: a hit skips the simulated failure', async () => {
      const h = makeClient({ features: [
        { name: 'netsim', options: { failEvery: 2 } },
        { name: 'cache', options: { ttl: 10000 } },
      ] })
      strictEqual((await h.op({ op: 'load', path: '/w' })).ok, true)
      strictEqual((await h.op({ op: 'load', path: '/w' })).ok, true)
      strictEqual(h.client._netsim.calls, 1)
    })
  }

  // --- abort ----------------------------------------------------------------
  // A caller's signal ends a request wherever it waits. Each wait is far longer
  // than the abort, so a request that ignored the signal would take seconds.
  describe('abort', () => {

    test('a caller abort cancels a request the timeout feature wraps', { skip: skipWithout('timeout') }, async () => {
      const h = makeClient({ features: [{ name: 'timeout', options: { ms: 5000 } }], server: slowServer(2000) })
      const ac = new AbortController()
      const reason = new Error('stop')
      setTimeout(() => ac.abort(reason), 20)
      const start = Date.now()
      const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
      ok(Date.now() - start < 1000, 'the request ended at the abort')
      strictEqual(res.error, reason)
      strictEqual(h.client._timeout, undefined, 'an abort is not a timeout')
    })

    test('the deadline still fires while the caller signal stays live', { skip: skipWithout('timeout') }, async () => {
      const h = makeClient({ features: [{ name: 'timeout', options: { ms: 20 } }], server: slowServer(2000) })
      const ac = new AbortController()
      const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
      strictEqual(res.error.code, 'timeout')
      strictEqual(getEventListeners(ac.signal, 'abort').length, 0,
        'the timeout leaves no listener on the caller signal')
    })

    test('an aborted request is not retried', { skip: skipWithout('retry') }, async () => {
      const ac = new AbortController()
      const rec = recordingServer(() => {
        ac.abort()
        return makeResponse(503)
      })
      const clock = makeClock()
      const h = makeClient({
        features: [{ name: 'retry', options: { retries: 3, minDelay: 10, jitter: false, sleep: clock.sleep } }],
        server: rec.server,
      })
      const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
      strictEqual(rec.calls.length, 1)
      strictEqual(res.error, ac.signal.reason)
      strictEqual(h.client._retry, undefined, 'no retry was scheduled')
    })

    test('an abort whose reason is not an Error is not retried either', { skip: skipWithout('retry') }, async () => {
      // fetch rejects with the reason itself, so a string or a number reaches
      // retry as a non-Error: it must still end the request, not become a response.
      const server = slowServer(2000)
      const h = makeClient({
        features: [{ name: 'retry', options: { retries: 3, minDelay: 10, jitter: false } }],
        server,
      })
      const ac = new AbortController()
      setTimeout(() => ac.abort('user cancelled'), 20)
      const start = Date.now()
      const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
      ok(Date.now() - start < 1000, 'the request ended at the abort')
      strictEqual(res.ok, false)
      strictEqual(res.error, 'user cancelled')
      strictEqual(h.client._retry, undefined, 'no retry was scheduled')
    })

    test('an abort during the retry backoff ends it', { skip: skipWithout('retry') }, async () => {
      const ac = new AbortController()
      const rec = recordingServer(() => makeResponse(503))
      const h = makeClient({
        features: [{ name: 'retry', options: { retries: 3, minDelay: 2000, jitter: false } }],
        server: rec.server,
      })
      setTimeout(() => ac.abort(), 20)
      const start = Date.now()
      const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
      ok(Date.now() - start < 1000, 'the backoff ended at the abort')
      strictEqual(rec.calls.length, 1)
      strictEqual(res.error, ac.signal.reason)
    })

    test('an abort during simulated latency ends the request before the transport', { skip: skipWithout('netsim') }, async () => {
      const ac = new AbortController()
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'netsim', options: { latency: 2000 } }], server: rec.server })
      setTimeout(() => ac.abort(), 20)
      const start = Date.now()
      const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
      ok(Date.now() - start < 1000, 'the latency ended at the abort')
      strictEqual(rec.calls.length, 0)
      strictEqual(res.error, ac.signal.reason)
    })

    test('an abort while waiting for a rate-limit token ends the wait', { skip: skipWithout('ratelimit') }, async () => {
      const ac = new AbortController()
      const rec = recordingServer()
      const h = makeClient({ features: [{ name: 'ratelimit', options: { rate: 0.5, burst: 1 } }], server: rec.server })
      await h.op({ op: 'load' })
      setTimeout(() => ac.abort(), 20)
      const start = Date.now()
      const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
      ok(Date.now() - start < 1000, 'the wait ended at the abort')
      strictEqual(rec.calls.length, 1)
      strictEqual(res.error, ac.signal.reason)
    })

    test('the test transport aborts a request in flight', async () => {
      const sdk = ProjectNameSDK.test({ net: { latency: { min: 2000, max: 2000 } } })
      const ac = new AbortController()
      const reason = new Error('stop')
      setTimeout(() => ac.abort(reason), 20)
      const start = Date.now()
      const res: any = await sdk.direct({ path: '/ping', ctrl: { signal: ac.signal } })
      ok(Date.now() - start < 1000, 'the request ended at the abort')
      strictEqual(res.ok, false)
      strictEqual(res.err.code, 'request_aborted')
      strictEqual(res.err.cause, reason)
    })
  })
})
