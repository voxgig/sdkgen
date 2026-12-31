import { createHash } from 'node:crypto'


// How a file goes by a link that an API's answer hands out, and in an upload
// session at one: the sets `link` and `session` of the corpus's `binary` section.
// A generated SDK's `LinkCorpus` suite runs them, and says what each key means.


type Case = Record<string, any>
type Way = 'read' | 'write'

const WAYS: Way[] = ['read', 'write']

const SIZE = 70000

const ETAG = '"v1"'

const OCTETS = 'application/octet-stream'

// The URL of the nth link that a case hands out.
const at = (n: number): string => '#FAR/files/take?sig=#SIG' + n

const binary = (options: any = {}): any => ({ name: 'binary', active: true, ...options })

// The bytes of a case's file, as a runner makes them.
const contents = (size: number): Buffer => Buffer.from(Array.from({ length: size }, (_v, i) => (i * 7 + (i >> 8)) & 255))

const hashed = (name: string, as: 'hex' | 'base64'): string => createHash(name).update(contents(SIZE)).digest(as)


// The request for a link, answered with one whose parts are `link`.
const ask = (link: any = {}, req: any = {}): any => ({ req: { to: 'api', ...req }, res: { link } })

const without = (headers: any): any => Object.fromEntries(Object.entries(headers).filter(([, value]) => null != value))

// The file as storage answers it, or `size` bytes of it `from` an offset.
const file = (headers: any = {}): any => ({ body: {},
  headers: without({ 'content-type': OCTETS, 'content-length': String(SIZE), etag: ETAG, ...headers }) })

const part = (from: number, size: number, headers: any = {}): any => ({ status: 206, body: { from, size },
  headers: { 'content-type': OCTETS, 'content-length': String(size), etag: ETAG,
    'content-range': 'bytes ' + from + '-' + (from + size - 1) + '/' + SIZE, ...headers } })

const stored = (over: any = {}): any => ({ headers: { etag: ETAG }, ...over })

const refusal = (status: number, body = 'the far end says no'): any => ({ status, body })

const UNREADY = { status: 202, headers: { 'retry-after': '0' } }


// The request that moves the file at the last link, whose URL a case need not say.
const get = (res: any = file(), req: any = {}): any => ({ req: { to: 'far', method: 'GET', ...req }, res })

const send = (res: any = stored(), req: any = {}): any => ({ req: { to: 'far', method: 'PUT', body: {},
  ...req, headers: { 'content-type': OCTETS, ...req.headers } }, res })

const leg = (way: Way, res?: any, req?: any): any => 'read' === way ? get(res, req) : send(res, req)


const step = (way: Way, wire: any[], over: any = {}): any => 'read' === way ?
  { do: 'bytes', wire, out: { bytes: {} }, ...over } : { do: 'put', wire, ...over }

const failing = (way: Way, wire: any[], err: any, over: any = {}): any => step(way, wire, { out: { err }, ...over })

const kase = (way: Way, name: string, steps: any[], { slot, ...over }: any = {}): Case => ({
  name: 'read' === way ? name : 'write: ' + name,
  slot: { way, ...slot }, feature: [binary()], file: { size: SIZE }, steps, ...over,
})

const read = (name: string, steps: any[], over?: any): Case => kase('read', name, steps, over)

const write = (name: string, steps: any[], over?: any): Case => kase('write', name, steps, over)


// Every form in which a link states its end, and whether a link that a record
// holds serves with it: one near its end does not, nor one of an unknown age.
const ENDS: [string, any, boolean][] = [
  ['a time an hour away', { in: 3600 }, true],
  ['an hour away in seconds since 1970', { in: 3600, as: 'seconds' }, true],
  ['an hour away in milliseconds since 1970', { in: 3600, as: 'millis' }, true],
  ['an hour away without an offset, so in UTC', { in: 3600, as: 'local' }, true],
  ['an hour away at another offset', { in: 3600, as: 'offset' }, true],
  ['an hour away as HTTP writes a date', { in: 3600, as: 'http' }, true],
  ['half a minute away', { in: 30 }, false],
  ['half a minute away without an offset', { in: 30, as: 'local' }, false],
  ['past', { in: -3600 }, false],
  ['a number of seconds that it lasts', 3600, false],
  ['a time that no date holds', '1767139200000000000', false],
  ['a text that is no time', 'soon', false],
]

const UNTIL = { fact: { expires: 'link.until' } }


