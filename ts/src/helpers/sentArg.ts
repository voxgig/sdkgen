const MARKED = ['header', 'cookie', 'query']

const values = (map: any): any[] => Object.values(map ?? {})
const within = (names: string[], others: string[]) => names.every((name) => others.includes(name))
const same = (names: string[], others: string[]) => within(names, others) && within(others, names)


// Marks each argument the client sends by itself: a header, cookie or query one
// that carries its credential, by any scheme the API declares, and one of the
// model's default headers.
function sentArgFacts(kit: any): void {
  const { auth, schemes } = kit.fact
  const place = (kind: string, name: any) =>
    kind + ':' + ('header' === kind ? String(name).toLowerCase() : name)

  const credential = new Set(auth.suppressed ? [] : [auth, ...schemes].map((s: any) =>
    null == s.hmac ? place(s.in, s.name) : place('header', s.hmac.header)))
  const defaults = new Set(Object.keys(kit.config?.headers ?? {})
    .map((name) => place('header', name)))

  const mark = (kind: string, arg: any) => {
    const at = place(kind, arg?.or ?? arg?.n)
    const sent = credential.has(at) ? 'credential' : defaults.has(at) ? 'default' : undefined
    if (null != arg && sent !== arg.fact?.sent) {
      arg.fact = { ...arg.fact, sent }
    }
  }

  // The arguments of a GraphQL operation are variables of its body.
  for (const op of values(kit.entity).flatMap((ent) => values(ent?.op))) {
    const points = values(op?.points).filter((pt) => null != pt && 'graphql' !== pt.k)
    points.forEach((pt) => MARKED.forEach((kind) =>
      values(pt.g?.[kind]).forEach((arg) => mark(kind, arg))))
    existFacts(points.filter((pt) => false !== pt.a))
  }
}


// A call leaves out what its client sends. A point asks for that only where it would
// else take the calls of another: one that asks for the same, or a later one for more.
function existFacts(points: any[]): void {
  const asked: string[][] = points.map((pt) => pt.q?.exist ?? [])
  let exist = points.map((pt, i) => {
    const sent = sentNames(pt)
    return asked[i].filter((name) => !sent.includes(name))
  })

  const takes = (i: number, j: number) => points[i].q?.$action === points[j].q?.$action &&
    (same(exist[i], exist[j]) ? !same(asked[i], asked[j]) :
      i < j && within(exist[i], exist[j]) && !within(asked[i], asked[j]))

  for (let settled = false; !settled;) {
    const next = exist.map((names, i) => points.some((_, j) => takes(i, j)) ? asked[i] : names)
    settled = next.every((names, i) => names === exist[i])
    exist = next
  }

  points.forEach((pt, i) => {
    const left = exist[i].length < asked[i].length ? exist[i] : undefined
    if (left !== pt.fact?.exist) {
      pt.fact = { ...pt.fact, exist: left }
    }
  })
}


// The names of which the client sends every argument.
function sentNames(pt: any): string[] {
  const args = values(pt.g).flatMap(values).filter((arg) => null != arg && false !== arg.a)
  const given = args.filter((arg) => null == arg.fact?.sent).map((arg) => arg.n)
  return args.map((arg) => arg.n).filter((name) => !given.includes(name))
}


function pointSelect(pt: any): any {
  const exist = pt?.fact?.exist
  return null == exist ? pt?.q : { ...pt.q, exist }
}


function isCredentialArg(arg: any): boolean {
  return 'credential' === arg?.fact?.sent
}


// The client's own credential is the caller's to give where it chooses the point.
function isCallerArg(pt: any, arg: any): boolean {
  return !isCredentialArg(arg) || true === pointSelect(pt)?.exist?.includes(arg.n)
}


export {
  isCallerArg,
  isCredentialArg,
  pointSelect,
  sentArgFacts,
}
