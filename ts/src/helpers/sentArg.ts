
const MARKED = ['header', 'cookie', 'query']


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

  const values = (map: any): any[] => Object.values(map ?? {})
  values(kit.entity).flatMap((ent) => values(ent?.op)).flatMap((op) => values(op?.points))
    .forEach((pt) => MARKED.forEach((kind) =>
      values(pt?.g?.[kind]).forEach((arg) => mark(kind, arg))))
}


function isCredentialArg(arg: any): boolean {
  return 'credential' === arg?.fact?.sent
}


export {
  isCredentialArg,
  sentArgFacts,
}
