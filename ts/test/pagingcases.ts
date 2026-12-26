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


// A point as the generated config writes it.
function pagingPoint(c: any): any {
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
  pagingPoint,
}
