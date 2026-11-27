

import { test, describe, before } from 'node:test'
import { ok, deepStrictEqual } from 'node:assert'

import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { SDK, TEST_JSON_FILE } from '../utility/index'


const FEATURES = Object.keys((() => {
  try {
    return JSON.parse(readFileSync(
      join(__dirname, '..', TEST_JSON_FILE), 'utf8')).feature || {}
  }
  catch (e) { return {} }
})()).sort()


// One operation this SDK can actually perform.
type OpRef = {
  key: string        // '<entity>.<op>' — how features attribute it
  accessor: string   // the client method returning the entity
  entity: string
  op: string
}


// A scripted transport built from a case's `res` list. Responses are consumed
// in order and the last one repeats, so a case that does not care how many
// attempts happen need only declare one.
function scriptedFetcher(res: any[]) {
  let n = -1
  return async function (_ctx: any, _url: string, _fetchdef: any) {
    n++
    const spec = res[n < res.length ? n : res.length - 1] || {}

    if (true === spec.throw) {
      throw new Error('scripted transport failure')
    }

    const headers: Record<string, any> = spec.headers || {}
    const status = null == spec.status ? 200 : spec.status

    return {
      status,
      statusText: status < 400 ? 'OK' : 'ERR',
      body: 'not-used',
      json: async () => (undefined === spec.body ? {} : spec.body),
      headers: {
        get(key: string) {
          const lower = String(key).toLowerCase()
          for (const k of Object.keys(headers)) {
            if (k.toLowerCase() === lower) { return headers[k] }
          }
          return undefined
        },
        forEach(cb: any) { Object.keys(headers).forEach((k) => cb(headers[k], k, this)) },
      },
    }
  }
}


function makeClient(kase: any): any {
  return new (SDK as any)({
    test: { active: true },
    feature: kase.feature,
    utility: { fetcher: scriptedFetcher(kase.res || [{ status: 200, body: {} }]) },
  })
}


function candidates(client: any): OpRef[] {
  const entities: Record<string, any> = client._rootctx.config.entity || {}

  const accessor: Record<string, string> = {}
  for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(client))) {
    if (!/^[A-Z]/.test(m) || 'function' !== typeof client[m]) { continue }
    let inst: any
    try { inst = client[m]() }
    catch (e) { continue }
    if (null != inst && 'string' === typeof inst.name && null != entities[inst.name]) {
      accessor[inst.name] = m
    }
  }

  const out: OpRef[] = []
  for (const entity of Object.keys(entities).sort()) {
    if (null == accessor[entity]) { continue }
    for (const op of Object.keys(entities[entity].op || {}).sort()) {
      out.push({ key: entity + '.' + op, accessor: accessor[entity], entity, op })
    }
  }

  const SAFE: Record<string, number> = { list: 0, load: 1 }
  return out.sort((a, b) =>
    (SAFE[a.op] ?? 2) - (SAFE[b.op] ?? 2) || a.key.localeCompare(b.key))
}


