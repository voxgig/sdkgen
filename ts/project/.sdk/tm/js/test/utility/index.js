
const { SDK, config } = require('../..')

const TEST_JSON_FILE = '../SDKREL/.sdk/test/test.json'


// Whether a client of these options would sign: its scheme is one the hmac
// feature signs with.
function signs(opts = {}) {
  const scope = {}
  for (const key of ['auth', 'server', 'base']) {
    if (undefined !== opts[key]) scope[key] = opts[key]
  }
  const name = SDK.test({}, scope).options().auth?.scheme
  return 'hmac' === (config.schemes || []).find((s) => name === s.name)?.kind
}


// A test of where the credential goes needs a scheme that places one. Where a
// client of these options would sign, they are pinned to the first declared
// scheme placing a key where the primary does; undefined where there is none.
function keyed(opts = {}) {
  if (!signs(opts)) {
    return opts
  }
  const schemes = config.schemes || []
  const where = (auth) => auth?.in || 'header'
  const placing = schemes.find((s) =>
    'hmac' !== s.kind && where(s.auth) === where(config.options?.auth))
  return null == placing ? undefined :
    { ...opts, auth: { ...(opts.auth || {}), scheme: placing.name } }
}

const UNKEYED = 'a client of these options signs, and this SDK declares no scheme ' +
  'placing a credential where its primary does'


// A client that would sign is refused while the signer is off, so where this
// SDK carries the signer these options switch it on, as a caller would.
function signed(opts = {}) {
  if (null == config.feature?.hmac || !signs(opts)) {
    return opts
  }
  return { ...opts, feature: { ...(opts.feature || {}), hmac: { ...(opts.feature?.hmac || {}), active: true } } }
}


module.exports = {
  SDK,
  TEST_JSON_FILE,
  keyed,
  signed,
  UNKEYED,
}
