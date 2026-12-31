
import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { BaseFeature } from '../base/BaseFeature'
import { apiOrigin, originOf } from '../../utility/OriginUtility'
import { sentForm } from '../../utility/PlainUtility'


// What the next page can be asked for with, best first.
const PARTS = ['cursor', 'next', 'nextPage']


// The places of a next page in a body. A body with one of them, even an empty
// one, says there whether a page follows, and its counts are not read.
const PLACES = ['next', 'cursor', 'nextCursor', 'next_cursor', 'nextPage', 'next_page', 'hasMore', 'has_more']

const PAGES = ['totalPages', 'total_pages', 'pageCount', 'page_count', 'lastPage', 'last_page',
  'numPages', 'num_pages', 'pages']

const SIZES = ['pageSize', 'page_size', 'perPage', 'per_page', 'itemsPerPage', 'items_per_page', 'limit']


class PagingFeature extends BaseFeature {
  version = '0.0.1'
  name = 'paging'
  active = true

  _client?: ProjectNameSDK
  _options: any = {}


  init(ctx: Context, options: FeatureOptions): void | Promise<any> {
    this._client = ctx.client
    this._options = options || {}
    this.active = (options as any).active
  }


  PreRequest(this: any, ctx: any) {
    if (!this.active || !this._isList(ctx)) {
      return
    }
    const spec = ctx.spec
    if (null == spec) {
      return
    }
    if (null == spec.query) {
      spec.query = {}
    }

    const paging = (ctx.ctrl && ctx.ctrl.paging) || {}

    // GraphQL pages through the variables, which spec.body already holds.
    const point: any = ctx.point
    if ('graphql' === (null == point ? undefined : point.kind)) {
      return this._graphqlPreRequest(ctx, paging)
    }

    const linked = 'string' === typeof paging.next && !this._foreign(ctx, paging.next)
    const part = this._order(point).find((part: string) => 'next' === part ? linked : null != paging[part])

    if ('cursor' === part) {
      const name = this._name(point, part)
      this._place(ctx, name)[name] = paging.cursor
    }
    else if ('next' === part) {
      ctx.out.paging = { origin: originOf(String(spec.base || '')) }
      this._follow(spec, paging.next)
    }
    else {
      // A record written back by PreResult holds the page just fetched as
      // `page` and the one to fetch as `nextPage`, so nextPage wins.
      const pageParam = this._name(point, 'nextPage')
      this._fill(ctx, pageParam, paging.nextPage ?? paging.page ?? this._first(point))
    }

    this._fill(ctx, this._name(point, 'limit'), this._options.limit)
  }


  PreResult(this: any, ctx: any) {
    this._read(ctx, false)
  }


  // Only now are the records of a page unwrapped. One without any ends a scroll.
  PreDone(this: any, ctx: any) {
    const result = ctx.result
    if (null != result?.paging && Array.isArray(result.resdata) && 0 === result.resdata.length) {
      this._read(ctx, true)
    }
  }