// Pick operations the corpus can drive, by DRIVING them: an op is usable when
// it completes against a plain 200 with no feature active. Declared ops are
// not all callable with no arguments (a required path parameter, a body), and
// a case that failed for that reason would look like a feature defect.
async function usableOps(want: number): Promise<OpRef[]> {
  const picked: OpRef[] = []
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
function resolve(node: any, tokens: Record<string, string>): any {
  if ('string' === typeof node) {
    let s = node
    for (const t of Object.keys(tokens)) { s = s.split(t).join(tokens[t]) }
    return s
  }
  if (Array.isArray(node)) {
    return node.map((n) => resolve(n, tokens))
  }
  if (null != node && 'object' === typeof node) {
    const out: any = {}
    for (const k of Object.keys(node)) {
      out[resolve(k, tokens)] = resolve(node[k], tokens)
    }
    return out
  }
  return node
}


// Which #OPn tokens a case uses. A case wanting more operations than this SDK
// has is skipped rather than failed.
function tokensUsed(kase: any): number {
  const m = JSON.stringify(kase).match(/#OP(\d+)/g) || []
  return m.reduce((max, t) => Math.max(max, Number(t.slice(3))), 0)
}


// The first feature a case composes that this SDK does not generate. Such a
// case is skipped rather than failed, as a section naming one is.
function missingFeature(probe: any, kase: any): string | undefined {
  const named = Array.isArray(kase.feature) ? kase.feature.map((f: any) => f?.name) :
    Object.keys(kase.feature || {})
  return named.find((n: any) => 'string' === typeof n && !probe._rootctx.config.hasFeature(n))
}


// A binary slot the corpus can drive: the first read slot, by entity then
// slot name, whose entity can also write one. `#SLOT1` names it, and `#MEDIA`
// is the media type its read declares.
type SlotRef = {
  accessor: string
  slot: string
  media: string
  params: Record<string, string>
}


function slotFor(client: any): SlotRef | undefined {
  const entities: Record<string, any> = client._rootctx.config.entity || {}
  const accessor: Record<string, string> = {}
  for (const op of candidates(client)) { accessor[op.entity] = op.accessor }
  const slotOf = (point: any) => null == point.select?.$action ? '' : String(point.select.$action)
  for (const entity of Object.keys(entities).sort()) {
    if (null == accessor[entity]) { continue }
    const ops = entities[entity].op || {}
    const points = (name: string) => (ops[name]?.points || []) as any[]
    const reads = points('load').filter((pt) => 'raw' === pt.response?.kind && true === pt.response.binary)
    const writes = ['update', 'patch', 'create'].flatMap(points)
      .filter((pt) => 'raw' === pt.body?.kind && true === pt.body.binary).map(slotOf)
    const read = reads.sort((a, b) => slotOf(a).localeCompare(slotOf(b)))
      .find((pt) => writes.includes(slotOf(pt)))
    if (null != read) {
      const params: Record<string, string> = {}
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
function caseText(body: any): string {
  return 'string' === typeof body ? body :
    null != body?.repeat ? String(body.repeat).repeat(Number(body.times) || 0) : ''
}


// A scripted transport for byte bodies: each answer's body is the case's
// text as bytes, and every request is kept as it was sent.
function bytesFetcher(res: any[], sent: any[]) {
  let n = -1
  return async function (_ctx: any, _url: string, fetchdef: any) {
    n++
    const headers: Record<string, string> = {}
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
        get: (key: string) => answer.get(String(key).toLowerCase()),
        forEach(cb: any) { answer.forEach((v, k) => cb(v, k, this)) },
      },
    }
  }
}


// A feature.binary case: one handle call on #SLOT1, and what it resolved to,
// what it refused with, what the handle records, and what was sent.
async function runBinaryCase(kase: any, ref: SlotRef) {
  const sent: any[] = []
  const client = new (SDK as any)({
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

  let got: any = undefined
  let err: any = undefined
  try {
    got = 'put' === call.call ? await handle.put(call.source, call.opts, call.ctrl) :
      await handle.bytes(call.opts, call.ctrl)
  }
  catch (e: any) {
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
function subset(actual: any, expect: any, path: string) {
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

  let corpus: any
  let ops: OpRef[] = []
  let byKey: Record<string, OpRef> = {}


  before(async () => {
    corpus = JSON.parse(readFileSync(join(__dirname, '..', TEST_JSON_FILE), 'utf8'))
    ops = await usableOps(2)
    byKey = {}
    for (const o of ops) { byKey[o.key] = o }
  })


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

      const probe: any = makeClient({})
      if (!probe._rootctx.config.hasFeature(name)) {
        t.diagnostic(`feature.${name}: inert (this SDK does not generate the feature)`)
        return t.skip(`this SDK was generated without the ${name} feature`)
      }

      const cases: any[] = section.basic?.set || []
      ok(0 < cases.length,
        `corpus section feature.${name} ran ZERO cases — a renamed section ` +
        `or an emptied fixture must fail loudly, not pass silently`)

      let ran = 0
      const failed: string[] = []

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
          catch (err: any) {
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

        const tokens: Record<string, string> = {}
        for (let i = 0; i < need; i++) { tokens['#OP' + (i + 1)] = ops[i].key }

        const kase = resolve(raw, tokens)
        ran++

        // Every failing case is reported, not only the first.
        try {
          const client = makeClient(kase)

          for (const step of (kase.op || [])) {
            const ref = byKey[step.op]
            ok(null != ref, `${kase.name}: no operation ${step.op}`)
            let err: any = undefined
            try {
              await client[ref.accessor]()[ref.op](
                null == step.action ? {} : { $action: step.action }, step.ctrl || {})
            }
            catch (e: any) {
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
        catch (err: any) {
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
