import type { LinkSlot } from './BinarySupport'
import type { Got, Kind, World } from './CorpusSupport'

import { place } from '../../utility/index'
import { CONFIG, directOps, held, linkSlots, needs, PROBE, signature, stating } from './BinarySupport'
import { bytesOf, differs, filledIn, lacksOf, note, ORIGIN, recorded, runSections, runSteps } from './CorpusSupport'


// The shared cases of a file that goes by a link which an answer hands out, and of
// one sent in an upload session at such a link: calls on a slot's handle.

// A case runs on a slot of this SDK, with what the model is to say of its links.
type LinkWorld = World & {
  ref: LinkSlot, facts: any[], handle?: any,
  // How many links the API gave, and the URL of the last.
  links: number, url: string,
}


const SESSION_PLUGIN: Record<string, string> = {
  graph: 'session-graph', google: 'session-google', ietf: 'session-rufh', tus: 'session-tus',
}

const SLOTS = linkSlots(Object.keys(SESSION_PLUGIN))


// What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
// `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
// hands its link out, and `#ENDOP` for that of the one that completes a write.
function wordsOf(ref: LinkSlot, origin: Record<string, string>): Record<string, string> {
  const words: Record<string, string> = {}
  for (const [name, url] of Object.entries(origin)) {
    words[name.toUpperCase()] = url
    words[name.toUpperCase() + 'HOST'] = new URL(url).hostname
  }
  const key = (op: string, action: any) => ref.entity + '.' + op + (action ? ':' + action : '')
  const writes = ['create', 'update', 'patch'].includes(ref.op) ? ref.op : 'update'
  words.SLOTOP = key('read' === ref.way ? 'load' : writes, ref.slot)
  words.LINKOP = key(ref.op, ref.point.select?.$action)
  words.ENDOP = key(ref.complete?.op, ref.complete?.action)
  return words
}


// The point that a request calls: of the link, of a completion, or of the slot's own operation.
function pointOf({ entity, slot, way, point, complete }: LinkSlot, which = 'link'): any {
  const { op, action } = 'complete' === which ? complete : { op: directOps(entity, slot, way)[0], action: slot }
  return 'link' === which ? point : CONFIG.entity[entity].op[op].points
    .find((one: any) => (action ?? '') === (one.select?.$action ?? ''))
}


// What the API answers with a record: the case's own, and in it each part of a
// link where the model says that it stands, as the operation's answer holds it.
function reply(world: LinkWorld, { req, res }: any, got: Got): any {
  const { kase, ref } = world
  const { link, record: given, status } = res
  if (null == link && null == given) return res
  const point = pointOf(ref, req.op)
  const record: any = { ...needs(point).match, id: 'p1', ...given }
  const headers: any = {}
  if (null != link) {
    world.links += 1
    const parts: any = { url: kase.origin.far + '/files/take?sig=' + signature(world.links), ...link }
    world.url = URL.canParse(parts.url, got.url) ? new URL(parts.url, got.url).href : ''
    const put = (path: any, value: any) => {
      if ('string' !== typeof path || null == value) return
      path.startsWith('header:') ? headers[path.slice(7)] = value : place(record, path, value)
    }
    const { complete, ...fact } = world.facts[0]
    Object.keys(parts).forEach((name) => put(fact[name], parts[name]))
    Object.values(complete?.fields ?? {}).forEach((path) => put(path, link.part))
  }
  return { status, ...recorded(point, 'list' === ref.op && point === ref.point ? [record] : record, headers) }
}


function check(world: LinkWorld, want: any, got: Got): boolean {
  const wrong = (what: string) => note(world, 'wire', what)
  const { api } = world.kase.origin
  if ('api' === want.to && null == want.url && 'file' !== want.op) {
    const { method, parts } = pointOf(world.ref, want.op)
    const path = got.url.split('?')[0].slice(api.length + 1).split('/')
    if (!got.url.startsWith(api + '/') || path.length !== parts.length ||
      parts.some((part: string, i: number) => !part.startsWith('{') && part !== path[i])) {
      wrong('it goes to ' + got.url + ', not to ' + parts.join('/'))
    }
    differs(got.method, want.method ?? method, 'its method').forEach(wrong)
  }
  else {
    differs(got, { url: want.url ?? world.url, method: want.method }, 'it').forEach(wrong)
  }
  const bare = want.bare ?? 'api' !== want.to
  const body = want.body ?? (bare ? '' : '#ANY')
  if ('#ANY' !== body && !got.body.equals(bytesOf(world, body))) {
    wrong('its body of ' + got.body.length + ' byte(s) is not ' + JSON.stringify(body))
  }
  return bare
}


// In test mode a mock holds a record of the slot's entity, and a file in the slot.
function mocked(world: LinkWorld, { file, record, ...one }: any): any {
  const { ref } = world
  const at = (held: any) => ({ [ref.entity]: { p1: held } })
  return { ...one, entity: at({ ...needs(ref.point).match, ...record }),
    binary: null == file ? {} : at({ [ref.slot || '$body']: { type: file.type, data: bytesOf(world, file.body) } }) }
}


// The entity is one that names its record: that of a token, where there is one.
function begin(world: LinkWorld): void {
  const { ref, token } = world
  world.handle = undefined
  world.ent = world.client[ref.accessor]()
  if (null != token) {
    world.ent.match(token.match)
  }
  else if ('record' !== ref.kind) {
    world.ent.data(held(ref))
    world.ent.match(held(ref))
  }
}


