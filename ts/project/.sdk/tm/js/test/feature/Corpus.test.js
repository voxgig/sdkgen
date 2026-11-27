
// Feature behaviour, driven by the SHARED corpus.
//
// This is the route PrimaryUtility.test.ts already takes for the utilities:
// language-neutral cases in .sdk/test/test.json, executed against the REAL
// generated SDK. Features here are ordinary classes in ordinary compiled
// source, unit-tested the ordinary way — no transpiled templates, and no
// miniature of the pipeline standing in for the pipeline (which is what
// harness.ts does, and why its assertions can only be as right as the
// miniature is). A feature is built through the generated config, wrapped
// into a client built by the generated constructor, and driven by a real
// entity operation. What is asserted is what ships.
//
// Everything in a case is data: features are activated by name, options are
// plain JSON, the transport is scripted by `res`, and the assertion is a
// subset of the client's own record. Turning `res` into a fetcher is the one
// piece each language writes for itself.
//
// The ts twin of this file is the reference; keep the two in step.

const { test, describe, before } = require('node:test')
const { ok, deepStrictEqual } = require('node:assert')

const { readFileSync } = require('node:fs')
const { join } = require('node:path')

const { SDK, TEST_JSON_FILE } = require('../utility/index')


// Features with a corpus section — read from the corpus itself, so a
// project-authored section (a custom feature added under
// .sdk/test/feature/) runs without editing this file. Read eagerly: the
// node test runner collects the per-feature tests at describe time,
// before any `before` hook fires. An SDK generated without a listed
// feature still skips, not fails.
const FEATURES = Object.keys((() => {
  try {
    return JSON.parse(readFileSync(
      join(__dirname, '..', TEST_JSON_FILE), 'utf8')).feature || {}
  }
  catch (e) { return {} }
})()).sort()


// One operation this SDK can actually perform is described by
// { key, accessor, entity, op }: `key` is '<entity>.<op>', how features
// attribute spend, and `accessor` is the client method returning the entity.


// A scripted transport built from a case's `res` list. Responses are consumed
// in order and the last one repeats, so a case that does not care how many
// attempts happen need only declare one.
function scriptedFetcher(res) {
  let n = -1
  return async function (_ctx, _url, _fetchdef) {
    n++
    const spec = res[n < res.length ? n : res.length - 1] || {}

    if (true === spec.throw) {
      throw new Error('scripted transport failure')
    }

    const headers = spec.headers || {}
    const status = null == spec.status ? 200 : spec.status

    return {
      status,
      statusText: status < 400 ? 'OK' : 'ERR',
      body: 'not-used',
      json: async () => (undefined === spec.body ? {} : spec.body),
      headers: {
        get(key) {
          const lower = String(key).toLowerCase()
          for (const k of Object.keys(headers)) {
            if (k.toLowerCase() === lower) { return headers[k] }
          }
          return undefined
        },
        forEach(cb) { Object.keys(headers).forEach((k) => cb(headers[k], k, this)) },
      },
    }
  }
}


function makeClient(kase) {
  // `test: { active: true }` is the OPTION, not the `test` FEATURE.
  //
  // It says "this client is not live", which is what makes a REQUIRED
  // OpenAPI server variable resolve to a deterministic `test-<name>`
  // rather than refuse to construct (see makeOptions). It installs no
  // transport, so the scripted fetcher below still stands — the FEATURE
  // is transport: 'base' and would shadow it, which is why this cannot
  // just turn the feature on.
  return new SDK({
    test: { active: true },
    feature: kase.feature,
    utility: { fetcher: scriptedFetcher(kase.res || [{ status: 200, body: {} }]) },
  })
}


// Every operation this SDK declares, in a stable order.
//
// The corpus cannot name an entity — it is shared by SDKs that have none in
// common — so the runner finds them here. The generated client exposes one
// capitalised, zero-argument accessor per entity, and the entity it returns
// carries the same `name` the config is keyed by; that pairing is what turns
// a config entry back into a callable method.
function candidates(client) {
  const entities = client._rootctx.config.entity || {}

  const accessor = {}
  for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(client))) {
    if (!/^[A-Z]/.test(m) || 'function' !== typeof client[m]) { continue }
    let inst
    try { inst = client[m]() }
    catch (e) { continue }
    if (null != inst && 'string' === typeof inst.name && null != entities[inst.name]) {
      accessor[inst.name] = m
    }
  }

  const out = []
  for (const entity of Object.keys(entities).sort()) {
    if (null == accessor[entity]) { continue }
    for (const op of Object.keys(entities[entity].op || {}).sort()) {
      out.push({ key: entity + '.' + op, accessor: accessor[entity], entity, op })
    }
  }
  // SAFE OPS FIRST — see the ts harness for the reasoning: the cache stores
  // only successful GETs, so an SDK whose first usable op is a `create`
  // (POST) can never satisfy "a hit served from cache costs nothing".
  const SAFE = { list: 0, load: 1 }
  return out.sort((a, b) =>
    ((SAFE[a.op] ?? 2) - (SAFE[b.op] ?? 2)) || a.key.localeCompare(b.key))
}