const PLAIN_READS: Case[] = [

  read('a file is read at the link that an operation answers, and nothing of the API goes with it', [
    step('read', [ask(), get(file({ 'content-disposition': 'attachment; filename="take.bin"' }))], {
      out: { bytes: {}, info: { status: 200, size: SIZE, type: OCTETS, etag: ETAG, name: 'take.bin' } },
    }),
  ]),

  read('the file is asked for as it is stored', [
    step('read', [ask(), get(file(), { headers: { 'accept-encoding': 'identity' } })]),
  ]),

  read('a range goes to the file, and to the API it does not', [
    step('read', [ask({}, { headers: { range: null } }), get(part(10, 5), { headers: { range: 'bytes=10-14' } })], {
      opts: { range: { start: 10, length: 5 } },
      out: { bytes: { from: 10, size: 5 }, info: { range: { start: 10, end: 14, total: SIZE }, size: SIZE } },
    }),
  ]),

  read('the last bytes of the file are asked for as such', [
    step('read', [ask(), get(part(SIZE - 9, 9), { headers: { range: 'bytes=-9' } })], {
      opts: { range: { last: 9 } }, out: { bytes: { from: SIZE - 9, size: 9 } },
    }),
  ]),

  read('a range that is answered with the whole file is refused', [
    failing('read', [ask(), get(file(), { headers: { range: 'bytes=10-14' } })], { code: 'binary_range_ignored' }, {
      opts: { range: { start: 10, length: 5 } },
    }),
  ]),

  read('a file shorter than its answer says is a failed transfer', [
    failing('read', [ask(), get({ ...file(), body: { size: 1000 } })], { code: 'binary_truncated' }),
  ]),

  read('an action is asked for its link at each call, and its answer is not the record', [
    step('read', [ask(), get()], { out: { bytes: {}, record: { link: null } } }),
    step('read', [ask(), get()]),
  ], { slot: { kind: 'action' } }),

  read('the answer of a load is the record of the entity, and its link serves the next call', [
    step('read', [ask(), get()], { out: { bytes: {}, record: { link: { href: at(1) } } } }),
    step('read', [get()]),
  ], { slot: { kind: 'load' } }),

  ...ENDS.map(([name, expires, serves]) =>
    read('the link of a record that ends ' + name + ' ' + (serves ? 'serves' : 'is asked for again'), [
      { do: 'call', wire: [ask({ expires })] },
      step('read', serves ? [get()] : [ask(), get()]),
    ], { slot: { kind: 'load' }, ...UNTIL })),

  read('an end that stood in a header went with its answer, so the link is asked for again', [
    { do: 'call', wire: [ask({ expires: { in: 3600 } })] },
    step('read', [ask({ expires: { in: 3600 } }), get()]),
  ], { slot: { kind: 'load' }, fact: { expires: 'header:x-until' } }),

  read('a file that is not ready at its link is asked for there again', [
    step('read', [ask(), get(UNREADY), get(UNREADY), get()], { out: { bytes: {}, info: { status: 200 } } }),
  ]),

  read('a link that is not ready is asked for again by a GET', [
    step('read', [{ req: { to: 'api', method: 'GET' }, res: UNREADY }, ask(), get()]),
  ], { slot: { kind: 'action', method: 'GET' } }),

  read('a link that is not ready is not asked for again by a POST', [
    failing('read', [{ req: { to: 'api', method: 'POST' }, res: UNREADY }], { code: 'binary_link_missing' }),
  ], { slot: { method: 'POST' } }),

  read('the waits of one call are fewer than its attempts', [
    failing('read', [ask(), get(UNREADY), get(UNREADY), get(UNREADY)], { code: 'binary_link_failed', status: 202 }),
  ], { feature: [binary({ attempts: 3 })] }),

  read('a wait for the link counts as one for its file does', [
    failing('read', [{ req: { to: 'api' }, res: UNREADY }, ask(), get(UNREADY), get(UNREADY)],
      { code: 'binary_link_failed', status: 202 }),
  ], { slot: { kind: 'action', method: 'GET' }, feature: [binary({ attempts: 3 })] }),

]


// The forms of a digest that verify a file, and what counts as none.
const DIGESTS: [string, any, boolean][] = [
  ['a SHA-256 as hexadecimal', hashed('sha256', 'hex'), true],
  ['a SHA-256 as hexadecimal in capitals', hashed('sha256', 'hex').toUpperCase(), true],
  ['a SHA-512 as hexadecimal', hashed('sha512', 'hex'), true],
  ['a SHA-256 as base64', hashed('sha256', 'base64'), true],
  ['a SHA-256 as base64 without its padding', hashed('sha256', 'base64').replace(/=+$/, ''), true],
  ['a SHA-512 as base64', hashed('sha512', 'base64'), true],
  ['a SHA-256 as a digest field', 'sha-256=:' + hashed('sha256', 'base64') + ':', true],
  ['a text that is no digest', 'nonsense', false],
  ['a digest that is a byte short', hashed('sha256', 'hex').slice(2), false],
  ['a digest field of another length than its name says', 'sha-512=:' + hashed('sha256', 'base64') + ':', false],
  ['no digest', null, false],
]

const WRONG = hashed('sha256', 'hex').replace(/^./, (c) => '0' === c ? '1' : '0')

const REQUIRED = { fact: { digest: 'link.sum' }, plugin: ['digest'], feature: [binary({ digest: { required: true } })] }


const HELD_READS: Case[] = [

  ...DIGESTS.map(([name, digest, verifies]) =>
    read('a link that states ' + name + ' ' + (verifies ? 'verifies the file' : 'fails where a digest is required'), [
      verifies ? step('read', [ask({ digest }), get()], { out: { bytes: {}, info: { digest: { verified: true } } } }) :
        failing('read', [ask({ digest }), get()], { code: 'binary_digest_required' }),
    ], REQUIRED)),

  read('a digest that is not the file\'s fails the read', [
    failing('read', [ask({ digest: WRONG }), get()], { code: 'binary_digest_mismatch' }),
  ], { fact: { digest: 'link.sum' }, plugin: ['digest'] }),

  read('a digest is one of the whole file, and says nothing of a range', [
    step('read', [ask({ digest: WRONG }), get(part(10, 5))].map((one, i) =>
      0 === i ? one : { ...one, req: { ...one.req, headers: { range: 'bytes=10-14' } } }), {
      opts: { range: { start: 10, length: 5 } }, out: { bytes: { from: 10, size: 5 }, info: { digest: null } },
    }),
  ], { fact: { digest: 'link.sum' }, plugin: ['digest'] }),

  ...[['of another type than the link declares', 'text/html'], ['without a type', null]].map(([name, type]) =>
    read('a file ' + name + ' is refused', [
      failing('read', [ask(), get(file({ 'content-type': type }))], { code: 'binary_type_unexpected' }),
    ], { fact: { media: 'audio/wav' } })),

  read('a file of a type that the link\'s pattern takes is read', [
    step('read', [ask(), get(file({ 'content-type': 'image/x-test' }))]),
  ], { fact: { media: 'image/*' } }),

  read('at an origin that the model declares a file is asked for by the type of its link', [
    step('read', [ask(), get(file({ 'content-type': 'audio/wav' }), { bare: false, headers: { accept: 'audio/wav' } })]),
  ], { fact: { media: 'audio/wav', origins: ['#FAR'] } }),

  read('at an origin that the model declares a file of no declared type is asked for as any', [
    step('read', [ask(), get(file(), { bare: false, headers: { accept: '*/*' } })]),
  ], { fact: { origins: ['#FAR'] } }),

  ...[['that says its size', file()], ['that does not', file({ 'content-length': null })]].map(([name, res]) =>
    read('a file over what a call may hold is refused, one ' + name, [
      failing('read', [ask(), get(res)], { code: 'binary_too_large' }),
    ], { options: { 'limit.buffer': 1000 } })),

  read('a redirect to another origin is followed over https, and is as bare there', [
    step('read', [ask(), get({ status: 302, headers: { location: '#OTHER/take' } }),
      get(file(), { to: 'other', url: '#OTHER/take' })]),
  ]),

  ...['text/html', null].map((type) =>
    read('where the link declares no type, a file with ' + (type ?? 'none') + ' is read', [
      step('read', [ask(), get(file({ 'content-type': type }))], { out: { bytes: {}, info: { type: type ?? '' } } }),
    ])),

]