// The handle that a step calls: a link of the caller's own, by default the last, or the
// slot by its link alone, but where the case is about one that an operation writes as well.
function handleOf(world: LinkWorld, step: any): any {
  const { kase, ref, facts, client, ent } = world
  if (null != step.own) {
    const { url = world.url, ...opts } = step.own
    world.url = url
    return client.binary.link(url, opts)
  }
  const { entity, slot, op, point, way } = ref
  const { session, direct } = kase.slot
  const link = { op, action: point.select?.$action ?? '', ...(null == session ? {} : { session: [session] }) }
  const def = { action: slot, link: Object.fromEntries(facts.map(({ dir }) => [dir, link])),
    ...(null == direct ? {} : { [way]: directOps(entity, slot, way)[0], max: direct }) }
  const made = '' === slot ? ent.binary() : ent.binary(slot)
  return new made.constructor(ent, { [slot]: def }, slot)
}


// The last token, or else the last link's URL, with what a step states: null takes one out.
function tokenOf({ token, url }: LinkWorld, given: any): any {
  return null == given || 'object' !== typeof given || Array.isArray(given) ? given :
    Object.fromEntries(Object.entries({ url, ...token, ...given }).filter(([, value]) => null != value))
}


async function call(world: LinkWorld, step: any, ctrl: any): Promise<any> {
  const { client, ref } = world
  const { source, opts } = step
  if ('abort' === step.do) {
    return client.binary.abort(tokenOf(world, step.token), ctrl)
  }
  if ('call' === step.do) {
    const answered = await world.ent[ref.op](needs(ref.point).data, ctrl)
    world.ent = Array.isArray(answered) ? answered[0] : answered
    return
  }
  const handle = world.handle = handleOf(world, step)
  if ('link' === step.do) {
    const link = await handle.link(ref.way, opts, ctrl)
    world.url = link?.url ?? world.url
    return link
  }
  if ('put' !== step.do) {
    return handle.bytes(opts, ctrl)
  }
  const given = 'string' === typeof source ? source : bytesOf(world, source ?? {})
  return handle.put(null == source?.type ? given : client.binary.bytes(given, { type: source.type }),
    undefined === step.token ? opts : { ...opts, resume: tokenOf(world, step.token) }, ctrl)
}


function outcome(world: LinkWorld, out: any, got: any, token: any): string[] {
  const wrong = [
    ...differs(got, out.link, 'the link'),
    ...differs(token, out.token, 'the token'),
    ...differs(world.handle?.info(), out.info, 'info'),
    ...differs(world.ent.data(), out.record, 'the record'),
  ]
  if (undefined !== out.bytes && !bytesOf(world, out.bytes).equals(Buffer.from(got ?? ''))) {
    wrong.push('the ' + got?.length + ' byte(s) read are not ' + JSON.stringify(out.bytes))
  }
  return wrong
}


const LINKS: Kind = { begin, mocked, call, token: ({ handle }) => handle?.token(), outcome, check, reply }


// The slot that a case runs on: the first of its kind, by default of one whose link can
// be asked for again, which no operation moves the bytes of. `apart` says whether its
// own operation has another key than the one that hands out its link.
function slotOf(want: any): LinkSlot | undefined {
  // A link's form takes the encoder that only an SDK with such a body has.
  const forms = 'function' === typeof PROBE._rootctx.utility.codec?.multipart
  return SLOTS.find((ref) => want.way === ref.way &&
    (null == want.kind ? 'record' !== ref.kind : want.kind === ref.kind) &&
    (null == want.method || want.method === ref.point.method) &&
    (null != want.direct) === (0 < directOps(ref.entity, ref.slot, ref.way).length) &&
    (true !== want.complete || null != ref.complete) && (true !== want.form || forms) &&
    (null == want.apart || want.apart === (wordsOf(ref, {}).SLOTOP !== wordsOf(ref, {}).LINKOP)))
}


function missing(kase: any): string | undefined {
  return lacksOf(kase, ['indirect', SESSION_PLUGIN[kase.slot.session] ?? 'indirect']) ??
    (null == slotOf(kase.slot) ? 'a slot like ' + JSON.stringify(kase.slot) : undefined)
}


async function runCase(raw: any): Promise<string[]> {
  const origin = { ...ORIGIN, ...raw.origin }
  const ref = slotOf(raw.slot)!
  const now = 1000 * Math.ceil(Date.now() / 1000)
  const words = wordsOf(ref, origin)
  const kase = { ...filledIn(raw, now, (word) => words[word]), origin }
  const facts = [kase.fact ?? {}].flat().map((fact: any) => ({
    url: 'link.href', slot: ref.slot, dir: ref.way, session: kase.slot.session,
    complete: true === kase.slot.complete ? ref.complete : undefined, ...fact,
  }))
  const world: LinkWorld = { kase, kind: LINKS, ref, facts, links: 0, url: '', wire: [], at: [0, 0], lines: [], found: [] }
  let found: string[] = []
  await stating(ref, facts, async () => { found = await runSteps(world) })
  return found
}


runSections('LinkCorpus', ['link', 'session'], missing, runCase)