  _read(this: any, ctx: any, empty: boolean) {
    if (!this.active || !this._isList(ctx)) {
      return
    }
    const result = ctx.result
    if (null == result) {
      return
    }

    const headers = result.headers || {}
    const body = result.body
    const point: any = ctx.point

    // A part of a page the model finds in the answer is read at its path alone.
    const form = this._form(point)

    // Whether another page follows, where the answer states it.
    let explicitMore: boolean | undefined
    const flag = (val: any) => { if ('boolean' === typeof val) { explicitMore = val } }

    const paging: any = {
      page: this._num(this._header(headers, 'x-page')),
      totalCount: this._num(this._header(headers, 'x-total-count')) ??
        this._num(this._mark(this._at(ctx, form.total))),
      nextPage: this._next(this._num(this._header(headers, 'x-next-page'))),
      next: undefined,
      cursor: undefined,
      foreign: undefined,
      hasMore: false,
    }

    const link = this._header(headers, 'link')
    if (null != link) {
      const m = /<([^>]+)>\s*;\s*rel="?next"?/i.exec(link)
      if (m) {
        paging.next = this._mark(m[1])
      }
    }

    const page = null == point ? undefined : (point.graphql || {}).page

    if (null != page && body && 'object' === typeof body) {
      const struct: any = ctx.utility.struct

      // The other paths start at the connection, which `connpath` finds.
      const conn = null == page.connpath || '' === page.connpath ? body :
        (struct.getpath(body, page.connpath) || body)

      paging.cursor = this._mark(struct.getpath(conn, page.cursor))
      flag(struct.getpath(conn, page.more))
    }

    // A `next` is a link, the number of a page, a cursor, or whether one follows.
    const held = null == form.next ? body?.next : this._at(ctx, form.next)
    const next = this._cursor(ctx, held)
    const href = this._link(held)
    if (null != href) { paging.next = null == form.next ? paging.next ?? href : href }
    else if (this._byNumber(point, next)) { paging.nextPage = paging.nextPage ?? Number(next) }
    else { paging.cursor = next ?? paging.cursor }
    if (null != form.cursor) { paging.cursor = this._cursor(ctx, this._at(ctx, form.cursor)) }
    flag(null == form.more ? held : this._at(ctx, form.more))

    if (body && 'object' === typeof body) {
      if (null == form.cursor) {
        // Beside a next cursor, even an empty one, `cursor` names the page at hand.
        const names = 'nextCursor' in body || 'next_cursor' in body ? ['nextCursor', 'next_cursor'] : ['cursor']
        paging.cursor = names.map((name) => this._cursor(ctx, body[name])).find((val) => null != val) ??
          paging.cursor
      }
      const onward = [body.nextPage, body.next_page]
      const page = onward.map((val) => this._next(val)).find((val) => null != val)
      const href = this._whole(page) ? undefined : onward.map((val) => this._link(val)).find((val) => null != val)
      if (null == href) { paging.nextPage = paging.nextPage ?? page }
      else if (null == form.next) { paging.next = paging.next ?? href }
      if (null == form.more) { [body.has_more, body.hasMore].forEach(flag) }
    }

    // A link to an origin that is not the API's is recorded, never followed.
    if (null != paging.next) {
      paging.next = this._resolve(paging.next, ctx.spec?.url, ctx.out.paging?.origin)
    }
    if (null != paging.next && this._foreign(ctx, paging.next)) {
      paging.foreign = paging.next
      paging.next = undefined
    }

    // An unchanged cursor is no next one where no record came with it, or where
    // the link that was followed held it.
    if ((empty || ctx.spec?.followed) && this._same(ctx, 'cursor', paging.cursor)) {
      paging.cursor = undefined
    }

    // What the server states wins over what a cursor implies: a last page
    // normally carries both an end cursor and `hasNextPage: false`.
    const given = [...PARTS, 'foreign'].some((part) => null != paging[part])
    if (explicitMore ?? (given || (!empty && this._counts(ctx, paging)))) {
      if (!given) { paging.nextPage = this._pageAfter(ctx) }
      this._advance(ctx, paging)
    }

    result.paging = paging

    if (null != ctx.ctrl) {
      ctx.ctrl.paging = paging
    }

    const client: any = this._client
    client._paging = { last: paging }
  }


  // Where the model says a list on this point puts the parts of a page.
  _form(this: any, point: any): any {
    return (point && point.transform && point.transform.page) || {}
  }