// A URL that a file does not go to, with the reason that the error gives.
const REFUSED_URLS: [string, any, string, any?][] = [
  ['that leaves http', 'ftp://#FARHOST/take', 'it leaves http and https'],
  ['with a user name', 'https://user:pw@#FARHOST/take', 'a user name or a password'],
  ['that is no URL', 'https://', 'it is not a URL'],
  ['that leaves https for http', 'http://#FARHOST/take', 'it leaves https for http'],
  ['at a host that hosts does not name', at(1), 'hosts option', { hosts: ['#OTHERHOST'] }],
]

// The statuses that a new link may change, and the code of the error that ends the call.
const AGAIN: [number, string][] = [
  [401, 'binary_link_expired'], [403, 'binary_link_expired'], [410, 'binary_link_expired'],
  [400, 'binary_link_failed'], [404, 'binary_link_failed'], [409, 'binary_link_failed'],
]

// Those that it would not.
const FINAL = [413, 416, 429, 500]

// The features that add to a request, or that keep something of a call.
const WATCHING: any[] = [
  { name: 'audit' }, { name: 'cache' }, { name: 'clienttrack' }, { name: 'cost', unit: 1 }, { name: 'debug' },
  { name: 'hmac' }, { name: 'idempotency' }, { name: 'metrics' }, { name: 'ratelimit' }, { name: 'retry' }, { name: 'telemetry' },
  { name: 'timeout' },
].map((one) => ({ ...one, active: true }))

const PLAIN_HTTP = { api: 'http://api.example.test', far: 'http://files.example.test' }

const QUICK = { name: 'retry', active: true, delay: { min: 1, max: 2 } }

const rules = (allowed: string[]): any => ({ name: 'rbac', active: true, deny: false, permissions: allowed,
  rules: { '#SLOTOP': 'file', '#LINKOP': 'link' } })

// What a link states beside its URL, which no output may show.
const REF = 'part-Kd83nQz1'


