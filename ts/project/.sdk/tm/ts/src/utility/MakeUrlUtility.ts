
import { Context } from '../types'
import { islist, ismap, items as itemsOf } from './StructUtility'


function makeUrl(ctx: Context): Error | string {
  const utility = ctx.utility
  const spec = ctx.spec
  const result = ctx.result

  const struct = utility.struct
  const escurl = struct.escurl
  const join = struct.join
  const items = struct.items


  if (null == spec) {
    return ctx.error('url_no_spec', 'Expected context spec property to be defined.')
  }

  if (null == result) {
    return ctx.error('url_no_result', 'Expected context result property to be defined.')
  }


  // join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
  const path = 'string' === typeof spec.path ? spec.path : ''
  const [route] = partUrl(path)
  let tail = path.slice(route.length)
  let url = spec.followed ? spec.base + '/' + route.replace(spec.base ? /^\// : /^\/+/, '') :
    join([spec.base, spec.prefix, route, spec.suffix], '/', true)

  const throughHandle = null != ctx.ctrl?.transfer
  let resmatch: Record<string, any> = throughHandle ? { ...ctx.match } : {}

  // Sent with the request, never recorded as the entity's match.
  const authquery: string[] = spec.authquery || []

  // A route's final / is kept, for Django; a host with no path takes /, or luasocket reads a query as the host.
  const orig = spec.followed ? undefined : ctx.point?.orig
  const slashed = ('string' === typeof orig && partUrl(orig)[0].endsWith('/')) || route.endsWith('/')
  if (slashed && !spec.suffix && !url.endsWith('/')) {
    url += '/'
  }
  const authority = url.indexOf('://')
  if (0 < authority && !/[/?#]/.test(url.slice(authority + 3))) {
    url += '/'
  }

  const params = spec.params

  for (let [key, val] of items(params)) {
    const sent = simpleItems(val)
    if (0 < sent.length) {
      // A whole . or .. is a dot segment, which moves the request to another route.
      const text = sent.map((item) => escurl(item)).join(',')
      if ('.' === text || '..' === text) {
        return ctx.error('url_param_invalid', 'URL path parameter ' + key + ' cannot be "' + text + '".')
      }
      url = url.replaceAll('{' + key + '}', text)
      tail = tail.replaceAll('{' + key + '}', text)
      resmatch[key] = val
    }
  }

  // A placeholder left in the route would send the request to the wrong route.
  // The base's own placeholders are server variables, resolved with the options.
  const base = ('string' === typeof spec.base ? spec.base : '').replace(/\/+$/, '')
  const unfilled = ((url.startsWith(base) ? url.slice(base.length) : url) + tail).match(/\{[^{}\/]+\}/g)
  if (null != unfilled) {
    return ctx.error('url_param_missing', 'URL path has no value for ' + unfilled.join(', ') + '.')
  }


  // Entity ops fill spec.query from their arguments (PrepareQueryUtility);
  // direct() callers pass it as fetchargs.query.
  const [, own, fragment] = partUrl(tail)
  url += own
  let qsep = '' === own ? '?' : /[?&]$/.test(own) ? '' : '&'
  for (let [key, val] of items(spec.query)) {
    if (null != val) {
      for (const pair of queryPairs(ctx, key, val)) {
        url += qsep + pair
        qsep = '&'
      }
      if (!throughHandle && !authquery.includes(key)) {
        resmatch[key] = val
      }
    }
  }

  result.resmatch = resmatch

  return url + fragment
}


// A URL's or a path's route, its query with the ?, and its fragment with the #.
function partUrl(url: string): string[] {
  return (/^([^?#]*)(\??[^#]*)(.*)$/s.exec(url) as string[]).slice(1)
}


const QUERY_DELIMITER: Record<string, string> = {
  spaceDelimited: '%20', pipeDelimited: '%7C', tabDelimited: '%09',
}


// Whether a path and a header take an object's own text: not a date's, nor a collection's.
function hasText(val: any): boolean {
  if (null == val || 'object' !== typeof val || 'function' !== typeof val.toString ||
    'function' === typeof val.toISOString) {
    return false
  }
  let owner = val
  while (null != owner && !Object.prototype.hasOwnProperty.call(owner, 'toString')) {
    owner = Object.getPrototypeOf(owner)
  }
  // Object's own ends the chain in any realm, and Array's is itself an array.
  return null != owner && null != Object.getPrototypeOf(owner) && !Array.isArray(owner) &&
    (ArrayBuffer.isView(val) || 'function' !== typeof val[Symbol.iterator] || 'function' !== typeof val.toJSON)
}


// The simple style of a path or a header: a list's items, or a map's names and values in turn.
function simpleItems(val: any): any[] {
  const given = (item: any) => null != item
  if (hasText(val)) {
    return [val]
  }
  return ismap(val) ? itemsOf(val).filter(([, item]: [string, any]) => given(item)).flat() :
    (islist(val) ? val : [val]).filter(given)
}


// A query value as its parameter's style and explode send it, where OpenAPI's
// default is form and exploded. An empty list or map sends nothing.
function queryPairs(ctx: Context, key: string, val: any): string[] {
  const struct = ctx.utility.struct
  const { escurl, items, islist, ismap } = struct
  if (!islist(val) && !ismap(val)) {
    return [escurl(key) + '=' + escurl(val)]
  }
  const args: any[] = struct.getpath(ctx.point, 'args.query') || []
  const arg = args.find((a: any) => key === a?.orig) ?? args.find((a: any) => key === a?.name)
  const style = 'string' === typeof arg?.style ? arg.style : 'form'
  const explode = 'boolean' === typeof arg?.explode ? arg.explode : 'form' === style
  const entries = items(val)
  if (ismap(val) && 'deepObject' === style) {
    return entries.map(([k, v]: [string, any]) => escurl(key + '[' + k + ']') + '=' + escurl(v))
  }
  if (explode) {
    return entries.map(([k, v]: [string, any]) => escurl(islist(val) ? key : k) + '=' + escurl(v))
  }
  const parts = entries.flatMap(([k, v]: [string, any]) => islist(val) ? [escurl(v)] : [escurl(k), escurl(v)])
  return 0 === parts.length ? [] : [escurl(key) + '=' + parts.join(QUERY_DELIMITER[style] ?? ',')]
}


export {
  hasText,
  makeUrl,
  partUrl,
  simpleItems,
}
