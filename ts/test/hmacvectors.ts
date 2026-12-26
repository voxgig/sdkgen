// The PayConex HMAC scheme as apidef records it and as the fact pass compiles
// it, with vectors computed independently by node:crypto.


const PAYCONEX_SECURITY = `
main: kit: info: security: {
  scheme: 'hmac', type: 'hmac'
  hmac: {
    header: 'authorization'
    value: 'Hmac id="{id}", nonce="{nonce}", timestamp="{timestamp}", response="{signature}"'
    sign: '{method} {path}\\n{nonce}\\n{timestamp}\\n\\n{bodyhash}'
    digest: 'sha256', key: 'utf8', output: 'hex'
    body: { digest: 'sha256', output: 'hex' }
    nonce: { bytes: 32, output: 'hex' }
    time: 'unix', path: 'path'
  }
  alternatives: [[ { scheme: 'basicAuth', type: 'http', in: 'header', name: 'Authorization', prefix: 'Basic' } ]]
}
`

const PAYCONEX_MODEL = PAYCONEX_SECURITY + `
main: kit: info: servers: [
  { url: 'https://api.payconex.net/', name: 'prod', scheme: 'hmac' }
  { url: 'https://api-cert.payconex.net', name: 'cert', scheme: 'basicAuth' }
]
`


// The same API in the apidef 9 shape: each scheme by name, and the sets.
const PAYCONEX_MODEL_9 = `
main: kit: info: scheme: {
  hmac: {
    type: 'hmac'
    hmac: {
      header: 'authorization'
      value: 'Hmac id="{id}", nonce="{nonce}", timestamp="{timestamp}", response="{signature}"'
      sign: '{method} {path}\\n{nonce}\\n{timestamp}\\n\\n{bodyhash}'
      digest: 'sha256', key: 'utf8', output: 'hex'
      body: { digest: 'sha256', output: 'hex' }
      nonce: { bytes: 32, output: 'hex' }
      time: 'unix', path: 'path'
    }
  }
  basicAuth: { type: 'http', http: 'basic', in: 'header', name: 'Authorization', prefix: 'Basic' }
}
main: kit: info: requirement: [ [ 'hmac' ], [ 'basicAuth' ] ]
main: kit: info: servers: [
  { url: 'https://api.payconex.net/', name: 'prod', scheme: 'hmac' }
  { url: 'https://api-cert.payconex.net', name: 'cert', scheme: 'basicAuth' }
]
`


// The key decoding is renamed so the clean registry never reads it as a credential.
const PAYCONEX_FORMAT = {
  header: 'authorization',
  value: ['Hmac id="', 'id', '", nonce="', 'nonce', '", timestamp="', 'timestamp',
    '", response="', 'signature', '"'],
  sign: ['', 'method', ' ', 'path', '\n', 'nonce', '\n', 'timestamp', '\n\n', 'bodyhash', ''],
  digest: 'sha256',
  decode: 'utf8',
  output: 'hex',
  body: { digest: 'sha256', output: 'hex' },
  nonce: { bytes: 32, output: 'hex' },
  time: 'unix',
  path: 'path',
}


const PAYCONEX_SCHEME = {
  name: 'hmac',
  kind: 'hmac',
  slot: { id: 'key.id', secret: 'key.secret' },
  credential: ['key.id', 'key.secret'],
  hmac: PAYCONEX_FORMAT,
}


// The vendor's published example request.
const PAYCONEX_GET = {
  apikey: 'api_0c169931aa624727a6d7202ab1e9d320',
  secret: '6bf6b48e1794489598bbef89aab69948',
  nonce: '42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67',
  now: 1664932648,
  base: 'https://api.payconex.net',
  path: '/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1',
  signature: '9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a',
  header: 'Hmac id="api_0c169931aa624727a6d7202ab1e9d320", ' +
    'nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", ' +
    'timestamp="1664932648", ' +
    'response="9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a"',
}


// The same request as a POST, its body hashed exactly as sent.
const PAYCONEX_POST = {
  body: '{"url":"https://example.test/hook","events":["payment.created"]}',
  bodyhash: 'ee9f42483c2814a0a080dc9b78e111e13dd59f185761f24ce80def534fd62dcf',
  signature: '71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882',
  header: 'Hmac id="api_0c169931aa624727a6d7202ab1e9d320", ' +
    'nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", ' +
    'timestamp="1664932648", ' +
    'response="71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882"',
}


// RFC 4231, test case 2.
const RFC4231_2 = {
  key: 'Jefe',
  data: 'what do ya want for nothing?',
  sha256: '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843',
  sha512: '164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99' +
    '4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737',
}


export {
  PAYCONEX_SECURITY,
  PAYCONEX_MODEL,
  PAYCONEX_MODEL_9,
  PAYCONEX_FORMAT,
  PAYCONEX_SCHEME,
  PAYCONEX_GET,
  PAYCONEX_POST,
  RFC4231_2,
}