// What holds for a file whichever way it goes.
const shared = (way: Way): Case[] => {
  const moved = 'read' === way ? 'read' : 'written'
  const one = (name: string, steps: any[], over?: any) => kase(way, name, steps, over)
  const go = (wire: any[], over?: any) => step(way, wire, over)
  const fail = (wire: any[], err: any, over?: any) => failing(way, wire, err, over)
  const at_ = (res?: any, req?: any) => leg(way, res, req)
  const again = (status = 403) => at_(refusal(status, 'not today'))
  const moved_ = (n: number) => ({ status: 307, headers: { location: '/files/' + n } })
  const elsewhere = { status: 307, headers: { location: '#OTHER/take' } }
  return [

    one('a condition goes with the request for the link, and not to the file', [
      go([ask({}, { headers: { 'if-match': '"r1"' } }), at_()], { opts: { ifMatch: '"r1"' } }),
    ]),

    one('a condition that the API does not meet ends the call', [
      fail([{ req: { to: 'api', headers: { 'if-match': '"r1"' } }, res: { status: 412 } }],
        { code: 'request_status', status: 412 }, { opts: { ifMatch: '"r1"' } }),
    ]),

    one('a condition is refused where no request for a link would carry it', [
      { do: 'call', wire: [ask()] },
      fail([], { code: 'binary_link_refused', has: ['ifMatch'] }, { opts: { ifMatch: '"r1"' } }),
    ], { slot: { kind: 'record' } }),

    one('args go to the operation that hands the link out', [
      go([ask({}, { has: ['high'] }), at_(undefined, { lacks: ['high'] })], { opts: { args: { quality: 'high' } } }),
    ], { slot: { kind: 'action' } }),

    one('args that are no map are refused before a request', [
      fail([], { code: 'request_args_invalid' }, { opts: { args: 'quality' } }),
    ]),

    one('a link that has just been answered is used whatever its end', [
      go([ask({ expires: { in: -30 } }), at_()]),
    ], UNTIL),

    one('the record that a create answers holds the only link that there is, and it is not asked for', [
      { do: 'call', wire: [ask({ expires: { in: 5 } })] },
      go([at_()]),
      go([at_()]),
    ], { slot: { kind: 'record' }, ...UNTIL }),

    one('a link that is refused once is asked for again', [
      go([ask(), again(), ask(), at_()]),
    ], { slot: { kind: 'action' } }),

    one('the record of a load takes the link that was asked for again', [
      { do: 'call', wire: [ask()] },
      go([again(), ask(), at_()], { out: { record: { link: { href: at(2) } } } }),
    ], { slot: { kind: 'load' } }),

    ...AGAIN.map(([status, code]) => one('a new link that is answered ' + status + ' as well ends the call', [
      fail([ask(), again(status), ask(), again(status)], { code, status, has: ['not today'] }),
    ])),

    ...FINAL.map((status) => one('a link that is answered ' + status + ' is not asked for again', [
      fail([ask(), again(status)], { code: 'binary_link_failed', status, has: [moved, 'not today'] }),
    ])),

    one('a link that can be had once is not asked for again', [
      { do: 'call', wire: [ask()] },
      fail([again()], { code: 'binary_link_expired', status: 403 }),
    ], { slot: { kind: 'record' } }),

    one('each link counts against the attempts of the call', [
      fail([ask(), again()], { code: 'binary_link_expired', status: 403 }),
    ], { feature: [binary({ attempts: 1 })] }),

    one('an answer that holds no link fails, and says where one was looked for', [
      fail([ask({ url: null })], { code: 'binary_link_missing', has: [moved + ' by a link', 'link.href'] }),
    ]),

    one('an answer that the operation refuses is the error of the call', [
      fail([{ req: { to: 'api' }, res: { status: 500 } }], { code: 'request_status', status: 500 }),
    ]),

    ...REFUSED_URLS.map(([name, url, why, options]) => one('a link ' + name + ' is refused before a request', [
      fail([ask({ url })], { code: 'binary_link_refused', has: [why] }),
    ], { feature: [binary(options)] })),

    one('a link at a host that hosts names is used', [
      go([ask(), at_()]),
    ], { feature: [binary({ hosts: ['#FARHOST'] })] }),

    one('a link to another origin over plain http is refused', [
      fail([ask()], { code: 'binary_link_refused', has: ['only over https'] }),
    ], { origin: PLAIN_HTTP }),

    one('a link over plain http is used where hosts names its host', [
      go([ask(), at_()]),
    ], { origin: PLAIN_HTTP, feature: [binary({ hosts: ['#FARHOST'] })] }),

    one('a link over plain http is used from one loopback host to another', [
      go([ask(), at_()]),
    ], { origin: { api: 'http://127.0.0.1:1', far: 'http://localhost:2' } }),

    one('a request that no answer comes to has no status', [
      fail([ask(), at_({ lost: true })], { status: -1 }),
    ]),

    one('link() gives the link as data, and moves nothing', [
      { do: 'link', wire: [ask({ expires: { in: 3600 }, headers: { 'X-Ref': REF } })], out: { link: {
        url: at(1), method: 'read' === way ? 'GET' : 'PUT', headers: { 'x-ref': REF }, expires: { in: 3600 },
      } } },
    ], { fact: { expires: 'link.until', headers: 'link.headers' } }),

    one('link() states no end where the link states none that is known', [
      { do: 'link', wire: [ask({ expires: 'soon' })], out: { link: { url: at(1), expires: null } } },
    ], UNTIL),

    one('link() gives the link that the record holds, and asks for none', [
      { do: 'call', wire: [ask()] },
      { do: 'link', wire: [], out: { link: { url: at(1) } } },
    ], { slot: { kind: 'load' } }),

    ...(['link', 'read' === way ? 'bytes' : 'put'].map((call) =>
      one(way + ': false refuses ' + call + '() before a request', [
        { do: call, wire: [], out: { err: { code: 'binary_denied' } } },
      ], { feature: [binary({ [way]: false })] }))),

    one('allow.method holds the request at the link', [
      fail([ask()], { code: 'spec_method_allow', has: ['"' + ('read' === way ? 'GET' : 'PUT') + '"'] }),
    ], { slot: { method: 'POST' }, options: { 'allow.method': ['POST'] } }),

    ...[['the slot', ['#SLOTOP']], ['the link', ['#LINKOP']]].map(([name, ops]) =>
      one('allow.op refuses a call where it names the operation of ' + name + ' alone', [
        fail([], { code: 'point_op_allow' }),
      ], { slot: { kind: 'action' }, options: { 'allow.op': ops } })),

    one('allow.op lets a call through where it names its operations', [
      go([ask(), at_()]),
    ], { slot: { kind: 'action' }, options: { 'allow.op': ['#SLOTOP', '#LINKOP'] } }),

    ...[['the slot', ['link'], 'file'], ['the link', ['file'], 'link']].map(([name, allowed, lacks]) =>
      one('a rule of the operation of ' + name + ' holds the call', [
        fail([], { code: 'rbac_denied', has: ['"' + lacks + '"'] }),
      ], { slot: { kind: 'action' }, feature: [binary(), rules(allowed as string[])] })),

    one('a call that each rule lets through is made', [
      go([ask(), at_()]),
    ], { slot: { kind: 'action' }, feature: [binary(), rules(['file', 'link'])] }),

    one('a link at an origin that the model declares is asked as the API is', [
      go([ask({}, { headers: { 'x-call': 'c1' } }), at_(undefined, { bare: false,
        headers: { 'x-call': 'c1', 'idempotency-key': null } })], {
        ctrl: { headers: { 'Idempotency-Key': 'mine', 'x-call': 'c1' } },
      }),
    ], { fact: { origins: ['#FAR'] } }),

    one('a link at an origin that the model does not declare is asked bare', [
      go([ask(), at_()]),
    ], { fact: { origins: ['#OTHER'] } }),

    one('a link relative to the API is asked as the API is', [
      go([ask({ url: '/files/take?sig=#SIG1' }), at_(undefined, { to: 'api', op: 'file' })]),
    ]),

    one('a link relative to the path of its answer is asked for at each call', [
      { do: 'call', wire: [ask({ url: 'take.bin' })] },
      go([ask({ url: 'take.bin' }), at_(undefined, { to: 'api', op: 'file' })]),
      go([ask({ url: 'take.bin' }), at_(undefined, { to: 'api', op: 'file' })]),
    ], { slot: { kind: 'load' } }),

    one('a redirect at the origin of the link is followed', [
      go([ask(), at_({ status: 307, headers: { location: '/files/next' } }),
        at_(undefined, { url: '#FAR/files/next' })]),
    ]),

    one('a sixth redirect in a row is the answer', [
      fail([ask(), at_(moved_(1)), ...[2, 3, 4, 5, 6].map((n) => at_(moved_(n), { url: '#FAR/files/' + (n - 1) }))],
        { code: 'binary_link_failed', status: 307 }),
    ]),

    one('a redirect to another origin that hosts names is followed, and is as bare there', [
      go([ask(), at_(elsewhere), at_(undefined, { to: 'other', url: '#OTHER/take' })]),
    ], { feature: [binary({ hosts: ['#FARHOST', '#OTHERHOST'] })] }),

    one('a redirect to the API gains nothing of the API\'s', [
      go([ask(), at_({ status: 307, headers: { location: '#API/files/back' } }),
        at_(undefined, { to: 'api', url: '#API/files/back', bare: true })]),
    ], { feature: [binary({ hosts: ['#FARHOST', '#APIHOST'] })] }),

    one('a redirect to a host that hosts does not name is refused', [
      fail([ask(), at_(elsewhere)], { code: 'binary_redirect_refused' }),
    ], { feature: [binary({ hosts: ['#FARHOST'] })] }),

    one('a redirect to plain http is refused', [
      fail([ask(), at_({ status: 307, headers: { location: 'http://#FARHOST/take' } })],
        { code: 'binary_redirect_refused' }),
    ]),

    one('an error shows what the far end says, and nothing that its link states', [
      fail([ask({ headers: { 'x-ref': REF } }), at_(refusal(500, 'no such object: ' + at(1) + ' ' + REF),
        { headers: { 'x-ref': REF } })], { status: 500, has: ['no such object'] }),
    ], { fact: { headers: 'link.headers' }, secret: [REF, '/files/take?sig'] }),

    one('a number that a link states is hidden only under a name that says it is a secret', [
      fail([ask({ headers: { 'x-size': '10485760', 'x-time': '1767139200.25', 'x-token': '4815162342' } }),
        at_(refusal(500, 'over 10485760 1767139200.25 4815162342'), {
          headers: { 'x-size': '10485760', 'x-time': '1767139200.25', 'x-token': '4815162342' },
        })], { status: 500, has: ['10485760', '1767139200.25'] }),
    ], { fact: { headers: 'link.headers' }, secret: ['4815162342'] }),

    one('a link that opens an upload session of an unknown kind is not the slot\'s', [
      go([ask({}, {}), at_(undefined, { url: '#FAR/files/whole' })].map((it, i) =>
        0 === i ? { ...it, res: { ...it.res, record: { link: { href: '#FAR/files/whole' } } } } : it)),
    ], { fact: [{ url: 'link.part', session: 'offset' }, { url: 'link.href' }] }),

    ...WATCHING.map((feature) => one(feature.name + ' adds nothing to the request at a link', [
      go([ask(), at_()]),
      go([ask(), at_()]),
    ], { slot: { kind: 'action' }, feature: [binary(), feature] })),

    one('a call that is told not to throw ends without an error, and has no file', [
      go([ask(), at_(refusal(500))], { ctrl: { throw: false }, out: { info: null } }),
    ]),

    one('a request at a link that fails is sent again', [
      go([ask(), at_(refusal(503)), at_()]),
    ], { feature: [binary(), QUICK] }),

    one('the request for a link has a price, and the one for its file has none', [
      go([ask(), at_()]),
      fail([], { code: 'cost_budget' }),
    ], { slot: { kind: 'action' }, feature: [binary(), { name: 'cost', active: true, unit: 1, budget: 1, overrun: 'deny' }] }),

    one('a link that is asked for again goes under a key of its own', [
      go([ask({}, { headers: { 'idempotency-key': 'mine' } }), again(),
        ask({}, { headers: { 'idempotency-key': '#ANY' }, lacks: ['mine'] }), at_()], {
        ctrl: { headers: { 'Idempotency-Key': 'mine' } },
      }),
    ], { slot: { kind: 'action' } }),

  ]
}


