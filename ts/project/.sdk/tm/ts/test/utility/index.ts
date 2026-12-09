
import { SDK, config } from '../..'

const TEST_JSON_FILE = '../SDKREL/.sdk/test/test.json'


// Whether a client of these options would sign: its scheme is one the hmac
// feature signs with.
function signs(opts: any = {}): boolean {
  const scope: any = {}
  for (const key of ['auth', 'server', 'base']) {
    if (undefined !== opts[key]) scope[key] = opts[key]
  }
  const name = (SDK as any).test({}, scope).options().auth?.scheme
  return 'hmac' === ((config as any).schemes || []).find((s: any) => name === s.name)?.kind
}


// A test of where the credential goes needs a scheme that places one. Where a
// client of these options would sign, they are pinned to the first declared
// scheme placing a key where the primary does; undefined where there is none.
function keyed(opts: any = {}): any {
  if (!signs(opts)) {
    return opts
  }
  const schemes: any[] = (config as any).schemes || []
  const where = (auth: any) => auth?.in || 'header'
  const placing = schemes.find((s: any) =>
    'hmac' !== s.kind && where(s.auth) === where((config as any).options?.auth))
  return null == placing ? undefined :
    { ...opts, auth: { ...(opts.auth || {}), scheme: placing.name } }
}

const UNKEYED = 'a client of these options signs, and this SDK declares no scheme ' +
  'placing a credential where its primary does'


// A client that would sign is refused while the signer is off, so where this
// SDK carries the signer these options switch it on, as a caller would.
function signed(opts: any = {}): any {
  if (null == (config as any).feature?.hmac || !signs(opts)) {
    return opts
  }
  return { ...opts, feature: { ...(opts.feature || {}), hmac: { ...(opts.feature?.hmac || {}), active: true } } }
}


export {
  SDK,
  TEST_JSON_FILE,
  keyed,
  signed,
  UNKEYED,
}
