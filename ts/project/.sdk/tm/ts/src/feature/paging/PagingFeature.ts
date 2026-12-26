
import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { BaseFeature } from '../base/BaseFeature'
import { apiOrigin, originOf } from '../../utility/OriginUtility'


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

    const pageParam = this._options.pageParam || 'page'
    const limitParam = this._options.limitParam || 'limit'
    const cursorParam = this._options.cursorParam || 'cursor'

    const paging = (ctx.ctrl && ctx.ctrl.paging) || {}

    // GraphQL paginates through operation VARIABLES, not the query string.
    // This hook runs after makeSpec, so spec.body already holds the
    // { query, variables } envelope, and before makeFetchDef serialises it.
    const point: any = ctx.point
    if ('graphql' === (null == point ? undefined : point.kind)) {
      return this._graphqlPreRequest(ctx, paging)
    }

    if (null != paging.cursor) {
      this._place(ctx, cursorParam)[cursorParam] = paging.cursor
    }
    else if ('string' === typeof paging.next && !this._foreign(ctx, paging.next)) {
      ctx.out.paging = { origin: originOf(String(spec.base || '')) }
      this._follow(spec, paging.next)
    }
    else {
      // A record written back by PreResult holds the page just fetched as
      // `page` and the one to fetch as `nextPage`, so nextPage wins.
      this._fill(ctx, pageParam, null != paging.nextPage ? paging.nextPage :
        null != paging.page ? paging.page :
          this._byCursor(point, cursorParam, pageParam) ? undefined : (this._options.startPage || 1))
    }

    this._fill(ctx, limitParam, this._options.limit)
  }


  PreResult(this: any, ctx: any) {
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

    // Set when the response states hasMore outright, rather than leaving it
    // to be inferred from the presence of a cursor.
    let explicitMore = false

    const paging: any = {
      page: this._num(this._header(headers, 'x-page')),
      totalCount: this._num(this._header(headers, 'x-total-count')) ??
        this._num(this._mark(this._at(ctx, form.total))),
      nextPage: this._num(this._header(headers, 'x-next-page')),
      next: undefined,
      cursor: undefined,
      foreign: undefined,
      hasMore: false,
    }

    const link = this._header(headers, 'link')
    if (null != link) {
      const m = /<([^>]+)>\s*;\s*rel="?next"?/i.exec(link)
      if (m) {
        paging.next = m[1]
      }
    }

    // Relay connections carry the cursor in pageInfo, at the path the model
    // recorded for this op.
    const page = null == point ? undefined : (point.graphql || {}).page

    if (null != page && body && 'object' === typeof body) {
      const struct: any = ctx.utility.struct

      // `connpath` locates the connection object inside the response
      // envelope (data.<field>); the cursor/more paths are relative to it.
      const conn = null == page.connpath || '' === page.connpath ? body :
        (struct.getpath(body, page.connpath) || body)

      const cursor = struct.getpath(conn, page.cursor)
      const more = struct.getpath(conn, page.more)

      if (null != cursor) { paging.cursor = cursor }
      if ('boolean' === typeof more) {
        paging.hasMore = more
        explicitMore = true
      }
    }

    const next = this._mark(this._at(ctx, form.next))
    if (null != next) {
      if (this._isLink(next)) { paging.next = next }
      else { paging.cursor = next }
    }
    if (null != form.cursor) { paging.cursor = this._mark(this._at(ctx, form.cursor)) }
    const more = this._at(ctx, form.more)
    if ('boolean' === typeof more) {
      paging.hasMore = more
      explicitMore = true
    }

    if (body && 'object' === typeof body) {
      if (null == form.next && null != body.next) {
        if (this._isLink(body.next)) { paging.next = paging.next || body.next }
        else if (null == form.cursor) { paging.cursor = body.next }
      }
      if (null == form.cursor) {
        if (null != body.next_cursor) { paging.cursor = body.next_cursor }
        if (null != body.cursor) { paging.cursor = body.cursor }
        if (null != body.nextCursor) { paging.cursor = body.nextCursor }
      }
      if (null == paging.nextPage) {
        const np = null != body.nextPage ? body.nextPage : body.next_page
        if ('number' === typeof np || 'string' === typeof np) { paging.nextPage = np }
      }
      if (null == form.more && 'boolean' === typeof body.has_more) {
        paging.hasMore = body.has_more
        explicitMore = true
      }
      if (null == form.more && 'boolean' === typeof body.hasMore) {
        paging.hasMore = body.hasMore
        explicitMore = true
      }
    }

    // A link to an origin that is not the API's is recorded, never followed,
    // and ends the walk.
    if (null != paging.next) {
      paging.next = this._resolve(paging.next, ctx.spec?.url, ctx.out.paging?.origin)
    }
    if (null != paging.next && this._foreign(ctx, paging.next)) {
      paging.foreign = paging.next
      paging.next = undefined
    }

    // Cursor presence only INFERS another page. When the server stated the
    // answer outright — relay's `hasNextPage: false`, or a body `hasMore` —
    // that wins: a final page normally carries both an end cursor and
    // hasNextPage false, and inferring from the cursor there would send the
    // caller back for a page that does not exist, forever.
    if (!explicitMore) {
      paging.hasMore = paging.hasMore ||
        null != paging.next || null != paging.cursor || null != paging.nextPage
    }

    if (null != paging.foreign && null == paging.cursor && null == paging.nextPage) {
      paging.hasMore = false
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


  // What the answer holds at a path the model writes between backticks.
  _at(this: any, ctx: any, path: any): any {
    return 'string' !== typeof path ? undefined :
      ctx.utility.struct.getpath(ctx.result, path.replace(/`/g, ''))
  }


  // A cursor, a link or a count is text or a number. An empty text is none, as
  // a last page's cursor often is.
  _mark(this: any, val: any): any {
    return 'number' === typeof val || ('string' === typeof val && '' !== val) ? val : undefined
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
    return this._inBody(point, name) ||
      query.some((arg: any) => name === arg.name || name === arg.orig)
  }


  // A route that takes or answers a cursor and declares no page number starts
  // without one, since its server may refuse a parameter it does not declare.
  _byCursor(this: any, point: any, cursorParam: string, pageParam: string): boolean {
    return !this._declares(point, pageParam) &&
      (null != this._form(point).cursor || this._declares(point, cursorParam))
  }


  // Relay pagination: the cursor is the `after` variable (or whatever the
  // model recorded), and the page size the `first` variable.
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
  // unless the link names another of the API's.
  _follow(this: any, spec: any, next: string) {
    const link = /^(?:[a-z][a-z0-9+.-]*:\/\/[^/?#]*)?([^?#]*)(?:\?([^#]*))?/i.exec(next) as any
    const origin = /^[a-z][a-z0-9+.-]*:\/\/[^/?#]*/i.exec(String(spec.base || ''))
    const other = originOf(next)

    const query: Record<string, any> = {}
    for (const pair of (link[2] || '').split('&')) {
      if ('' === pair) { continue }
      const at = pair.indexOf('=')
      const key = at < 0 ? pair : pair.slice(0, at)
      const val = at < 0 ? '' : pair.slice(at + 1)
      query[this._unescape(key)] = this._unescape(val)
    }
    for (const key of (spec.authquery || [])) {
      query[key] = spec.query[key]
    }

    spec.base = '' !== other && other !== originOf(String(spec.base || '')) ? other :
      null == origin ? '' : origin[0]
    spec.prefix = ''
    spec.path = link[1]
    spec.suffix = ''
    spec.followed = true
    spec.query = query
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
    if (null == v) {
      return undefined
    }
    const n = Number(v)
    return isNaN(n) ? undefined : n
  }
}


export {
  PagingFeature
}
