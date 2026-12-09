
import { SDK, config } from '../..'

const TEST_JSON_FILE = '../SDKREL/.sdk/test/test.json'


// A test of where the credential goes needs a scheme that places one. Where a
// client of these options would sign, they are pinned to the first declared
// scheme placing a key where the primary does; undefined where there is none.
function keyed(opts: any = {}): any {
  const scope: any = {}
  for (const key of ['auth', 'server', 'base']) {
    if (undefined !== opts[key]) scope[key] = opts[key]
  }
  const schemes: any[] = (config as any).schemes || []
  const name = (SDK as any).test({}, scope).options().auth?.scheme
  if ('hmac' !== schemes.find((s: any) => name === s.name)?.kind) {
    return opts
  }
  const where = (auth: any) => auth?.in || 'header'
  const placing = schemes.find((s: any) =>
    'hmac' !== s.kind && where(s.auth) === where((config as any).options?.auth))
  return null == placing ? undefined :
    { ...opts, auth: { ...(opts.auth || {}), scheme: placing.name } }
}

const UNKEYED = 'a client of these options signs, and this SDK declares no scheme ' +
  'placing a credential where its primary does'


export {
  SDK,
  TEST_JSON_FILE,
  keyed,
  UNKEYED,
}
