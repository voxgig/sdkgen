// What the config says of a list's paging, the answer the list gets, the
// requests it sends and the record it leaves. Each port's feature suite holds
// these cases under these names.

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
    urls: ['/w?page=1'], paging: { totalCount: 240, hasMore: false } },
  { name: 'a total the header states', page: { total: 'body.meta.count' },
    headers: { 'x-total-count': '5' }, res: { meta: { count: 240 } },
    urls: ['/w?page=1'], paging: { totalCount: 5, hasMore: false } },
  { name: 'a relative next link at another path', page: { next: 'body.links.next' },
    options: { next: 'url' }, res: { links: { next: '?after=2' } },
    urls: ['/w?page=1', '/w?after=2'], paging: { next: '/w?after=2', hasMore: true } },
  { name: 'a route that takes a cursor', query: ['cursor'],
    res: {}, urls: ['/w'], paging: { hasMore: false } },
  { name: 'a route that takes a cursor and a page number', query: ['cursor', 'page'],
    res: {}, urls: ['/w?page=1'], paging: { hasMore: false } }
]


// A walk gets its answers in turn, and its record is that of the last one.
const PAGING_WALKS: any[] = [
  { name: 'a blank cursor',
    answers: [{ res: { next_cursor: 'c2' } }, { res: { next_cursor: ' ' } }],
    urls: ['/w?page=1', '/w?cursor=c2'],
    paging: { cursor: null, hasMore: false, unreachable: null } },
  { name: 'a blank header',
    answers: [{ res: {}, headers: { 'x-next-page': '2' } },
      { res: {}, headers: { 'x-next-page': '', 'x-total-count': '' } }],
    urls: ['/w?page=1', '/w?page=2'],
    paging: { nextPage: null, totalCount: null, hasMore: false } },
  { name: 'a cursor of 0', query: ['cursor'],
    answers: [{ res: { next_cursor: 7 } }, { res: { next_cursor: 0 } }],
    urls: ['/w', '/w?cursor=7'], paging: { cursor: null, hasMore: false } },
  { name: 'a next page of 0',
    answers: [{ res: {}, headers: { 'x-next-page': '2' } },
      { res: {}, headers: { 'x-next-page': '0' } }],
    urls: ['/w?page=1', '/w?page=2'], paging: { nextPage: null, hasMore: false } },
  { name: 'a next page of false',
    answers: [{ res: { next_page: 2 } }, { res: { next_page: false } }],
    urls: ['/w?page=1', '/w?page=2'], paging: { nextPage: null, hasMore: false } },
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
    urls: ['/w?page=1'],
    paging: { nextPage: null, hasMore: false, unreachable: true } },
  { name: 'a link to the page just asked for', options: { limit: 5 },
    answers: [{ res: { next: '/w?page=1' } }],
    urls: ['/w?limit=5&page=1'],
    paging: { next: '/w?page=1', hasMore: false, unreachable: true } },
  { name: 'the page number just asked for',
    answers: [{ res: { next_page: 2 } }, { res: { next_page: 2 } }],
    urls: ['/w?page=1', '/w?page=2'],
    paging: { nextPage: 2, hasMore: false, unreachable: true } },
  { name: 'a cursor that comes back',
    answers: [{ res: { next_cursor: 'c2' } }, { res: { next_cursor: 'c2' } }],
    urls: ['/w?page=1', '/w?cursor=c2'],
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
    urls: ['/w?page=1'], paging: { cursor: null, hasMore: false } },
  { name: 'a link to another origin',
    answers: [{ res: { next: 'https://other.test/w?page=2' } }],
    urls: ['/w?page=1'],
    paging: { next: null, foreign: 'https://other.test/w?page=2',
      hasMore: false, unreachable: true } },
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
  const page: Record<string, string> = {}
  for (const part of Object.keys(c.page || {})) { page[part] = '`' + c.page[part] + '`' }
  return {
    kind: 'http',
    method: c.fields ? 'POST' : 'GET',
    args: { query: (c.query || []).map((name: string) => ({ name, orig: name, kind: 'query' })) },
    fields: c.fields,
    transform: { res: '`body.items`', page: c.page ? page : undefined },
  }
}


export {
  PAGING_CASES,
  PAGING_WALKS,
  pagingPoint,
}