// What a write sends as the type of its file: what the link states of it, then the
// model, the source, and the slot, and else that of bytes.
const TYPES: [string, any, any, string][] = [
  ['the link', { media: 'audio/slot', send: { headers: { 'Content-Type': 'audio/model' } } }, 'audio/link', 'audio/link'],
  ['the model', { media: 'audio/slot', send: { headers: { 'Content-Type': 'audio/model' } } }, null, 'audio/model'],
  ['the source', { media: 'audio/slot' }, null, 'audio/source'],
  ['the slot', { media: 'audio/slot' }, null, 'audio/slot'],
  ['no one, where the slot states a pattern', { media: 'audio/*' }, null, OCTETS],
]

// The method of a write: the link's own, then the model's.
const METHODS: [string, any, any, string][] = [
  ['the link', { method: 'PATCH' }, 'post', 'POST'],
  ['the model', { method: 'PATCH' }, null, 'PATCH'],
]

const FORM = { slot: { form: true }, fact: { fields: 'link.fields' } }

const FIELDS = { key: 'take/1', policy: 'cG9saWN5LVg3a1Fh' }

// A form is told by the words of its parts, in their order.
const form = (has: string[], res?: any, over: any = {}): any =>
  send(res, { method: 'POST', body: '#ANY', headers: { 'content-type': '#ANY' }, has, ...over })

const FILE_FORM = ['multipart/form-data', 'name="key"', 'take/1', 'name="policy"', FIELDS.policy, 'name="file"',
  'take five']

const ending = (part: any, res: any = { record: { title: 'finished' } }, req: any = {}): any =>
  ({ req: { to: 'api', op: 'complete', has: null == part ? [] : [part], ...req }, res })

const COMPLETED = { slot: { complete: true } }