  // What the answer holds at a path the model writes between backticks. The last
  // name can hold dots, as `@odata.nextLink` does.
  _at(this: any, ctx: any, path: any): any {
    if ('string' !== typeof path) { return undefined }
    const { getprop } = ctx.utility.struct
    let held: any = ctx.result
    let rest = path.replace(/`/g, '')
    for (let at = rest.indexOf('.'); null == getprop(held, rest) && 0 <= at; at = rest.indexOf('.')) {
      held = getprop(held, rest.slice(0, at))
      rest = rest.slice(at + 1)
    }
    return getprop(held, rest)
  }


  // A last page often holds blank text where the others hold a cursor.
  _none(this: any, val: any): boolean {
    return null == val || ('string' === typeof val && '' === val.trim())
  }


  // A link, a page number or a count is text or a number.
  _mark(this: any, val: any): any {
    return ['number', 'string'].includes(typeof val) && !this._none(val) ? val : undefined
  }


  // What stands for a next page. A scan that is over holds 0 there.
  _next(this: any, val: any): any {
    const mark = this._mark(val)
    return [0, '0'].includes(mark) ? undefined : mark
  }


  _whole(this: any, val: any): boolean {
    return /^[0-9]+$/.test(String(this._mark(val)))
  }


  // Whether a `next` is the number of a page: the route takes one, and no cursor.
  _byNumber(this: any, point: any, next: any): boolean {
    const declares = (part: string) => this._declares(point, this._name(point, part))
    return this._whole(next) && 'cursor' !== this._options.next &&
      declares('nextPage') && !declares('cursor')
  }


  // The link a value holds. HAL writes one as an object.
  _link(this: any, val: any): string | undefined {
    if (null != val && 'object' === typeof val) {
      return [val.href, val.url, val.uri].find((text) => 'string' === typeof text && !this._none(text))
    }
    const next = this._next(val)
    return this._isLink(next) ? next : undefined
  }


  // Text or a number, and an object or a list too where the body carries it.
  _cursor(this: any, ctx: any, val: any): any {
    const { isnode, isempty } = ctx.utility.struct
    const held = isnode(val) && !isempty(val) && this._inBody(ctx.point, this._name(ctx.point, 'cursor'))
    return held ? val : this._next(val)
  }


  // The walk goes on with the first part that asks for something new, else with
  // the cursor of a scroll. A part that comes before it leaves the record.
  _advance(this: any, ctx: any, paging: any) {
    const point = ctx.point
    const order = this._order(point)
    const given = order.filter((part: string) => null != paging[part])
    const part = given.find((part: string) => !this._same(ctx, part, paging[part])) ??
      given.find((part: string) => 'cursor' === part && this._declares(point, this._name(point, part)))
    paging.hasMore = null != part
    if (null == part) {
      paging.unreachable = true
      return
    }
    for (const before of order.slice(0, order.indexOf(part))) { paging[before] = undefined }
  }


  // The parts a route can be asked with, best first. A link holds its own
  // request, and a server may ignore a name that its route does not declare.
  _order(this: any, point: any): string[] {
    const declares = (part: string) => this._declares(point, this._name(point, part))
    if ('graphql' === point?.kind) { return ['cursor'].filter(declares) }
    const loose = (part: string) => 'next' !== part && !declares(part)
    return [...PARTS.filter((part) => !loose(part)), ...PARTS.filter(loose)]
  }


  // What a route calls a part: an option's name for it, else the model's.
  _name(this: any, point: any, part: string): string {
    if ('cursor' === part && 'graphql' === point?.kind) { return this._options.afterVar || 'after' }
    const kind = 'nextPage' === part ? 'page' : part
    return this._options[kind + 'Param'] || (this._form(point).param || {})[kind] || kind
  }


  _start(this: any, point: any): number {
    return this._options.startPage ?? this._form(point).start ?? 1
  }


  // Whether a part holds what the request just answered was asked for with.
  _same(this: any, ctx: any, part: string, val: any): boolean {
    if ('next' === part && null != val) { return this._repeats(ctx, val) }
    const asked = this._asked(ctx, part)
    const text = (one: any) => ctx.utility.struct.stringify(sentForm(one))
    return null != asked && null != val && text(asked) === text(val)
  }


  _asked(this: any, ctx: any, part: string): any {
    const { spec, point } = ctx
    const name = this._name(point, part)
    if ('graphql' === point?.kind) { return spec?.body?.variables?.[name] }
    return (this._inBody(point, name) && 'object' === typeof spec?.body ? spec.body : spec?.query)?.[name]
  }


  _pageAfter(this: any, ctx: any): number | undefined {
    const point = ctx.point
    if ('graphql' === point?.kind || !this._declares(point, this._name(point, 'nextPage'))) { return undefined }
    const page = this._num(this._asked(ctx, 'nextPage'))
    return null == page ? undefined : page + 1
  }


  // Whether the counts in an answer, pages before size and total, leave one more.
  _counts(this: any, ctx: any, paging: any): boolean {
    const { headers, body } = ctx.result
    const form = this._form(ctx.point)
    const held: any = null != body && 'object' === typeof body ? body : {}
    const after = this._pageAfter(ctx)
    if (null == after || ['cursor', 'next', 'more'].some((part) => null != form[part]) ||
      PLACES.some((name) => name in held) ||
      ['link', 'x-next-page'].some((name) => null != this._header(headers || {}, name))) {
      return false
    }

    const count = (part: string, names: string[]) => {
      const vals = null == form[part] ? names.map((name) => held[name]) : [this._at(ctx, form[part])]
      const val = vals.find((val) => this._whole(val))
      return null == val ? undefined : Number(val)
    }
    const asked = after - this._start(ctx.point)
    const pages = count('pages', PAGES)
    const size = count('size', SIZES) ?? 0
    return null == pages ? 0 < size && asked * size < (paging.totalCount ?? 0) : asked < pages
  }


  // Whether following a link would send the request just answered once more. One
  // that names no origin is on the base's own.
  _repeats(this: any, ctx: any, link: string): boolean {
    const url = ctx.spec?.url
    if ('string' !== typeof url || '' === url) { return false }
    const limitParam = this._name(ctx.point, 'limit')
    const home = ctx.out.paging?.origin || originOf(url)
    const [sent, next] = [url, link].map((text) => {
      const { path, query } = this._split(text)
      if (null != this._options.limit && !query.some(([key]: string[]) => limitParam === key)) {
        query.push([limitParam, String(this._options.limit)])
      }
      const own = query.filter(([key]: string[]) => !(ctx.spec.authquery || []).includes(key))
      return JSON.stringify([originOf(text) || home, path.replace(/^\/+/, ''),
        ...own.map((pair: string[]) => pair.join('=')).sort()])
    })
    return sent === next
  }


  // A name travels in the body where the route's body declares it.
  _place(this: any, ctx: any, name: string): any {
    const spec = ctx.spec
    if (!this._inBody(ctx.point, name)) { return spec.query }
    if (null == spec.body) { spec.body = {} }
    return 'object' === typeof spec.body ? spec.body : spec.query
  }


  _fill(this: any, ctx: any, name: string, val: any) {
    const place = this._place(ctx, name)
    if (null != val && null == place[name]) { place[name] = val }
  }


  _inBody(this: any, point: any, name: string): boolean {
    return ((point && point.fields) || []).includes(name)
  }


  _declares(this: any, point: any, name: string): boolean {
    const query = (point && point.args && point.args.query) || []
    const vars = (point && point.graphql && point.graphql.vars) || []
    return this._inBody(point, name) || vars.some((v: any) => name === v.name) ||
      query.some((arg: any) => name === arg.name || name === arg.orig)
  }


  // The number that asks for the first page, where the route declares one or an
  // option does. Else none, as a server may refuse what it does not declare.
  _first(this: any, point: any): number | undefined {
    const { pageParam, startPage } = this._options
    const declares = (part: string) => this._declares(point, this._name(point, part))
    const cursor = null != this._form(point).cursor || declares('cursor')
    const set = null != pageParam || null != startPage
    return declares('nextPage') || (set && !cursor) ? this._start(point) : undefined
  }


  // Relay: the cursor is the `after` variable and the page size `first`.
  _graphqlPreRequest(this: any, ctx: any, paging: any) {
    const spec = ctx.spec
    const point = ctx.point

    const body = spec.body
    if (null == body || 'object' !== typeof body) {
      return
    }

    const vars = (body.variables = body.variables || {})

    const afterVar = this._options.afterVar || 'after'
    const firstVar = this._options.firstVar || 'first'

    const declared = new Set<string>()
    for (const v of ((point.graphql && point.graphql.vars) || [])) {
      declared.add(v.name)
    }

    if (null != paging.cursor && declared.has(afterVar)) {
      vars[afterVar] = paging.cursor
    }

    if (null != this._options.limit && null == vars[firstVar] &&
      declared.has(firstVar)) {
      vars[firstVar] = this._options.limit
    }
  }

  // Under the `next` option's default, a URL or an absolute path is a link and
  // anything else a cursor; `cursor` and `url` pin the reading.
  _isLink(this: any, next: any): boolean {
    if ('string' !== typeof next) { return false }
    const mode = this._options.next || 'auto'
    return 'url' === mode ||
      ('cursor' !== mode && ('' !== this._origin(next) || next.startsWith('/')))
  }


  _origin(this: any, text: any): string {
    const m = /^[a-z][a-z0-9+.-]*:\/\/[^/?#]*/i.exec('string' === typeof text ? text : '')
    return null == m ? '' : m[0].toLowerCase()
  }


  _foreign(this: any, ctx: any, link: any): boolean {
    return '' !== this._origin(link) && !apiOrigin(ctx, link)
  }


  // RFC 3986 reference resolution against the URL of the request that
  // returned the link. A link on the operation's own origin, which a followed
  // request passes as own, comes back as its path and query, any other whole;
  // an absolute link is left as the server wrote it.
  _resolve(this: any, link: string, url: any, own?: string): string {
    if ('string' !== typeof url || '' === url || /^[a-z][a-z0-9+.-]*:/i.test(link)) {
      return link
    }
    const bare = '' === this._origin(url)
    const holder = 'http://placeholder.invalid'
    try {
      const from = new URL(bare ? holder + (url.startsWith('/') ? '' : '/') + url : url)
      const out = new URL(link, from)
      return out.origin === (bare || !own ? from.origin : own) ? out.pathname + out.search : out.href
    }
    catch (_e) {
      return link
    }
  }


  // The request goes to the link's path and query, on its base's origin
  // unless the link names another of the API's. A name that the link repeats
  // holds a list.
  _follow(this: any, spec: any, next: string) {
    const link = this._split(next)
    const origin = /^[a-z][a-z0-9+.-]*:\/\/[^/?#]*/i.exec(String(spec.base || ''))
    const other = originOf(next)

    const query: Record<string, any> = {}
    for (const [key, val] of link.query) {
      const held = Object.prototype.hasOwnProperty.call(query, key) ? query[key] : undefined
      if (Array.isArray(held)) {
        held.push(val)
      }
      else {
        query[key] = undefined === held ? val : [held, val]
      }
    }
    for (const key of (spec.authquery || [])) {
      query[key] = spec.query[key]
    }

    spec.base = '' !== other && other !== originOf(String(spec.base || '')) ? other :
      null == origin ? '' : origin[0]
    spec.prefix = ''
    spec.path = link.path
    spec.suffix = ''
    spec.followed = true
    spec.query = query
  }


  // A URL's path as it is written, and the pairs of its query decoded.
  _split(this: any, url: string): { path: string, query: string[][] } {
    const m = /^(?:[a-z][a-z0-9+.-]*:\/\/[^/?#]*)?([^?#]*)(?:\?([^#]*))?/i.exec(url) as any
    const pairs = (m[2] || '').split('&').filter((pair: string) => '' !== pair)
    return {
      path: m[1],
      query: pairs.map((pair: string) => {
        const at = pair.indexOf('=')
        return (at < 0 ? [pair, ''] : [pair.slice(0, at), pair.slice(at + 1)])
          .map((text) => this._unescape(text))
      }),
    }
  }


  _unescape(this: any, text: string): string {
    try {
      return decodeURIComponent(text.replace(/\+/g, ' '))
    }
    catch (err) {
      return text
    }
  }


  _isList(this: any, ctx: any): boolean {
    const ops = this._options.ops || ['list']
    return ops.indexOf(ctx.op && ctx.op.name) >= 0
  }


  _header(this: any, headers: any, name: string): any {
    const lower = name.toLowerCase()
    for (const k of Object.keys(headers)) {
      if (k.toLowerCase() === lower) {
        return headers[k]
      }
    }
    return undefined
  }


  _num(this: any, v: any): number | undefined {
    if (this._none(v)) {
      return undefined
    }
    const n = Number(v)
    return isNaN(n) ? undefined : n
  }
}


export {
  PagingFeature
}
