
const { BaseFeature } = require('../base/BaseFeature')
const { paramValue } = require('../../utility/ParamUtility')


const S_NOT_FOUND = 'Not found'

// The `%04x%04x%04x%04x` every other target mints, so the id's shape does not
// depend on which language answered.
function mintId() {
  let out = ''
  for (let i = 0; i < 4; i++) {
    out += ((Math.random() * 0x10000) | 0).toString(16).padStart(4, '0')
  }
  return out
}



// The entity's declared identity field (`entity.id.field`), where it names
// one other than the `id` every record already carries.
function declaredIdField(config, getpath, entityName) {
  const field = getpath(config, ['entity', entityName, 'id', 'field'])
  return 'string' === typeof field && '' !== field && 'id' !== field ? field : null
}


// The record the mock keeps: the request data without `$body`, which only the
// wire carries.
function recordOf(reqdata) {
  const out = { ...(reqdata || {}) }
  delete out.$body
  return out
}


// The key a list response wraps each record under, where the response
// transform is `["`$EACH`", "body", { "`$MERGE`": "`.<key>`" }]`.
function itemEnvelopeKey(restf) {
  if (!Array.isArray(restf) || 3 !== restf.length ||
    '`$EACH`' !== restf[0] || 'body' !== restf[1]) {
    return null
  }
  const merge = restf[2]?.['`$MERGE`']
  const m = 'string' === typeof merge ? merge.match(/^`\.([^.`$]+)`$/) : null
  return null == m ? null : m[1]
}


class TestFeature extends BaseFeature {
  version = '0.0.1'
  name = 'test'
  active = true

  _client
  _options


  init(ctx, options) {
    this._client = ctx.client
    this._options = options

    const struct = ctx.utility.struct
    const walk = struct.walk
    const size = struct.size
    const setprop = struct.setprop

    const entity = this._options.entity

    this._client._mode = 'test'

    // Ensure entity ids are correct.
    walk(entity, (k, v, _parent, path) => {
      if (2 === size(path)) {
        setprop(v, 'id', k)
        const idField = declaredIdField(ctx.config, struct.getpath, String(path[0]))
        if (null != idField) {
          setprop(v, idField, k)
        }
      }
      return v
    })

    const self = this

    function testFetcher(ctx, _fullurl, _fetchdef) {
      const struct = ctx.utility.struct

      const getprop = struct.getprop
      const clone = struct.clone
      const merge = struct.merge
      const getelem = struct.getelem
      const select = struct.select
      const delprop = struct.delprop
      const getdef = struct.getdef

      // Shape the mock payload the way the real API would, so the op's
      // response transform recovers the entity from it. A point carrying
      // `transform.res: \`body.item\`` describes an API that answers
      // `{item: {...}}`; handing back the bare entity means the transform
      // unwraps a property that is not there and the caller gets undefined.
      // The mock has to agree with the model, or it only ever simulates APIs
      // whose responses happen to be unwrapped.
      function envelope(data) {
        const restf = getprop(getprop(ctx.point, 'transform', {}), 'res')
        const itemkey = itemEnvelopeKey(restf)
        if (null != itemkey && Array.isArray(data)) {
          return data.map((item) => ({ [itemkey]: item }))
        }
        if (null == data || 'string' !== typeof restf) {
          return data
        }
        // Rebuild whatever nesting the op's response transform unwraps, so
        // the mock agrees with the model. Multi-segment on purpose: GraphQL
        // ops unwrap `body.data.<field>` (and `body.data.<field>.<entity>`
        // for mutation payloads), not just a single envelope property.
        const m = restf.match(/^`body\.(.+)`$/)
        if (null == m) {
          return data
        }
        let out = data
        const segs = m[1].split('.')
        for (let i = segs.length - 1; 0 <= i; i--) {
          out = { [segs[i]]: out }
        }
        return out
      }

      function respond(status, data, res) {
        const payload = envelope(data)
        const out = merge([
          {
            status,
            statusText: 'OK',
            json: async () => payload,
            body: 'not-used',
          },
          getdef(res, {})
        ])

        const headers = getprop(out, 'headers', {})

        // JS specific iterator.
        out.headers = {
          forEach(callback) {
            Object.keys(headers).forEach((key) => {
              callback(headers[key], key, this)
            })
          }
        }

        return out
      }


      const op = ctx.op
      const entmap = getprop(entity, op.entity, {})

      if ('load' === op.name) {
        const args = self.buildArgs(ctx, op, ctx.reqmatch)
        const found = select(entmap, args)
        const ent = getelem(found, 0)
        if (null == ent) {
          return respond(404, undefined, { statusText: S_NOT_FOUND })
        }
        else {
          delprop(ent, '$KEY')
          const out = clone(ent)
          return respond(200, out)
        }
      }
      else if ('list' === op.name) {
        const args = self.buildArgs(ctx, op, ctx.reqmatch)
        const found = select(entmap, args)
        if (null == found) {
          return respond(404, undefined, { statusText: S_NOT_FOUND })
        }
        else {
          found.map((ent) => delprop(ent, '$KEY'))
          const out = clone(found)
          return respond(200, out)
        }
      }
      else if ('update' === op.name || 'patch' === op.name) {
        const args = self.buildArgs(ctx, op, recordOf(ctx.reqdata))
        const found = select(entmap, args)
        const ent = getelem(found, 0)
        if (null == ent) {
          // update miss: 404, never another record
          return respond(404, undefined, { statusText: S_NOT_FOUND })
        }
        else {
          merge([ent, recordOf(ctx.reqdata)])
          delprop(ent, '$KEY')
          const out = clone(ent)
          return respond(200, out)
        }
      }
      else if ('remove' === op.name) {
        const args = self.buildArgs(ctx, op, ctx.reqmatch)
        const found = select(entmap, args)
        const ent = getelem(found, 0)
        // Remove only the first matched entity. If nothing matches,
        // succeed as a no-op rather than erroring.
        if (null != ent) {
          delprop(entmap, getprop(ent, 'id'))
        }
        return respond(200)
      }
      else if ('create' === op.name) {
        const args = self.buildArgs(ctx, op, recordOf(ctx.reqdata))
        let id = paramValue(ctx, ctx.point, 'id')
        if (null == id) {
          id = mintId()
        }

        const ent = clone(recordOf(ctx.reqdata))
        setprop(ent, 'id', id)
        const idField = declaredIdField(ctx.config, struct.getpath, getprop(op, 'entity'))
        if (null != idField && null == getprop(ent, idField)) {
          setprop(ent, idField, id)
        }
        setprop(entmap, id, ent)
        delprop(ent, '$KEY')
        const out = clone(ent)
        return respond(200, out)
      }

      return respond(404, undefined, { statusText: 'Unknown operation' })
    }

    // Optional network behaviour simulation over the mock transport. Enable
    // per test via `SDK.test({ net: { latency, failTimes, ... } })`. When
    // `net` is absent the mock behaves exactly as before (no wrapping), so
    // existing generated tests are unaffected.
    const net = this._options.net
    ctx.utility.fetcher = (null == net) ? testFetcher : this.makeNetsim(net, testFetcher)
  }


  // Wrap a transport with simulated network conditions: latency (fixed or
  // {min,max}), a budget of first-N failures (`failTimes` -> `failStatus`),
  // first-N connection errors (`errorTimes`), or a hard `offline` outage.
  // Counter-driven, so simulations are deterministic across a test.
  makeNetsim(net, inner) {
    const self = this
    self._netcalls = 0

    function pickLatency() {
      const l = net.latency
      if (null == l) { return 0 }
      if ('number' === typeof l) { return l < 0 ? 0 : l }
      const min = l.min | 0
      const max = null == l.max ? min : l.max | 0
      return max <= min ? min : min + ((max - min) >> 1)
    }

    function sleep(ms, signal) {
      if (null == ms || 0 >= ms) { return Promise.resolve() }
      if ('function' === typeof net.sleep) { return self._untilAbort(Promise.resolve(net.sleep(ms)), signal) }
      let timer
      return self._untilAbort(new Promise((r) => { timer = setTimeout(r, ms) }), signal,
        () => clearTimeout(timer))
    }

    return async function netsimFetcher(ctx, url, fetchdef) {
      self._netcalls++
      const call = self._netcalls

      if (true === net.offline) {
        await sleep(pickLatency(), fetchdef?.signal)
        return ctx.error('netsim_offline', 'Simulated network offline (URL was: "' + url + '")')
      }
      if (call <= (net.errorTimes | 0)) {
        await sleep(pickLatency(), fetchdef?.signal)
        return ctx.error('netsim_conn', 'Simulated connection error (call ' + call + ')')
      }
      if (call <= (net.failTimes | 0)) {
        await sleep(pickLatency(), fetchdef?.signal)
        const status = null == net.failStatus ? 503 : net.failStatus
        return {
          status,
          statusText: 'Simulated Failure',
          body: 'not-used',
          json: async () => undefined,
          headers: { forEach(_cb) { }, get(_k) { return undefined } },
        }
      }
      await sleep(pickLatency(), fetchdef?.signal)
      return inner(ctx, url, fetchdef)
    }
  }


  buildArgs(ctx, op, args) {
    const struct = ctx.utility.struct

    const getprop = struct.getprop
    const keysof = struct.keysof
    const getpath = struct.getpath
    const getelem = struct.getelem
    const select = struct.select
    const transform = struct.transform
    const isempty = struct.isempty

    const opname = getprop(op, 'name')
    const points = getpath(ctx.config, [
      'entity', getprop(ctx.entity, 'name'), 'op', opname, 'points']) || []

    // Pick the entity's own endpoint, not a cross-reference from another
    // resource that also returns it — the same rule makePoint falls back to,
    // so the seed-data query is built from the endpoint the request will
    // actually be sent to: a terminal `{id}` marks a record route, and
    // failing that the shallower path wins.
    const isterm = (pt) => {
      const parts = pt.parts
      const last = 0 < parts.length ? parts[parts.length - 1] : ''
      return 'string' === typeof last && 0 === last.indexOf('{')
    }

    let point = getelem(points, 0)
    for (let i = 1; i < points.length; i++) {
      const cand = getelem(points, i)
      if (isterm(cand) !== isterm(point) ? isterm(cand) :
        cand.parts.length < point.parts.length) {
        point = cand
      }
    }

    // Path AND query: a path-only read misses a query-addressed record
    // (e.g. GET /result?trace_id=), which has no path param at all.
    const reqdParams = transform(
      select(getpath(point, ['args', 'params']), { reqd: true }),
      ['`$EACH`', '', '`$KEY.name`']
    )
    const reqdQuery = transform(
      select(getpath(point, ['args', 'query']), { reqd: true }),
      ['`$EACH`', '', '`$KEY.name`']
    )
    const reqd = [...(reqdParams || []), ...(reqdQuery || [])]

    const qand = []
    const q = { '`$AND`': qand }

    const idfrom = getpath(ctx.config, [
      'entity', getprop(ctx.entity, 'name'), 'id', 'from']) || {}

    const nest = (path, value) => {
      const keys = String(path).split('.')
      let out = value
      for (let i = keys.length - 1; 0 <= i; i--) {
        out = { [keys[i]]: out }
      }
      return out
    }

    const match = ctx.match || {}
    const data = ctx.data || {}
    const names = [...keysof(args)]

    // With no id in the call, the entity's held id (or composite parts) stands in.
    if (null == getprop(args, 'id')) {
      const parts = getpath(ctx.config, ['entity', getprop(ctx.entity, 'name'), 'id', 'parts']) ||
        ('list' === opname ? [] : ['id'])
      for (const part of parts) {
        const pname = String(part)
        if (!names.includes(pname) &&
          (null != getprop(match, pname) || null != getprop(data, pname))) {
          names.push(pname)
        }
      }
    }

    for (let k of names) {
      if ('id' === k || !isempty(select(reqd, k))) {
        const v = paramValue(ctx, ctx.point, k)
        const ka = getprop(op.alias, k)

        let qor = [{ [k]: v }]
        if (null != ka) {
          qor.push({ [ka]: v })
        }

        // An ALTERNATIVE, never a replacement: the parameter name still
        // matches a record that happens to carry it flat, so a seed written
        // either way is found. `$OR` is what makes that safe.
        const kf = getprop(idfrom, k)
        if (null != kf && k !== kf) {
          qor.push(nest(kf, v))
        }

        qor = { '`$OR`': qor }

        qand.push(qor)
      }
    }

    if (ctx.ctrl.explain) {
      ctx.ctrl.explain.test = { query: q }
    }

    return q
  }
}


module.exports = {
  TestFeature
}