const OWN_WRITES: Case[] = [

  write('a file is sent to the link that an operation answers, and nothing of the API goes with it', [
    step('write', [ask(), send()], { out: { info: { status: 200, size: SIZE, etag: ETAG }, record: { link: null } } }),
  ], { slot: { kind: 'action' } }),

  write('the answer of a load is the record of the entity, and its link takes the next file', [
    step('write', [ask(), send()], { out: { record: { link: { href: at(1) } } } }),
    step('write', [send()]),
  ], { slot: { kind: 'load' } }),

  write('a text is sent as its UTF-8 bytes', [
    step('write', [ask(), send(stored(), { body: 'h\u00e9llo' })], { source: 'h\u00e9llo', out: { info: { size: 6 } } }),
  ]),

  write('an empty file is sent', [
    step('write', [ask(), send(stored(), { body: '' })], { source: '', out: { info: { size: 0 } } }),
  ]),

  write('the digest option is refused, since it would send a header', [
    failing('write', [], { code: 'binary_link_refused', has: ['digest'] }, { opts: { digest: 'sha-256' } }),
  ]),

  ...TYPES.map(([name, fact, stated, type]) => write('the type of the file is stated by ' + name, [
    step('write', [ask(null == stated ? {} : { headers: { 'Content-Type': stated } }),
      send(stored(), { headers: { 'content-type': type } })],
      'the slot' === name || OCTETS === type ? {} : { source: { type: 'audio/source' } }),
  ], { fact: { headers: 'link.headers', ...fact } })),

  write('what the model states goes with the file, and what the link states over it', [
    step('write', [ask({ headers: { 'x-ref': 'r2' } }),
      send(stored(), { headers: { 'x-kind': 'take', 'x-ref': 'r2' } })]),
  ], { fact: { headers: 'link.headers', send: { headers: { 'X-Kind': 'take', 'X-Ref': 'r1' } } } }),

  write('a length that the link states is not sent', [
    step('write', [ask({ headers: { 'Content-Length': '9' } }), send()]),
  ], { fact: { headers: 'link.headers' } }),

  ...METHODS.map(([name, sent, stated, method]) => write('the method is stated by ' + name, [
    step('write', [ask({ method: stated }), send(stored(), { method })]),
  ], { fact: { method: 'link.method', send: sent } })),

  ...['GET', 'DELETE', 'CONNECT'].map((method) => write('a link for a ' + method + ' takes no file', [
    failing('write', [ask({ method })], { code: 'binary_link_refused', has: ['it is for a ' + method] }),
  ], { fact: { method: 'link.method' } })),

  ...[200, 201, 202, 204].map((status) => write('an answer of ' + status + ' says that the file is there', [
    step('write', [ask(), send(stored({ status }))], { out: { info: { status, size: SIZE, etag: ETAG } } }),
  ])),

  write('a link that states form fields takes the file after them, in a form', [
    step('write', [ask({ fields: FIELDS }), form(FILE_FORM)], { source: 'take five', out: { info: { size: 9 } } }),
  ], FORM),

  write('a field of the name that the file has is left out of the form', [
    step('write', [ask({ fields: { ...FIELDS, file: 'left out' } }), form(FILE_FORM, stored(), { lacks: ['left out'] })],
      { source: 'take five' }),
  ], FORM),

  write('the model names the file of the form', [
    step('write', [ask({ fields: { key: 'take/1' } }), form(['name="key"', 'name="content"', 'take five'])],
      { source: 'take five' }),
  ], { ...FORM, fact: { fields: 'link.fields', send: { file: 'content' } } }),

  write('the part of the file has the type of its source, and the form is of no type that the link states', [
    step('write', [ask({ fields: { key: 'take/1' }, headers: { 'Content-Type': 'text/plain' } }),
      form(['multipart/form-data', 'name="file"', 'audio/source'], stored(), { lacks: ['text/plain'] })],
      { source: { type: 'audio/source' } }),
  ], { ...FORM, fact: { fields: 'link.fields', headers: 'link.headers' } }),

  write('a form of the file alone is sent where the model names the file', [
    step('write', [ask(), form(['name="content"', 'take five'])], { source: 'take five' }),
  ], { ...FORM, fact: { fields: 'link.fields', send: { file: 'content' } } }),

  write('a link that states no field takes the file as it is', [
    step('write', [ask({ fields: {} }), send()]),
  ], FORM),

  write('link() gives the form that takes the file', [
    { do: 'link', wire: [ask({ fields: { key: 'take/1' } })],
      out: { link: { method: 'POST', fields: { key: 'take/1' }, file: 'file' } } },
  ], FORM),

  write('an error shows nothing of the form or of the file', [
    failing('write', [ask({ fields: FIELDS }),
      form(FILE_FORM, refusal(500, 'no such object: ' + FIELDS.policy + ' take five'))],
      { status: 500, has: ['no such object'] }, { source: 'take five' }),
  ], { ...FORM, secret: [FIELDS.policy] }),

  write('a number in a form is hidden only under a name that says it is a secret', [
    failing('write', [ask({ fields: { size: '10485760', token: '4815162342' } }),
      form(['10485760', '4815162342'], refusal(500, 'over 10485760 4815162342'))],
      { status: 500, has: ['10485760'] }, { source: 'take five' }),
  ], { ...FORM, secret: ['4815162342'] }),

  write('a form is sent again to a new link', [
    step('write', [ask({ fields: FIELDS }), form(FILE_FORM, refusal(403)), ask({ fields: FIELDS }), form(FILE_FORM)],
      { source: 'take five' }),
  ], FORM),

  ...[301, 302].map((status) => write('a redirect of ' + status + ' would lose the file of a POST, and is refused', [
    failing('write', [ask(), send({ status, headers: { location: '/files/next' } }, { method: 'POST' })],
      { code: 'binary_redirect_refused' }),
  ], { fact: { send: { method: 'POST' } } })),

  write('a redirect to another origin does not take the file there', [
    failing('write', [ask(), send({ status: 307, headers: { location: '#OTHER/take' } })],
      { code: 'binary_redirect_refused' }),
  ]),

  write('a redirect of 303 comes once the file is there, and is followed without it', [
    step('write', [ask(), send({ status: 303, headers: { location: '/files/next' } }),
      get({ status: 200 }, { url: '#FAR/files/next' })], { out: { info: { status: 200 } } }),
  ]),

  write('a redirect of 302 that names no place is an answer that ends the call', [
    failing('write', [ask(), send({ status: 302 })], { code: 'binary_link_failed', status: 302 }),
  ]),

  ...['POST', 'PATCH'].map((method) => write('a ' + method + ' that fails is not sent again', [
    failing('write', [ask(), send(refusal(503), { method })], { code: 'binary_link_failed', status: 503 }),
  ], { fact: { send: { method } }, feature: [binary(), QUICK] })),

  write('the operation that completes a write is called once the file is there', [
    step('write', [ask({ part: 'part-1' }), send(), ending('part-1')], {
      out: { info: { size: SIZE }, record: { title: 'finished' } },
    }),
  ], COMPLETED),

  write('it takes what the last link stated', [
    step('write', [ask({ part: 'part-1' }), send(refusal(403)), ask({ part: 'part-2' }), send(), ending('part-2')]),
  ], COMPLETED),

  write('nothing completes a write that did not happen', [
    failing('write', [ask({ part: 'part-1' }), send(refusal(500))], { code: 'binary_link_failed', status: 500 }),
  ], COMPLETED),

  write('link() completes nothing', [
    { do: 'link', wire: [ask({ part: 'part-1' })], out: { link: { url: at(1) } } },
  ], COMPLETED),

  write('a completion that fails is the error of the call', [
    failing('write', [ask({ part: 'part-1' }), send(), ending('part-1', { status: 409 })],
      { code: 'request_status', status: 409 }, { out: { err: { code: 'request_status', status: 409 }, record: { title: null } } }),
  ], COMPLETED),

  ...[['of another record', { id: 'p2', title: 'other' }], ['without an id', { id: null, title: 'none' }]].map(
    ([name, record]) => write('the answer of a completion ' + name + ' is not the record', [
      step('write', [ask({ part: 'part-1' }), send(), ending('part-1', { record })], { out: { record: { title: null } } }),
    ], COMPLETED)),

  write('a completion has a key of its own', [
    step('write', [ask({ part: 'part-1' }, { headers: { 'idempotency-key': 'mine', 'x-call': 'c1' } }), send(),
      ending('part-1', { record: {} }, { headers: { 'idempotency-key': '#ANY', 'x-call': 'c1' }, lacks: ['mine'] })], {
      ctrl: { headers: { 'Idempotency-Key': 'mine', 'x-call': 'c1' } },
    }),
  ], { ...COMPLETED, feature: [binary(), { name: 'idempotency', active: true }] }),

  write('a rule of the operation that completes a write holds it alone', [
    failing('write', [ask({ part: 'part-1' }), send()], { code: 'rbac_denied', has: ['"end"'] }),
  ], { ...COMPLETED, feature: [binary(), { name: 'rbac', active: true, deny: false, permissions: [],
    rules: { '#ENDOP': 'end' } }] }),

]