// Pick operations the corpus can drive, by DRIVING them: an op is usable when
// it completes against a plain 200 with no feature active. Declared ops are
// not all callable with no arguments (a required path parameter, a body), and
// a case that failed for that reason would look like a feature defect.
async function usableOps(want) {
  const picked = []
  for (const cand of candidates(makeClient({}))) {
    const client = makeClient({})
    try {
      await client[cand.accessor]()[cand.op]({}, {})
    }
    catch (e) { continue }
    picked.push(cand)
    if (want <= picked.length) { break }
  }
  return picked
}


// Replace #OP1/#OP2 throughout a case, keys included.
function resolve(node, tokens) {
  if ('string' === typeof node) {
    let s = node
    for (const t of Object.keys(tokens)) { s = s.split(t).join(tokens[t]) }
    return s
  }
  if (Array.isArray(node)) {
    return node.map((n) => resolve(n, tokens))
  }
  if (null != node && 'object' === typeof node) {
    const out = {}
    for (const k of Object.keys(node)) {
      out[resolve(k, tokens)] = resolve(node[k], tokens)
    }
    return out
  }
  return node
}


// Which #OPn tokens a case uses. A case wanting more operations than this SDK
// has is skipped rather than failed.
function tokensUsed(kase) {
  const m = JSON.stringify(kase).match(/#OP(\d+)/g) || []
  return m.reduce((max, t) => Math.max(max, Number(t.slice(3))), 0)
}


// The first feature a case composes that this SDK does not generate. Such a
// case is skipped rather than failed, as a section naming one is.
function missingFeature(probe, kase) {
  const named = Array.isArray(kase.feature) ? kase.feature.map((f) => f?.name) :
    Object.keys(kase.feature || {})
  return named.find((n) => 'string' === typeof n && !probe._rootctx.config.hasFeature(n))
}


// A binary slot the corpus can drive: the first read slot, by entity then
// slot name, whose entity can also write one. `#SLOT1` names it, and `#MEDIA`
// is the media type its read declares.
function slotFor(client) {
  const entities = client._rootctx.config.entity || {}
  const accessor = {}
  for (const op of candidates(client)) { accessor[op.entity] = op.accessor }
  const slotOf = (point) => null == point.select?.$action ? '' : String(point.select.$action)
  for (const entity of Object.keys(entities).sort()) {
    if (null == accessor[entity]) { continue }
    const ops = entities[entity].op || {}
    const points = (name) => (ops[name]?.points || [])
    const reads = points('load').filter((pt) => 'raw' === pt.response?.kind && true === pt.response.binary)
    const writes = ['update', 'patch', 'create'].flatMap(points)
      .filter((pt) => 'raw' === pt.body?.kind && true === pt.body.binary).map(slotOf)
    const read = reads.sort((a, b) => slotOf(a).localeCompare(slotOf(b)))
      .find((pt) => writes.includes(slotOf(pt)))
    if (null != read) {
      const params = {}
      for (const part of read.parts || []) {
        const m = /^\{(.+)\}$/.exec(String(part))
        if (null != m) { params[m[1]] = 'p1' }
      }
      return { accessor: accessor[entity], slot: slotOf(read), media: String(read.response.media), params }
    }
  }
  return undefined
}


// The text a case states as a string or as a repeat rule.
function caseText(body) {
  return 'string' === typeof body ? body :
    null != body?.repeat ? String(body.repeat).repeat(Number(body.times) || 0) : ''
}


// A scripted transport for byte bodies: each answer's body is the case's
// text as bytes, and every request is kept as it was sent.
function bytesFetcher(res, sent) {
  let n = -1
  return async function (_ctx, _url, fetchdef) {
    n++
    const headers = {}
    for (const k of Object.keys(fetchdef?.headers || {})) {
      headers[k.toLowerCase()] = String(fetchdef.headers[k])
    }
    const body = fetchdef?.body
    sent.push({ headers, body: null == body ? '' : 'string' === typeof body ? body :
      Buffer.from(body instanceof Uint8Array ? body : new Uint8Array(await new Response(body).arrayBuffer()))
        .toString('utf8') })
    const spec = res[n < res.length ? n : res.length - 1] || {}
    const answer = new Map(Object.entries(spec.headers || {})
      .map(([k, v]) => [k.toLowerCase(), String(v)]))
    const status = null == spec.status ? 200 : spec.status
    return {
      status,
      statusText: status < 400 ? 'OK' : 'ERR',
      body: new TextEncoder().encode(caseText(spec.body)),
      json: async () => JSON.parse(caseText(spec.body) || '{}'),
      headers: {
        get: (key) => answer.get(String(key).toLowerCase()),
        forEach(cb) { answer.forEach((v, k) => cb(v, k, this)) },
      },
    }
  }
}


// A feature.binary case: one handle call on #SLOT1, and what it resolved to,
// what it refused with, what the handle records, and what was sent.
async function runBinaryCase(kase, ref) {
  const sent = []
  const client = new SDK({
    ...(kase.options || {}),
    test: { active: true },
    feature: kase.feature,
    utility: { fetcher: bytesFetcher(kase.res || [{ status: 200, body: '' }], sent) },
  })
  const ent = client[ref.accessor]()
  ent.data(ref.params)
  ent.match(ref.params)
  const handle = '' === ref.slot ? ent.binary() : ent.binary(ref.slot)
  const call = kase.slot || {}

  let got = undefined
  let err = undefined
  try {
    got = 'put' === call.call ? await handle.put(call.source, call.opts, call.ctrl) :
      await handle.bytes(call.opts, call.ctrl)
  }
  catch (e) {
    err = e
  }

  const out = kase.out || {}
  if (null == out.err) {
    ok(undefined === err, `${kase.name}: failed unexpectedly: ${err?.code} ${err?.message}`)
  }
  else {
    ok(undefined !== err, `${kase.name}: was expected to fail, and did not`)
    const status = /^status:(\d+)$/.exec(out.err)
    if (null != status) {
      deepStrictEqual(err.status, Number(status[1]), `${kase.name}: wrong status`)
    }
    else {
      deepStrictEqual(err.code, out.err, `${kase.name}: wrong error code`)
    }
  }
  if (null != out.bytes) {
    deepStrictEqual(Buffer.from(got).toString('utf8'), caseText(out.bytes), `${kase.name}: bytes`)
  }
  if (null != out.info) {
    subset(handle.info(), out.info, `${kase.name}: info`)
  }
  if ('number' === typeof out.sent) {
    deepStrictEqual(sent.length, out.sent, `${kase.name}: requests sent`)
  }
  else if (null != out.sent) {
    ok(0 < sent.length, `${kase.name}: nothing was sent`)
    subset(sent[sent.length - 1], out.sent, `${kase.name}: sent`)
  }
}


// Assert that `actual` contains `expect`, recursively. Cases assert only the
// fields they are about, so a full deepStrictEqual would force every case to
// restate the whole record.
function subset(actual, expect, path) {
  if (null != expect && 'object' === typeof expect && !Array.isArray(expect)) {
    for (const k of Object.keys(expect)) {
      ok(null != actual, `${path}.${k}: nothing at ${path}`)
      subset(actual[k], expect[k], `${path}.${k}`)
    }
    return
  }
  deepStrictEqual(actual, expect, path)
}


describe('FeatureCorpus', () => {

  let corpus
  let ops = []
  let byKey = {}


  before(async () => {
    corpus = JSON.parse(readFileSync(join(__dirname, '..', TEST_JSON_FILE), 'utf8'))
    ops = await usableOps(2)
    byKey = {}
    for (const o of ops) { byKey[o.key] = o }
  })


  // A corpus with no `feature` section is a SKIP, not a failure.
  //
  // Each project carries its OWN materialised copy of .sdk/test/test.json, so
  // a project scaffolded before the section existed legitimately has no cases
  // to run - and a hard assertion here turned that into a red suite in every
  // SDK on the fleet, for a corpus the project had simply not re-pulled yet.
  //
  // The strict check belongs where the corpus is CONTROLLED, not where it is
  // consumed: sdkgen's own end-to-end lane generates against a corpus it
  // supplies and requires the cases to actually run, so a section that goes
  // missing there still fails loudly.
  test('the corpus carries a feature section', (t) => {
    if (null == corpus.feature) {
      return t.skip(
        'this project\'s test.json has no `feature` section - recompile the ' +
        'corpus (create-sdkgen .sdk/test/feature/) to run these cases')
    }
  })


  // With every operation needing an argument there is nothing to drive:
  // skip and say so, as the clean test does, rather than fail.
  test('this SDK has an operation the corpus can drive', (t) => {
    if (0 === ops.length) {
      return t.skip('no declared operation completes against a plain 200 with no arguments (each needs a path parameter or a body); nothing for the corpus to drive')
    }
    ok(0 < ops.length)
  })


  for (const name of FEATURES) {

    test(name, async (t) => {
      const section = corpus.feature?.[name]
      if (null == section) {
        return t.skip(`no corpus section for ${name}`)
      }

      const probe = makeClient({})
      if (!probe._rootctx.config.hasFeature(name)) {
        // The one line every runner prints for a section that names a
        // feature this SDK does not generate, so an inert section is
        // visible in the output rather than inferred from a green tick.
        t.diagnostic(`feature.${name}: inert (this SDK does not generate the feature)`)
        return t.skip(`this SDK was generated without the ${name} feature`)
      }

      const cases = section.basic?.set || []
      ok(0 < cases.length,
        `corpus section feature.${name} ran ZERO cases — a renamed section ` +
        `or an emptied fixture must fail loudly, not pass silently`)

      let ran = 0
      const failed = []
      if ('binary' === name) {
        const ref = slotFor(probe)
        if (null == ref) {
          t.diagnostic('feature.binary: this SDK has no binary slot to drive')
          return t.skip('this SDK has no binary slot the corpus can drive')
        }
        for (const raw of cases) {
          const kase = resolve(raw, { '#SLOT1': ref.slot, '#MEDIA': ref.media })
          ran++
          try {
            await runBinaryCase(kase, ref)
          }
          catch (err) {
            const msg = String(err?.message ?? err)
            failed.push(msg.startsWith(kase.name) ? msg : kase.name + ': ' + msg)
          }
        }
        t.diagnostic(`feature.binary: ran ${ran} of ${cases.length} case(s) against slot ` +
          JSON.stringify(ref.slot))
        ok(0 < ran, 'every feature.binary case was skipped')
        deepStrictEqual(failed, [], `feature.binary: ${failed.length} case(s) failed`)
        return
      }

      for (const raw of cases) {
        const need = tokensUsed(raw)
        if (ops.length < need) {
          t.diagnostic(`skip "${raw.name}": needs ${need} operations, this SDK offers ${ops.length}`)
          continue
        }

        const missing = missingFeature(probe, raw)
        if (null != missing) {
          t.diagnostic(`skip "${raw.name}": needs the ${missing} feature, ` +
            'which this SDK does not generate')
          continue
        }

        const tokens = {}
        for (let i = 0; i < need; i++) { tokens['#OP' + (i + 1)] = ops[i].key }

        const kase = resolve(raw, tokens)
        ran++

        // Every failing case is reported, not only the first.
        try {
          const client = makeClient(kase)

          for (const step of (kase.op || [])) {
            const ref = byKey[step.op]
            ok(null != ref, `${kase.name}: no operation ${step.op}`)
            let err = undefined
            try {
              await client[ref.accessor]()[ref.op](
                null == step.action ? {} : { $action: step.action }, step.ctrl || {})
            }
            catch (e) {
              err = e
            }
            if (null == step.err) {
              ok(undefined === err,
                `${kase.name}: ${step.op} failed unexpectedly: ${err?.message}`)
              continue
            }
            ok(undefined !== err, `${kase.name}: ${step.op} was expected to fail, and did not`)
            if ('string' === typeof step.err) {
              deepStrictEqual(err.code, step.err, `${kase.name}: wrong error code`)
            }
          }

          subset(client[`_${name}`], kase.out, `${kase.name}: _${name}`)
        }
        catch (err) {
          const msg = String(err?.message ?? err)
          failed.push(msg.startsWith(kase.name) ? msg : kase.name + ': ' + msg)
        }
      }

      // Say how many ran. A partial run is legitimate (an SDK with one
      // operation skips the cases needing two) but it should be visible
      // rather than inferred from a green tick - and it is the one line
      // sdkgen's end-to-end lane reads, in the same wording, from every
      // language's runner.
      t.diagnostic(`feature.${name}: ran ${ran} of ${cases.length} ` +
        `case(s) against ${ops.length} operation(s)`)
      ok(0 < ran, `every feature.${name} case was skipped`)
      deepStrictEqual(failed, [], `feature.${name}: ${failed.length} case(s) failed`)
    })
  }
})