// A slot that an operation writes too takes a file up to a size by that.
const BESIDE: Case[] = [

  write('a file of the size that the operation takes goes to it', [
    step('write', [{ req: { to: 'api', op: 'direct', body: {} }, res: { status: 204 } }]),
  ], { slot: { direct: SIZE } }),

  write('a larger file goes by the link', [
    step('write', [ask(), send()]),
  ], { slot: { direct: SIZE - 1 } }),

  write('a text is measured by its bytes', [
    step('write', [{ req: { to: 'api', op: 'direct', body: '\u20ac\u20ac' }, res: { status: 204 } }],
      { source: '\u20ac\u20ac' }),
  ], { slot: { direct: 6 } }),

  write('a text of more bytes than letters goes by the link', [
    step('write', [ask(), send(stored(), { body: '\u20ac\u20ac' })], { source: '\u20ac\u20ac' }),
  ], { slot: { direct: 5 } }),

]


const WRONG_WAY: Case[] = [

  ...WAYS.map((way) => kase(way, 'link() gives all that a link of the caller\'s own needs', [
    { do: 'link', wire: [ask()] },
    step(way, [leg(way)], { own: {} }),
  ])),

  read('a slot that a link only reads is not written', [
    failing('write', [], { code: 'binary_slot_direction' }),
  ]),

  write('a slot that a link only writes is not read', [
    failing('read', [], { code: 'binary_slot_direction' }),
  ]),

  ...WAYS.map((way) => kase(way, 'without the feature a call names what it needs', [
    failing(way, [], { code: 'binary_feature_inactive', has: ['indirect plugin'] }),
    { do: 'link', wire: [], out: { err: { code: 'binary_feature_inactive', has: ['indirect plugin'] } } },
  ], { feature: [binary({ active: false })] })),

]


// A link that the caller holds, with no operation behind it.
const HELD = '#FAR/files/mine?sig=#SIG7'

const own = (way: Way, name: string, given: any, wire: any[], err?: any, { over, ...more }: any = {}): Case =>
  kase(way, 'a link of the caller\'s own: ' + name, [
    { ...(null == err ? step(way, wire) : failing(way, wire, err)), own: { url: HELD, ...given }, ...over },
  ], more)

// A mock in place of the network, which holds the entity's record and a file in the slot.
const mock = (type?: string, body: any = {}): any =>
  ({ name: 'test', active: true, ...(null == type ? {} : { file: { type, body } }) })

const OWN_LINKS: Case[] = [

  own('read', 'a file is read at it, and no operation is called', { headers: { 'X-Ref': 'r1' } },
    [get(file(), { headers: { 'x-ref': 'r1' } })]),

  own('read', 'a file is read by a GET, whatever one is written by', { method: 'PUT' }, [get()]),

  own('read', 'its type is held', { type: 'audio/wav' }, [get()], { code: 'binary_type_unexpected' }),

  own('read', 'its digest is held', { digest: WRONG }, [get()], { code: 'binary_digest_mismatch' }, { plugin: ['digest'] }),

  own('read', 'its digest verifies the file', { digest: hashed('sha256', 'hex') }, [get()], undefined,
    { plugin: ['digest'], over: { out: { bytes: {}, info: { digest: { verified: true } } } } }),

  own('write', 'a file is sent to it as it says', { method: 'post', type: 'audio/wav', headers: { 'X-Ref': 'r1' } },
    [send(stored(), { method: 'POST', headers: { 'content-type': 'audio/wav', 'x-ref': 'r1' } })], undefined,
    { over: { out: { info: { status: 200, size: SIZE, etag: ETAG } } } }),

  own('write', 'a file is sent to it by a PUT, as bytes', {}, [send()]),

  own('write', 'it takes no file by a GET', { method: 'GET' }, [], { code: 'binary_link_refused', has: ['it is for a GET'] }),

  ...WAYS.flatMap((way) => [

    own(way, 'an end that is past refuses it', { expires: { in: -1 } }, [], { code: 'binary_link_expired' }),

    own(way, 'an end that is near does not', { expires: { in: 5 } }, [leg(way)]),

    ...AGAIN.slice(0, 5).concat([[500, 'binary_link_failed']]).map(([status, code]) =>
      own(way, 'an answer of ' + status + ' is final', {}, [leg(way, refusal(status, 'gone: ' + HELD))],
        { code, status, has: [': direct: ', 'gone: '] })),

    ...REFUSED_URLS.map(([name, url, why, options]) =>
      own(way, 'one ' + name + ' is refused', { url }, [], { code: 'binary_link_refused', has: [why] },
        { feature: [binary(options)] })),

    own(way, 'at the API it is asked as the API is', { url: '#API/files/mine?sig=#SIG7' },
      [leg(way, undefined, { to: 'api', op: 'file' })]),

    own(way, 'relative, it is one of the API\'s', { url: '/files/mine' },
      [leg(way, undefined, { to: 'api', url: '#API/files/mine' })]),

    own(way, 'allow.op holds it as it holds direct()', {}, [], { has: [': direct: operation not allowed by'] },
      { options: { 'allow.op': ['#SLOTOP', '#LINKOP', 'load', 'update'] } }),

    own(way, 'allow.method holds it', {}, [], { code: 'spec_method_allow' }, { options: { 'allow.method': ['PATCH'] } }),

    own(way, way + ': false refuses it', {}, [], { code: 'binary_denied' }, { feature: [binary({ [way]: false })] }),

    ...['ifMatch', 'ifNoneMatch'].map((name) => own(way, name + ' has no request to go with', {}, [],
      { code: 'binary_link_refused', has: [name] }, { over: { opts: { [name]: '"r1"' } } })),

    own(way, 'without the feature it names what it needs', {}, [], { code: 'binary_feature_inactive', has: ['indirect plugin'] },
      { feature: [binary({ active: false })] }),

  ]),

]


const MOCKED: Case[] = [

  read('in test mode the file of a slot is read by a link of the mock\'s', [
    step('read', [], { out: { bytes: {}, info: { size: SIZE, type: 'audio/wav' } } }),
    step('read', [], { opts: { range: { last: 9 } }, out: { bytes: { from: SIZE - 9 } } }),
  ], { feature: [binary(), mock('audio/wav')], ...UNTIL }),

  read('in test mode link() gives a link of the mock\'s, and the file is read there', [
    { do: 'link', wire: [], out: { link: { url: '#ANY', method: 'GET', expires: '#ANY' } } },
    step('read', [], { own: {} }),
  ], { feature: [binary(), mock('audio/wav')], ...UNTIL }),

  read('in test mode a slot that holds nothing fails as the far end would', [
    failing('read', [], { status: 404 }),
  ], { slot: { kind: 'action' }, feature: [binary(), mock()] }),

  write('in test mode the file that a link takes is the one that is read', [
    step('write', [], { source: 'another take', out: { info: { size: 12 } } }),
    { do: 'bytes', out: { bytes: 'another take' } },
  ], { feature: [binary(), mock()], fact: [{ url: 'link.put', dir: 'write' }, { url: 'link.get', dir: 'read' }] }),

  write('in test mode a form is kept as its file', [
    step('write', [], { source: 'another take' }),
    { do: 'bytes', out: { bytes: 'another take' } },
  ], { slot: { form: true }, feature: [binary(), mock()],
    fact: [{ url: 'link.put', dir: 'write', fields: 'link.fields' }, { url: 'link.get', dir: 'read' }] }),

  write('in test mode a link to write by is not one to read by', [
    { do: 'link', wire: [], out: { link: { url: '#ANY', method: 'PUT' } } },
    { do: 'bytes', own: {}, out: { err: { code: 'binary_link_expired', status: 403 } } },
    { do: 'put', own: {}, source: 'another take' },
  ], { feature: [binary(), mock('audio/wav')] }),

  write('in test mode what is put at a URL is read there', [
    { do: 'bytes', own: { url: HELD }, out: { err: { status: 404 } } },
    { do: 'put', own: { url: HELD } },
    { do: 'bytes', own: { url: HELD }, out: { bytes: {} } },
  ], { feature: [binary(), mock()] }),

]


// The checks that every case is held to find something here, or they find nothing anywhere.
const CONTROLS: Case[] = [

  read('with masking off, an error shows the link, and the check of secrets finds it', [
    failing('read', [ask(), get(refusal(500, 'no file at #SIG1'))], { code: 'binary_link_failed', status: 500 }),
  ], { control: 'secret', options: { 'clean.active': false } }),

  read('a header added below the SDK is found by the check of a bare request', [
    step('read', [ask(), get()]),
  ], { control: 'bare' }),

  read('a request too many, or one too few, is found by the check of the wire', [
    failing('read', [ask()], { status: -1 }),
    step('read', [ask(), get(), get()]),
  ], { control: 'wire', slot: { kind: 'action' } }),

]


const LINK_CASES: Case[] = [
  ...PLAIN_READS, ...CONTROLS, ...HELD_READS, ...shared('read'), ...OWN_WRITES, ...shared('write'), ...BESIDE,
  ...WRONG_WAY, ...OWN_LINKS, ...MOCKED,
]

const LINK_SESSION_CASES: Case[] = []


export {
  LINK_CASES,
  LINK_SESSION_CASES,
}
