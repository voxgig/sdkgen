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

// A link as an API can write it, and as a browser reads it: what goes on the wire.
const UNTIDY = 'HTTPS://Files.Example.Test:443/a b/\u00e9\\take?by=\'"\u00e9&sig=#SIG1'
const TIDY = '#FAR/a%20b/%C3%A9/take?by=%27%22%C3%A9&sig=#SIG1'

const binary = (options: any = {}): any => ({ name: 'binary', active: true, ...options })

// The bytes of a case's file, as a runner makes them.
const contents = (size: number): Buffer =>
  Buffer.from(Array.from({ length: size }, (_v, i) => (i * 7 + (i >> 8)) & 255))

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

  read('a file of more bytes than its answer says is a failed transfer', [
    failing('read', [ask(), get(file({ 'content-length': '1000' }))], { code: 'binary_truncated' }),
  ]),

  ...[['a part', part(10, 5)], ['the whole as if it were a part', part(0, SIZE)]].map(([name, res]) =>
    read('an answer of ' + name + ' is none to a request for the whole file', [
      failing('read', [ask(), get(res)], { code: 'binary_truncated' }),
    ])),

  ...[['that was not asked for', part(11, 5)], ['that cannot be read', part(10, 5, { 'content-range': 'bytes ten' })]]
    .map(([name, res]) => read('an answer of a range ' + name + ' is a failed transfer', [
      failing('read', [ask(), get(res, { headers: { range: 'bytes=10-14' } })], { code: 'binary_truncated' }, {
        opts: { range: { start: 10, length: 5 } },
      }),
    ])),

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

  read('a file that comes compressed is refused', [
    failing('read', [ask(), get(file({ 'content-encoding': 'gzip' }))], { code: 'binary_type_unexpected' }),
  ]),

  read('a link for a PUT is not one to read by', [
    failing('read', [ask({ method: 'PUT' })], { code: 'binary_link_refused', has: ['it is for a PUT'] }),
  ], { fact: { method: 'link.method' } }),

  read('a file of a type that the link\'s pattern takes is read', [
    step('read', [ask(), get(file({ 'content-type': 'image/x-test' }))]),
  ], { fact: { media: 'image/*' } }),

  read('at an origin that the model declares a file is asked for by the type of its link', [
    step('read', [ask(), get(file({ 'content-type': 'audio/wav' }),
      { bare: false, headers: { accept: 'audio/wav' } })]),
  ], { fact: { media: 'audio/wav', origins: ['#FAR'] } }),

  read('at an origin that the model declares a file of no declared type is asked for as any', [
    step('read', [ask(), get(file(), { bare: false, headers: { accept: '*/*' } })]),
  ], { fact: { origins: ['#FAR'] } }),

  ...[['that says its size', file()], ['that does not', file({ 'content-length': null })]].map(([name, res]) =>
    read('a file over what a call may hold is refused, one ' + name, [
      failing('read', [ask(), get(res)], { code: 'binary_too_large' }),
    ], { options: { 'limit.buffer': 1000 } })),

  ...[['an action', 'action', 'is not valid'], ['a load', 'load', 'has only action endpoints']].map(
    ([name, kind, why]) => read('the upload session that ' + name + ' hands out is no link to a file that is read', [
      failing('read', [], { status: -1, has: [why] }),
    ], { slot: { kind }, fact: { session: 'tus' } })),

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
  { name: 'hmac' }, { name: 'idempotency' }, { name: 'metrics' }, { name: 'ratelimit' }, { name: 'retry' },
  { name: 'telemetry' }, { name: 'timeout' },
].map((one) => ({ ...one, active: true }))

const PLAIN_HTTP = { api: 'http://api.example.test', far: 'http://files.example.test' }

const QUICK = { name: 'retry', active: true, delay: { min: 1, max: 2 } }

// A price of 1 for each request that a call pays for, and what may be spent.
const budget = (most: number): any => ({ name: 'cost', active: true, unit: 1, budget: most, overrun: 'deny' })

const VALIDATE = { name: 'validate', active: true, strict: true }

// Limits that an answer which comes `late` is past, of a file and of an operation: long
// enough for what a slow machine does of its own in a call that is to stay within one.
const LIMITS = { connect: 100, idle: 100 }

const DEADLINE = { name: 'timeout', active: true, ms: 100 }

const SLOW = { code: 'timeout', status: -1 }

const late = (it: any, delay = 250): any => ({ ...it, res: { ...it.res, delay } })

// What each feature that counts calls holds of one, `moved` being the bytes of its file.
const counted = (moved: any, status = 200): [string, any, any][] => [
  ['metrics', {}, { ops: { '#SLOTOP': { count: 1, ok: 1, bytes: moved, via: { link: 1 } }, '#LINKOP': null } }],
  ['audit', {}, { records: [{ via: 'link', bytes: moved.read + moved.written, outcome: 'ok', status }, null] }],
  ['cost', { unit: 1 }, { ops: { '#SLOTOP': { calls: 1, amount: 1 }, '#LINKOP': null }, total: { attempts: 1 } }],
]

const rules = (allowed: string[]): any => ({ name: 'rbac', active: true, deny: false, permissions: allowed,
  rules: { '#SLOTOP': 'file', '#LINKOP': 'link' } })

// Rules that let through the operations they name, and no other.
const ruled = (...ops: string[]): any => ({ name: 'rbac', active: true, deny: true, permissions: ['any'],
  rules: Object.fromEntries(ops.map((op) => [op, 'any'])) })

// A slot whose own operation has another key than the one that hands out its link.
const APART = { slot: { kind: 'action', apart: true } }

// A new token that the API's refusal of the client's credential would ask for.
const EXCHANGE = { name: 'secrets', active: true, exchange: {
  active: true, refresh: 'cred-w8Vz4Cs6', url: '#API/token', statuses: [401, 403] } }

// Those of them that keep what a call says of itself.
const KEEPING = WATCHING.filter(({ name }) => ['audit', 'debug', 'telemetry'].includes(name))

// What a link states beside its URL, which no output may show.
const REF = 'part-Kd83nQz1'

// What a file holds, and each form in which an output could show its bytes: a text,
// base64, a list of numbers, and a map of them.
const TAKE = 'take-Vb5Nq2Xc8Zt'

const taken = Buffer.from(TAKE)

const SHOWN = [TAKE, taken.toString('base64').replace(/=+$/, ''), [...taken].join(),
  JSON.stringify({ ...taken }).slice(1, -1)]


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
  const bytes = 'read' === way ? { read: SIZE, written: 0 } : { read: 0, written: SIZE }
  const priced = 'read' === way ? file({ 'x-price': '4' }) : stored({ headers: { 'x-price': '4' } })
  return [

    one('a condition goes with the request for the link, and not to the file', [
      go([ask({}, { headers: { 'if-match': '"r1"' } }), at_()], { opts: { ifMatch: '"r1"' } }),
    ]),

    one('a condition that the API does not meet ends the call', [
      fail([{ req: { to: 'api', headers: { 'if-match': '"r1"' } }, res: { status: 412 } }],
        { code: 'request_status', status: 412 }, { opts: { ifMatch: '"r1"' } }),
      fail([{ req: { to: 'api', headers: { 'if-none-match': '"r1"' } }, res: { status: 304 } }],
        { code: 'request_status', status: 304 }, { opts: { ifNoneMatch: '"r1"' } }),
    ]),

    one('a condition is refused where no request for a link would carry it', [
      { do: 'call', wire: [ask()] },
      fail([], { code: 'binary_link_refused', has: ['ifMatch'] }, { opts: { ifMatch: '"r1"' } }),
    ], { slot: { kind: 'record' } }),

    one('args go to the operation that hands the link out', [
      go([ask({}, { has: ['high'] }), at_(undefined, { lacks: ['high'] })], { opts: { args: { quality: 'high' } } }),
      { do: 'link', wire: [ask({}, { has: ['high'] })], opts: { args: { quality: 'high' } } },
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

    one('a link that stands in a header of its answer is asked for again as any other', [
      go([ask(), again(), ask(), at_()]),
    ], { fact: { url: 'header:x-take' } }),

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

    one('a record that was answered without a link has none, and no other is asked for', [
      { do: 'call', wire: [ask({ url: null })] },
      fail([], { code: 'binary_link_missing', has: ['the record that the entity has from'] }),
    ], { slot: { kind: 'record' } }),

    one('what fails the operation that hands the link out is the error of the call', [
      fail([{ req: { to: 'api' }, res: { status: 500 } }], { code: 'request_status', status: 500 }),
      fail([{ req: { to: 'api' }, res: { lost: true } }], { status: -1 }),
    ]),

    ...([['that no answer comes to', { lost: true }, { status: -1 }],
      ['that is refused', refusal(500), { code: 'request_status', status: 500 }],
      ['that is answered without one', { link: { url: null } }, { code: 'binary_link_missing' }],
    ] as [string, any, any][]).map(([name, res, err]) => one('a request for a new link ' + name + ' ends the call', [
      fail([ask(), again(), { req: { to: 'api' }, res }], err),
    ])),

    one('a refusal at the link is none of the client\'s credential, and asks for no other', [
      fail([ask(), again(401), ask(), again(401)], { code: 'binary_link_expired', status: 401 }),
    ], { feature: [binary(), EXCHANGE], secret: [EXCHANGE.exchange.refresh] }),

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

    // An upload's answer has one `idle` more for each 64 KB of the file.
    one('connect and idle hold the request for the file', [
      fail([ask(), late(at_(), 'write' === way ? 500 : 250)], SLOW),
    ], { feature: [binary(LIMITS)] }),

    one('connect and idle do not hold the request for the link', [
      { do: 'link', wire: [late(ask())], out: { link: { url: at(1) } } },
    ], { feature: [binary(LIMITS)] }),

    one('the deadline of timeout holds the request for the link', [
      fail([late(ask())], SLOW),
    ], { slot: { kind: 'action' }, feature: [binary(), DEADLINE] }),

    one('the deadline of timeout does not hold the request for the file', [
      go([late(at_())], { own: { url: HELD } }),
    ], { feature: [binary(), DEADLINE] }),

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
      ], { ...APART, options: { 'allow.op': ops } })),

    one('a call is refused where allow.op, or the rules, name another operation alone', [
      fail([], { code: 'point_op_allow' }, { client: { options: { 'allow.op': ['other.load'] } } }),
      fail([], { code: 'rbac_denied' }, { client: { feature: [binary(), ruled('other.load')] } }),
    ]),

    one('allow.op lets a call through where it names its operations', [
      go([ask(), at_()]),
    ], { slot: { kind: 'action' }, options: { 'allow.op': ['#SLOTOP', '#LINKOP'] } }),

    ...[['the slot', ['link'], 'file'], ['the link', ['file'], 'link']].map(([name, allowed, lacks]) =>
      one('a rule of the operation of ' + name + ' holds the call', [
        fail([], { code: 'rbac_denied', has: ['"' + lacks + '"'] }),
      ], { ...APART, feature: [binary(), rules(allowed as string[])] })),

    one('a call that each rule lets through is made', [
      go([ask(), at_()]),
    ], { slot: { kind: 'action' }, feature: [binary(), rules(['file', 'link'])] }),

    one('where nothing goes without a rule, both operations of the slot have one', [
      ...['#SLOTOP', '#LINKOP'].map((op) =>
        fail([], { code: 'rbac_denied' }, { client: { feature: [binary(), ruled(op)] } })),
      go([ask(), at_()], { client: { feature: [binary(), ruled('#SLOTOP', '#LINKOP')] } }),
    ], APART),

    one('a link at an origin that the model declares is asked as the API is', [
      go([ask({}, { headers: { 'x-call': 'c1' } }), at_(undefined, { bare: false,
        headers: { 'x-call': 'c1', 'idempotency-key': null } })], {
        ctrl: { headers: { 'Idempotency-Key': 'mine', 'x-call': 'c1' } },
      }),
    ], { fact: { origins: ['#FAR'] } }),

    one('a link at an origin that the model does not declare is asked bare', [
      go([ask(), at_()]),
    ], { fact: { origins: ['#OTHER'] } }),

    one('a new link at an origin that the model declares is asked as the API is, after one that was not', [
      go([ask(), again(), ask({ url: '#OTHER/files/take?sig=#SIG2' }), at_(undefined, { to: 'other', bare: false })]),
    ], { fact: { origins: ['#OTHER'] } }),

    one('a link relative to the API is asked as the API is', [
      go([ask({ url: '/files/take?sig=#SIG1' }), at_(undefined, { to: 'api', url: '#API/files/take?sig=#SIG1' })]),
    ]),

    one('a header that a link states takes the place of the call\'s at the API', [
      go([ask({ url: '/files/take?sig=#SIG1', headers: { 'X-Call': 'of the link' } }, { headers: { 'x-call': 'of the call' } }),
        at_(undefined, { to: 'api', url: '#API/files/take?sig=#SIG1', headers: { 'x-call': 'of the link' },
          lacks: ['of the call'] })], { ctrl: { headers: { 'X-CALL': 'of the call' } } }),
    ], { fact: { headers: 'link.headers' } }),

    one('a header that a link needs can have a place of its own in the answer', [
      go([ask({ method: 'read' === way ? 'GET' : 'PUT' }),
        at_(undefined, { headers: { 'x-way': 'read' === way ? 'GET' : 'PUT' } })]),
    ], { fact: { method: 'link.method', headers: { 'X-Way': 'link.method' } } }),

    one('a link goes out as a browser reads its text', [
      go([ask({ url: UNTIDY }), at_(undefined, { url: TIDY })]),
    ]),

    one('a link that names its host alone takes no port of the API\'s', [
      go([ask({ url: '//#FARHOST/files/take?sig=#SIG1' }), at_(undefined, { url: at(1) })]),
    ], { origin: { api: 'https://api.example.test:8443' } }),

    one('a link relative to the path of its answer is asked for at each call', [
      { do: 'call', wire: [ask({ url: 'take.bin' })] },
      go([ask({ url: 'take.bin' }), at_(undefined, { to: 'api', op: 'file' })]),
      go([ask({ url: 'take.bin' }), at_(undefined, { to: 'api', op: 'file' })]),
    ], { slot: { kind: 'load' } }),

    one('a link relative to the path of its answer serves from the record of a create', [
      { do: 'call', wire: [ask({ url: 'take.bin' })] },
      go([at_(undefined, { to: 'api', op: 'file' })]),
    ], { slot: { kind: 'record' } }),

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

    one('a redirect that names its host alone takes no port of the link\'s', [
      go([ask(), at_({ status: 307, headers: { location: '//#OTHERHOST/take' } }),
        at_(undefined, { to: 'other', url: '#OTHER/take' })]),
    ], { origin: { far: 'https://files.example.test:8443' }, feature: [binary({ hosts: ['#FARHOST', '#OTHERHOST'] })] }),

    one('a redirect from one origin that the model declares to another keeps what the client sends to the API', [
      go([ask(), at_(elsewhere, { bare: false, headers: { cookie: '#ANY' } }),
        at_(undefined, { to: 'other', url: '#OTHER/take', bare: false, headers: { cookie: '#ANY' } })]),
    ], { fact: { origins: ['#FAR', '#OTHER'] }, feature: [binary({ hosts: ['#FARHOST', '#OTHERHOST'] })] }),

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

    one('a credential that a link states is sent there as it states it, and is in no error', [
      fail([ask({ headers: { Authorization: 'Bearer ' + REF } }), at_(refusal(500, 'no entry with ' + REF),
        { headers: { authorization: 'Bearer ' + REF } })], { status: 500, has: ['no entry with'] }),
    ], { fact: { headers: 'link.headers' }, secret: [REF] }),

    one('an error does not show where the answer at a link led', [
      fail([ask(), at_({ status: 409, headers: { location: '#OTHER/' + REF }, body: 'see #OTHER/' + REF })],
        { status: 409, has: ['see '] }),
    ], { feature: [binary({ attempts: 1 }), ...KEEPING], secret: [REF] }),

    one('a call that fails shows nothing of the file', [
      'read' === way ? fail([ask(), get({ ...file({ 'content-length': '99' }), body: TAKE })],
        { code: 'binary_truncated' }) :
        fail([ask(), send(refusal(500), { body: TAKE })], { status: 500 }, { source: TAKE }),
    ], { feature: [binary(), ...KEEPING], secret: SHOWN }),

    one('a header that a link states as a number is sent as its digits', [
      go([ask({ headers: { 'x-part': 7 } }), at_(undefined, { headers: { 'x-part': '7' } })]),
    ], { fact: { headers: 'link.headers' } }),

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

    one('validate checks no field of a call that uses the link of a record, since it asks nothing', [
      { do: 'call', wire: [{ ...ask(), res: { link: {}, record: { unlisted: 1 } } }] },
      go([at_()]),
    ], { slot: { kind: 'record' }, feature: [binary(), VALIDATE] }),

    one('validate asks of an action what its own route needs, and not what the plain operation does', [
      go([ask(), at_()]),
    ], { slot: { kind: 'action', ...('write' === way ? { method: 'POST' } : {}) }, feature: [binary(), VALIDATE] }),

    one('a request at a link that fails is sent again', [
      go([ask(), at_(refusal(503)), at_()]),
    ], { feature: [binary(), QUICK] }),

    one('the request for a link has a price, and the one for its file has none', [
      go([ask(), at_()]),
      fail([], { code: 'cost_budget' }),
    ], { slot: { kind: 'action' }, feature: [binary(), budget(1)] }),

    ...[['at an origin that the model declares counts', ['#FAR'], 4], ['at any other does not', [], 0]].map(
      ([name, origins, reported]) => one('a price that the answer for a file states ' + name, [
        go([ask(), at_(priced, { bare: 0 === reported })], { out: { kept: { cost: { total: { reported } } } } }),
      ], { fact: { origins }, feature: [binary(), { name: 'cost', active: true, price: 1, header: 'x-price' }] })),

    ...counted(bytes).map(([name, options, kept]) => one(name + ' counts a call once, as the slot\'s own operation', [
      go([ask(), at_()], { out: { kept: { [name]: kept } } }),
    ], { ...APART, feature: [binary(), { name, active: true, ...options }] })),

    one('audit holds a call whose file fails as one that failed, by the status of the far end', [
      go([ask(), at_(refusal(500))], { out: {
        err: { status: 500 }, kept: { audit: { records: [{ outcome: 'error', status: 500 }, null] } },
      } }),
    ], { feature: [binary(), { name: 'audit', active: true }] }),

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
const TYPED = { media: 'audio/slot', send: { headers: { 'Content-Type': 'audio/model' } } }

const TYPES: [string, any, any, string][] = [
  ['the link', TYPED, 'audio/link', 'audio/link'],
  ['the model', TYPED, null, 'audio/model'],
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

// What the operation that ends an upload takes, by what the model says of it.
const COMPLETES: [string, any, any][] = [
  ['its action, and each field that the answer states', { action: 'take_done', fields: { ref: 'part_id', tag: 'tag' } },
    { $action: 'take_done', ref: 'part-1', tag: null }],
  ['its action, where it takes no field', { action: 'take_done' }, { $action: 'take_done' }],
  ['a field alone, where it is no action', { fields: { ref: 'part_id' } }, { $action: null, ref: 'part-1' }],
  ['nothing, where it takes nothing', {}, '#ANY'],
]


const OWN_WRITES: Case[] = [

  write('a file is sent to the link that an operation answers, and nothing of the API goes with it', [
    step('write', [ask(), send()], { out: { info: { status: 200, size: SIZE, etag: ETAG }, record: { link: null } } }),
  ], { slot: { kind: 'action' } }),

  write('the answer of a load is the record of the entity, and its link takes the next file', [
    step('write', [ask(), send()], { out: { record: { link: { href: at(1) } } } }),
    step('write', [send()]),
  ], { slot: { kind: 'load' } }),

  write('a write by the link of a load is an update of its slot, and a rule of that holds it', [
    failing('write', [], { code: 'rbac_denied', has: ['"file"'] }, { client: { feature: [binary(), rules(['link'])] } }),
    step('write', [ask(), send()], { client: { feature: [binary(), rules(['file', 'link']),
      { name: 'metrics', active: true }] }, out: { kept: { metrics: { ops: {
      '#SLOTOP': { count: 1, ok: 1, via: { link: 1 } }, '#LINKOP': null } } } } }),
  ], { slot: { kind: 'load' } }),

  write('a text is sent as its UTF-8 bytes', [
    step('write', [ask(), send(stored(), { body: 'h\u00e9llo' })], {
      source: 'h\u00e9llo', out: { info: { size: 6 } },
    }),
  ]),

  write('an empty file is sent', [
    step('write', [ask(), send(stored(), { body: '' })], { source: '', out: { info: { size: 0 } } }),
  ]),

  write('a file is sent without a word of what a read would ask', [
    step('write', [ask(), send(stored(), { headers: { accept: null, 'accept-encoding': null, range: null } })]),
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
    step('write', [ask({ fields: { ...FIELDS, file: 'left out' } }),
      form(FILE_FORM, stored(), { lacks: ['left out'] })], { source: 'take five' }),
  ], FORM),

  write('a field that a link states as a number is sent as its digits', [
    step('write', [ask({ fields: { key: 'take/1', part: 7 } }),
      form(['name="key"', 'take/1', 'name="part"', '\r\n\r\n7\r\n', 'name="file"'])], { source: 'take five' }),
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

  write('link() completes nothing, and says what does', [
    { do: 'link', wire: [ask({ part: 'part-1' })], out: { link: { url: at(1), complete: '#ANY' } } },
  ], COMPLETED),

  ...COMPLETES.map(([name, complete, given]) => write('link() gives what ends the upload: ' + name, [
    { do: 'link', wire: [{ ...ask(), res: { link: {}, record: { part_id: 'part-1' } } }],
      out: { link: { complete: given } } },
  ], { fact: { complete: { op: 'update', ...complete } } })),

  write('link() gives nothing that ends an upload where the model names no operation for it', [
    { do: 'link', wire: [ask({ part: 'part-1' })], out: { link: { complete: null } } },
  ]),

  read('link() gives nothing that ends an upload with a link to read by, whatever the model says', [
    { do: 'link', wire: [ask({ part: 'part-1' })], out: { link: { complete: null } } },
  ], { fact: { complete: { op: 'update', action: 'take_done' } } }),

  write('a completion that fails is the error of the call', [
    step('write', [ask({ part: 'part-1' }), send(), ending('part-1', { status: 409 })], {
      out: { err: { code: 'request_status', status: 409 }, record: { title: null } },
    }),
  ], COMPLETED),

  ...([['of another record', { record: { id: 'p2', title: 'other' } }],
    ['without an id', { record: { id: null, title: 'none' } }], ['without a body', { status: 204 }],
  ] as [string, any][]).map(([name, res]) => write('the answer of a completion ' + name + ' is not the record', [
    step('write', [ask({ part: 'part-1' }), send(), ending('part-1', res)], { out: { record: { title: null } } }),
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


// A slot that an operation writes too takes a file up to a size by that. The operation
// states the type of the file, for its link as well.
const BY_SLOT = { headers: { 'content-type': '#ANY' } }

const BESIDE: Case[] = [

  write('a file of the size that the operation takes goes to it', [
    step('write', [{ req: { to: 'api', op: 'direct', body: {} }, res: { status: 204 } }]),
  ], { slot: { direct: SIZE } }),

  write('a larger file goes by the link', [
    step('write', [ask(), send(stored(), BY_SLOT)]),
  ], { slot: { direct: SIZE - 1 } }),

  write('a file of any size goes to the operation where the binary feature is off', [
    step('write', [{ req: { to: 'api', op: 'direct', body: {} }, res: { status: 204 } }]),
  ], { slot: { direct: SIZE - 1 }, feature: [binary({ active: false })] }),

  write('a text is measured by its bytes', [
    step('write', [{ req: { to: 'api', op: 'direct', body: '\u20ac\u20ac' }, res: { status: 204 } }],
      { source: '\u20ac\u20ac' }),
  ], { slot: { direct: 6 } }),

  write('a text of more bytes than letters goes by the link', [
    step('write', [ask(), send(stored(), { ...BY_SLOT, body: '\u20ac\u20ac' })], { source: '\u20ac\u20ac' }),
  ], { slot: { direct: 5 } }),

]


// A token of an upload session, as a program that has kept one may give it to any slot.
const TOKEN = { binary$: 'session', entity: 'other', slot: '', dialect: 'tus', match: {}, size: 9, offset: 3 }

const WRONG_WAY: Case[] = [

  read('one key that names a slot and its link lets a call through, and the call is counted once under it', [
    step('read', [ask(), get()], { out: { kept: { metrics: { ops: { '#SLOTOP': { count: 1, ok: 1 } } } } } }),
  ], { slot: { kind: 'action', apart: false }, options: { 'allow.op': ['#SLOTOP'] },
    feature: [binary(), ruled('#SLOTOP'), { name: 'metrics', active: true }] }),

  ...WAYS.map((way) => kase(way, 'link() gives all that a link of the caller\'s own needs', [
    { do: 'link', wire: [ask()] },
    step(way, [leg(way)], { own: {} }),
  ])),

  read('a slot that a link only reads is not written, nor by a token', [
    failing('write', [], { code: 'binary_slot_direction' }),
    failing('write', [], { code: 'binary_slot_direction' }, { token: { ...TOKEN, url: at(1) } }),
  ]),

  write('a slot that is not written in an upload session takes no token of one', [
    failing('write', [], { code: 'binary_resume_invalid', has: ['not written in an upload session'] },
      { token: { ...TOKEN, url: at(1) } }),
  ]),

  write('a slot that a link only writes is not read', [
    failing('read', [], { code: 'binary_slot_direction' }),
  ]),

  ...WAYS.map((way) => kase(way, 'without the feature a call names what it needs', [
    failing(way, [], { code: 'binary_feature_inactive', has: ['indirect plugin'] }),
    { do: 'link', wire: [], out: { err: { code: 'binary_feature_inactive', has: ['indirect plugin'] } } },
    { do: 'call', wire: [ask()], out: { record: { link: { href: at(1) } } } },
  ], { feature: [binary({ active: false })] })),

]


// A link that the caller holds, with no operation behind it.
const HELD = '#FAR/files/mine?sig=#SIG7'

const own = (way: Way, name: string, given: any, wire: any[], err?: any, { over, ...more }: any = {}): Case =>
  kase(way, 'a link of the caller\'s own: ' + name, [
    { ...(null == err ? step(way, wire) : failing(way, wire, err)), own: { url: HELD, ...given }, ...over },
  ], more)

// A mock in place of the network, which holds the entity's record and a file in the slot.
const mock = (type?: string, record?: any): any => ({ name: 'test', active: true,
  ...(null == type ? {} : { file: { type, body: {} } }), ...(null == record ? {} : { record }) })

const OWN_LINKS: Case[] = [

  own('read', 'a file is read at it, and no operation is called', { headers: { 'X-Ref': 'r1' } },
    [get(file(), { headers: { 'x-ref': 'r1' } })]),

  own('read', 'a file is read by a GET, whatever one is written by', { method: 'PUT' }, [get()]),

  own('read', 'its type is held', { type: 'audio/wav' }, [get()], { code: 'binary_type_unexpected' }),

  own('read', 'its digest is held', { digest: WRONG }, [get()], { code: 'binary_digest_mismatch' },
    { plugin: ['digest'] }),

  own('read', 'its digest verifies the file', { digest: hashed('sha256', 'hex') }, [get()], undefined,
    { plugin: ['digest'], over: { out: { bytes: {}, info: { digest: { verified: true } } } } }),

  own('write', 'a file is sent to it as it says', { method: 'post', type: 'audio/wav', headers: { 'X-Ref': 'r1' } },
    [send(stored(), { method: 'POST', headers: { 'content-type': 'audio/wav', 'x-ref': 'r1' } })], undefined,
    { over: { out: { info: { status: 200, size: SIZE, etag: ETAG } } } }),

  own('write', 'a file is sent to it by a PUT, as bytes', {}, [send()]),

  own('write', 'it takes no file by a GET', { method: 'GET' }, [],
    { code: 'binary_link_refused', has: ['it is for a GET'] }),

  ...WAYS.flatMap((way) => [

    own(way, 'a part that is an empty text is none', { method: '', type: '', digest: '', expires: '' }, [leg(way)]),

    own(way, 'an end that is past refuses it', { expires: { in: -1 } }, [], { code: 'binary_link_expired' }),

    own(way, 'an end that is near does not', { expires: { in: 5 } }, [leg(way)]),

    ...AGAIN.slice(0, 5).concat([[500, 'binary_link_failed']]).map(([status, code]) =>
      own(way, 'an answer of ' + status + ' is final', {}, [leg(way, refusal(status, 'gone: ' + HELD))],
        { code, status, has: [': direct: ', 'gone: '] })),

    ...REFUSED_URLS.map(([name, url, why, options]) =>
      own(way, 'one ' + name + ' is refused', { url }, [], { code: 'binary_link_refused', has: [why] },
        { feature: [binary(options)] })),

    kase(way, 'a link of the caller\'s own: at the API it is asked as the API is', [
      { do: 'call', wire: [ask()] },
      { ...step(way, [leg(way, undefined, { to: 'api', op: 'file' })]), own: { url: '#API/files/mine?sig=#SIG7' } },
    ]),

    own(way, 'relative, it is one of the API\'s', { url: '/files/mine' },
      [leg(way, undefined, { to: 'api', url: '#API/files/mine' })]),

    own(way, 'it goes out as a browser reads its text', { url: UNTIDY }, [leg(way, undefined, { url: TIDY })]),

    own(way, 'allow.op holds it as it holds direct()', {}, [], { has: [': direct: operation not allowed by'] },
      { options: { 'allow.op': ['#SLOTOP', '#LINKOP', 'load', 'update'] } }),

    own(way, 'allow.method holds it', {}, [], { code: 'spec_method_allow' },
      { options: { 'allow.method': ['PATCH'] } }),

    own(way, way + ': false refuses it', {}, [], { code: 'binary_denied' }, { feature: [binary({ [way]: false })] }),

    ...['ifMatch', 'ifNoneMatch'].map((name) => own(way, name + ' has no request to go with', {}, [],
      { code: 'binary_link_refused', has: [name] }, { over: { opts: { [name]: '"r1"' } } })),

    own(way, 'without the feature it names what it needs', {}, [],
      { code: 'binary_feature_inactive', has: ['indirect plugin'] }, { feature: [binary({ active: false })] }),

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

  read('in test mode a record has a link where the slot holds a file', [
    { do: 'call', out: { record: { link: { href: '#ANY' } } } },
    step('read', []),
  ], { slot: { kind: 'load' }, feature: [binary(), mock('audio/wav')] }),

  read('in test mode a record has no link where the slot holds nothing', [
    { do: 'call', out: { record: { link: null } } },
    failing('read', [], { code: 'binary_link_missing' }),
  ], { slot: { kind: 'load' }, feature: [binary(), mock()] }),

  read('in test mode a record has no link that opens an upload session for a slot that is read', [
    { do: 'call', out: { record: { link: null } } },
  ], { slot: { kind: 'load' }, fact: { session: 'tus' }, feature: [binary(), mock('audio/wav')] }),

  read('in test mode a record keeps the link that it states, and the slot\'s file is read there', [
    { do: 'call', out: { record: { link: { href: HELD } } } },
    step('read', []),
  ], { slot: { kind: 'load' }, feature: [binary(), mock('audio/wav', { link: { href: HELD } })] }),

  write('in test mode a record has no link of a kind that the SDK does not know', [
    { do: 'call', out: { record: { link: { href: '#ANY', part: null } } } },
  ], { slot: { kind: 'load' }, fact: [{ url: 'link.part', session: 'offset' }, { url: 'link.href' }],
    feature: [binary(), mock()] }),

  write('in test mode the link of a form states a field of it, and takes no form without the file', [
    { do: 'link', out: { link: { method: 'POST', fields: { key: '#ANY' }, file: 'file' } } },
    { ...failing('write', [], { status: 400 }, { source: '--x--' }),
      own: { headers: { 'content-type': 'multipart/form-data; boundary=x' } } },
  ], { ...FORM, feature: [binary(), mock()] }),

  write('in test mode the operation that completes a write is given what it takes', [
    { do: 'link', wire: [], out: { link: { complete: '#ANY' } } },
    step('write', [], { out: { info: { size: SIZE } } }),
  ], { ...COMPLETED, feature: [binary(), mock()] }),

  write('in test mode the file that a link takes is the one that is read', [
    step('write', [], { source: 'another take', out: { info: { size: 12 } } }),
    { do: 'bytes', out: { bytes: 'another take' } },
  ], { feature: [binary(), mock()], fact: [{ url: 'link.put', dir: 'write' }, { url: 'link.get', dir: 'read' }] }),

  ...[['file', undefined], ['the name that the model gives', { file: 'document' }]].map(([name, sent]) =>
    write('in test mode a form is kept as its file, which it holds as ' + name, [
      step('write', [], { source: 'another take' }),
      { do: 'bytes', out: { bytes: 'another take' } },
    ], { slot: { form: true }, feature: [binary(), mock()], fact: [
      { url: 'link.put', dir: 'write', fields: 'link.fields', ...(null == sent ? {} : { send: sent }) },
      { url: 'link.get', dir: 'read' },
    ] })),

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


// A file that no session takes in one append of CHUNK bytes, nor in whole ones.
const LARGE = 700000

const CHUNK = 327680

const BYTES = contents(LARGE)

const chunked = (session: any = {}, more: any = {}): any => binary({ session: { chunk: CHUNK, ...session }, ...more })

const ONCE = { feature: [chunked({ attempts: 1 })] }

// What a token says of the bytes that its session has.
const upTo = (offset: number): any =>
  ({ offset, sha256: createHash('sha256').update(BYTES.subarray(0, offset)).digest('base64') })

// The far end's own record of the file, which is never the entity's.
const ITEM = { id: 'far-1', title: 'held elsewhere' }

const json = (status: number, body: any, headers: any = {}): any =>
  ({ status, headers: { 'content-type': 'application/json', ...headers }, body: { json: body } })

// An answer with other headers, where null takes one out.
const saying = (res: any, headers: any): any => ({ ...res, headers: without({ ...res.headers, ...headers }) })


// What a session is asked in its dialect, and what it answers.
type Dialect = {
  // Each append but the last holds a whole number of these bytes.
  share: number
  // A read of how much it has, an append of the bytes from one offset up to
  // another, and the request that ends it.
  read: (size: number) => any
  append: (from: number, to: number, size: number) => any
  end: any
  // The answers to a read and to an append of one that has a part of the file, of
  // one that has all of it, and of one that has been ended.
  has: (offset: number, size: number) => any
  takes: (offset: number, size: number) => any
  whole: (size: number) => any
  done: (size: number) => any
  ended: any
  // What info() says of a file whose last append was answered so.
  info: any
}

const TUS = { 'tus-resumable': '1.0.0' }

const IETF = { 'upload-draft-interop-version': '11' }

const tusAt = (status: number, offset: number, size?: number): any => ({ status, headers: without({ ...TUS,
  'upload-offset': String(offset), 'upload-length': null == size ? null : String(size) }) })

const ietfAt = (offset: number, complete = false): any => ({ status: 204, headers: { ...IETF,
  'upload-offset': String(offset), 'upload-complete': complete ? '?1' : '?0' } })

const googleAt = (offset: number): any =>
  ({ status: 308, headers: 0 === offset ? {} : { range: 'bytes=0-' + (offset - 1) } })

const graphAt = (status: number, ranges: any): any =>
  json(status, { expirationDateTime: { in: 7200 }, nextExpectedRanges: ranges })

const ranged = (from: number, to: number, size: number): any => ({ method: 'PUT', headers: { 'content-type': OCTETS,
  'content-range': 'bytes ' + (from === to ? '*' : from + '-' + (to - 1)) + '/' + size } })

const DIALECTS: Record<string, Dialect> = {

  tus: {
    share: 1,
    read: () => ({ method: 'HEAD', headers: TUS }),
    append: (from) => ({ method: 'PATCH',
      headers: { ...TUS, 'content-type': 'application/offset+octet-stream', 'upload-offset': String(from) } }),
    end: { method: 'DELETE', headers: TUS },
    has: (offset, size) => tusAt(200, offset, size),
    takes: (offset) => tusAt(204, offset),
    whole: (size) => tusAt(200, size, size),
    done: (size) => tusAt(204, size),
    ended: { status: 204, headers: TUS },
    info: { status: 204, answer: null },
  },

  ietf: {
    share: 1,
    read: () => ({ method: 'HEAD', headers: IETF }),
    append: (from, to, size) => ({ method: 'PATCH', headers: { ...IETF, 'content-type': 'application/partial-upload',
      'upload-offset': String(from), 'upload-complete': to === size ? '?1' : '?0' } }),
    end: { method: 'DELETE', headers: IETF },
    has: (offset) => ietfAt(offset),
    takes: (offset) => ietfAt(offset),
    whole: (size) => ietfAt(size, true),
    done: (size) => json(200, ITEM, { ...ietfAt(size, true).headers, etag: ETAG }),
    ended: { status: 204, headers: IETF },
    info: { status: 200, etag: ETAG, answer: ITEM },
  },

  google: {
    share: 262144,
    read: (size) => ({ method: 'PUT', headers: { 'content-length': '0', 'content-range': 'bytes */' + size } }),
    append: ranged,
    end: { method: 'DELETE', headers: { 'content-length': '0' } },
    has: (offset) => googleAt(offset),
    takes: (offset) => googleAt(offset),
    whole: () => json(200, ITEM, { etag: ETAG }),
    done: () => json(200, ITEM, { etag: ETAG }),
    ended: { status: 499 },
    info: { status: 200, etag: ETAG, answer: ITEM },
  },

  // The URL of one that has the whole file is gone.
  graph: {
    share: 327680,
    read: () => ({ method: 'GET' }),
    append: ranged,
    end: { method: 'DELETE' },
    has: (offset, size) => graphAt(200, offset === size ? [] : [offset + '-']),
    takes: (offset, size) => graphAt(202, offset === size ? [] : [offset + '-']),
    whole: () => refusal(404, 'itemNotFound'),
    done: () => json(201, ITEM),
    ended: { status: 204 },
    info: { status: 201, answer: ITEM },
  },

}


const failure = (status: number, ...has: string[]): any => ({ code: 'binary_link_failed', status, has })

const conflict = (...has: string[]): any => ({ code: 'binary_session_conflict', status: 409, has })

const invalid = (...has: string[]): any => ({ code: 'binary_resume_invalid', has })

// A session that is no more: whether it may have the file is told by what was sent to it.
const gone = (status: number, sent = false): any =>
  ({ code: 'binary_session_expired', status, [sent ? 'has' : 'lacks']: ['may have arrived'] })


// The parts of a conversation in one dialect about a file of a size. `share` is how
// much of it an append of CHUNK bytes holds there: a file of LARGE goes in three.
const talk = (session: string, size = LARGE) => {
  const d = DIALECTS[session]
  const share = CHUNK - CHUNK % d.share

  const reads = (offset = 0, res: any = d.has(offset, size)): any => ({ req: { to: 'far', ...d.read(size) }, res })
  const append = (from: number, to: number, res?: any, body: any = { from, size: to - from }): any =>
    ({ req: { to: 'far', ...d.append(from, to, size), body },
      res: res ?? (to === size ? d.done(size) : d.takes(to, size)) })
  const appends = (from = 0, chunk = share): any[] => from >= size ? [] :
    [append(from, Math.min(from + chunk, size)), ...appends(from + chunk, chunk)]
  const [first, second, last] = [0, 1, 2].map((n) => (res?: any): any =>
    append(n * share, Math.min((n + 1) * share, size), res))
  const ends = (res: any = d.ended): any => ({ req: { to: 'far', ...d.end }, res })

  const one = (name: string, steps: any[], { slot, ...over }: any = {}): Case => ({ name: session + ': ' + name,
    slot: { way: 'write', session, ...slot }, feature: [chunked()], file: { size: LARGE }, steps, ...over })
  const put = (wire: any[], over: any = {}): any => ({ do: 'put', wire, ...over })
  const fail = (wire: any[], err: any, { out, ...over }: any = {}): any => put(wire, { ...over, out: { err, ...out } })
  const abort = (wire: any[], over: any = {}): any => ({ do: 'abort', token: {}, wire, ...over })

  // An upload that ends at its second append, and one that goes on by its token.
  const stopped = (link?: any, over?: any): any =>
    fail([ask(link), reads(), first(), second(refusal(500, 'not today'))], failure(500, 'not today'),
      { out: { token: upTo(share) }, ...over })
  const goesOn = (over: any = {}): any => put([reads(share), second(), last()], { token: {}, ...over })

  // A session, handed out as the nth link, that has bytes which this call did not
  // send: of their file nothing is known.
  const begun = (n = 1): any => fail([ask(), reads(share)], conflict('held ' + share + ' bytes', 'token()', 'resume',
    'client.binary.abort()'), { out: { token: { offset: share, size: LARGE, url: at(n), sha256: null } } })

  return { d, share, reads, append, appends, first, second, last, ends, one, put, fail, abort, stopped, goesOn, begun }
}

type Talk = ReturnType<typeof talk>

// Requests with more headers on each, or more to say of each.
const each = (wire: any[], headers: any, req: any = {}): any[] =>
  wire.map((it) => ({ ...it, req: { ...it.req, ...req, headers: { ...it.req.headers, ...headers } } }))


// What is no token of an upload session, or has a URL that none has, with what the
// error says of it.
const NO_TOKENS: [any, string][] = [
  ['token', 'not an upload session'],
  [['token'], 'not an upload session'],
  [{ binary$: null }, 'not an upload session'],
  [{ binary$: 'partial' }, 'not an upload session'],
  [{ url: null }, 'http or https'],
  [{ url: 'take' }, 'http or https'],
  [{ url: 'file:///take' }, 'http or https'],
  [{ url: 'https://user:pw@#FARHOST/files/take' }, 'a user name'],
]

// A token that does not go with the upload it is given to: one of an entity that is
// itself a session, then one of another place, and one whose numbers are none.
const STRAY_TOKENS: [any, string][] = [
  [{ slot: null }, 'resume()'],
  [{ entity: 'other' }, 'another entity or slot'],
  [{ slot: 'other' }, 'another entity or slot'],
  [{ dialect: 'other' }, 'another kind'],
  [{ match: { id: 'p2' } }, 'another record'],
  [{ match: null }, 'another record'],
  [{ offset: 1.5 }, 'no whole offset'],
  [{ offset: -1 }, 'no whole offset'],
  [{ offset: LARGE + 1 }, 'no whole offset'],
  [{ size: null }, 'no whole offset'],
  [{ sha256: 'x' }, 'no SHA-256'],
]

// One by which no session is ended.
const UNENDED_TOKENS: [any, string][] = [
  [{ slot: null }, 'remove()'],
  [{ entity: 'other' }, 'of no slot'],
  [{ slot: 'other' }, 'of no slot'],
  [{ dialect: 'other' }, 'of no slot'],
]


// Of a slot that is written in a session of the mock's, and read by a link to its file.
const MOCK_FACTS = [{ url: 'link.put', dir: 'write' }, { url: 'link.get', dir: 'read', session: null }]


// What each dialect is held to.
const spoken = (session: string): Case[] => {
  const { d, share, reads, appends, first, second, last, ends, one, put, fail, abort, stopped, goesOn, begun } =
    talk(session)
  const DONE = { info: { size: LARGE, ...d.info }, token: null }
  const FINISHED = { token: null, record: { title: 'finished' } }
  const upload = (): any[] => [ask({ part: 'part-1' }), reads(), first(), second(), last()]
  const [asks, moves] = [d.read(LARGE).method, d.append(0, 1, LARGE).method]
  const barred = (wire: any[], method: string, allowed: string[]): any =>
    fail(wire, { code: 'spec_method_allow', has: ['"' + method + '"'] },
      { client: { options: { 'allow.method': ['POST', ...allowed] } } })
  return [

    one('a file goes in appends after a read of what the session has, and nothing of the API goes with it', [
      put([ask(), reads(), first(), second(), last()], { out: { ...DONE, record: { title: null } } }),
    ]),

    one('a file that fits one append goes in one', [
      put([ask(), reads(), ...appends(0, LARGE)], { out: DONE }),
    ], { feature: [binary()] }),

    one('an append that is refused is sent again from what the session has', [
      put([ask(), reads(), first(refusal(400)), reads(), first(refusal(409)), reads(), first(), second(refusal(416)),
        reads(share), second(refusal(500)), reads(share), second(), last(refusal(503)), reads(2 * share), last()],
        { out: DONE }),
    ]),

    one('bytes that the session took are not sent again where no answer comes', [
      put([ask(), reads(), first(), second({ lost: true }), reads(2 * share), last()], { out: DONE }),
    ]),

    one('a session that is gone ends the call, leaves no token, and no other is asked for', [
      fail([ask(), reads(0, refusal(404))], gone(404), { out: { token: null } }),
      fail([ask(), reads(), first(), second(refusal(410))], gone(410), { out: { token: null } }),
    ]),

    one('a session that is handed out with bytes in it is refused, and goes on by the token where the caller says so', [
      begun(), goesOn({ out: DONE }),
    ]),

    one('a session that is handed out with bytes in it is ended by the token where the caller says so', [
      begun(), abort([ends()], { out: { token: null } }),
    ]),

    one('a session that is handed out with a whole file in it is refused, and leaves no token', [
      fail([ask(), reads(LARGE)], conflict('before this call'), { out: { token: null } }),
    ]),

    one('an upload that fails leaves a token, and another client goes on by it and asks the API for nothing', [
      stopped({ expires: { in: 3600 } }, { out: { info: null, token: { binary$: 'session', dialect: session,
        entity: '#ANY', match: '#ANY', url: at(1), size: LARGE, ...upTo(share),
        expires: { in: 'graph' === session ? 7200 : 3600 } } } }),
      goesOn({ client: 'new', out: DONE }),
    ], { ...ONCE, ...UNTIL }),

    one('no upload goes on by what is no token, nor by a token that is not one of its own', [
      begun(),
      ...[...NO_TOKENS, ...STRAY_TOKENS].map(([token, why]) => fail([], invalid(why), { token })),
    ]),

    one('the operation that completes a write is called once the session has the file', [
      put([...upload(), ending('part-1')], { out: { ...DONE, ...FINISHED } }),
    ], COMPLETED),

    one('an upload that fails completes nothing, and one that goes on completes by its token', [
      stopped({ part: 'part-1' }),
      put([reads(share), second(), last(), ending('part-1')], { client: 'new', token: {}, out: FINISHED }),
    ], { ...ONCE, ...COMPLETED }),

    one('a completion that fails leaves a token by which it is called again', [
      fail([...upload(), ending('part-1', { status: 409 })], { code: 'request_status', status: 409 },
        { out: { token: upTo(LARGE), record: { title: null } } }),
      'graph' === session ? fail([reads(LARGE, d.whole(LARGE))], gone(404, true), { token: {}, out: { token: null } }) :
        put([reads(LARGE, d.whole(LARGE)), ending('part-1')], { token: {}, out: FINISHED }),
    ], COMPLETED),

    one('a file that the slot\'s own operation takes goes to it, but where a token is given', [
      put([{ req: { to: 'api', op: 'direct', body: { size: 5000 } }, res: { status: 204 } }],
        { source: { size: 5000 } }),
      stopped(),
      fail([talk(session, 5000).reads(share, d.has(share, LARGE))], invalid('sizes differ'),
        { token: {}, source: { size: 5000 } }),
      goesOn(),
    ], { ...ONCE, slot: { direct: 5000 } }),

    one('allow.method holds each request, and lets a HEAD through where it lets a GET', [
      put([ask(), reads(), first(), second(), last()]),
      ...(asks === moves ? [barred([ask()], asks, [])] :
        [barred([ask()], asks, [moves]), barred([ask(), reads()], moves, [asks])]),
    ], { slot: { method: 'POST' }, options: { 'allow.method': ['POST', moves, 'HEAD' === asks ? 'GET' : asks] } }),

    one('in test mode a file goes in a session of the mock\'s, and is the one that is read', [
      put([], { out: { token: null, info: { size: LARGE, status: d.info.status,
        answer: ['google', 'graph'].includes(session) ? { id: 'p1' } : null } } }),
      { do: 'bytes', out: { bytes: {} } },
    ], { feature: [chunked(), mock()], fact: MOCK_FACTS }),

    one('in test mode a session of the mock\'s takes one file, and that in a session alone', [
      { do: 'link', out: { link: { url: '#ANY', session, expires: '#ANY' } } },
      fail([], { status: 403 }, { own: {} }),
      put([], { own: { session } }),
      fail([], 'graph' === session ? gone(404) : conflict('before this call'), { own: { session } }),
      { do: 'link', out: { link: { url: '#ANY', session } } },
      put([], { own: { session } }),
      fail([], gone(404), { own: { url: HELD, session } }),
    ], { feature: [chunked(), mock()], ...UNTIL }),

    one('in test mode a session that abort() has ended is gone', [
      { do: 'link', out: { link: { url: '#ANY', session } } },
      abort([], { token: { ...TOKEN, entity: 'link', dialect: session } }),
      fail([], gone(404), { own: { session } }),
    ], { feature: [chunked(), mock()] }),

  ]
}


// Rules that some dialects have in common, each by its own answers.
const alike = (t: Talk, session: string) => {
  const { d, share, reads, append, appends, first, second, last, one, put, fail } = t
  const small = talk(session, 6)
  const DONE = { info: { size: LARGE, ...d.info }, token: null }
  // What a read of the session shows to be there is as good as an answer that says so.
  const FOUND = { info: { size: LARGE, status: 'ietf' === session ? 204 : 200 }, token: null }
  return {

    partly: (taken: number): Case => one('an append that the session took a part of goes on from there', [
      put([ask(), reads(), first(d.takes(taken, LARGE)), ...appends(taken)], { out: DONE }),
    ]),

    unread: (answers: any[], ...again: any[]): Case[] => [

      one('a session that does not say how much it has is given up on before an append', answers.map((res) =>
        fail([ask(), reads(0, res)], conflict(), { out: { token: null } }))),

      one('an append is as good as lost where its answer does not say how far it got', again.map((res) =>
        put([ask(), reads(), first(), second(res), reads(2 * share), last()], { out: DONE }))),

    ],

    sizes: (name: string, chunk: number, large: number, least: number, few: number): Case[] => [

      one('appends hold ' + name, [
        put([ask(), reads(), ...appends(0, large)], { out: DONE }),
        put([ask(), talk(session, few).reads(), ...talk(session, few).appends(0, least)],
          { opts: { chunk: 1 }, source: { size: few }, out: { info: { size: few } } }),
      ], { feature: [binary({ session: { chunk } })] }),

    ],

    found: (): Case => one('an upload whose last answer is lost is done where the session says so', [
      put([ask(), reads(), first(), second(), last({ lost: true }), reads(LARGE, d.whole(LARGE))], { out: FOUND }),
    ]),

    early: (res: any): Case => one('a session that calls itself complete before the last byte is given up on', [
      fail([ask(), reads(), first(res)], conflict('before its last byte')),
    ]),

    unconfirmed: (): Case => one('a session that has the whole file and does not call itself complete is read again', [
      put([ask(), reads(), first(), second(), last(d.takes(LARGE, LARGE)), reads(LARGE, d.whole(LARGE))],
        { out: FOUND }),
      fail([ask(), reads(), first(), second(), last(d.takes(LARGE, LARGE)), reads(LARGE)],
        conflict('did not confirm the upload complete')),
    ]),

    answered: (): Case[] => [

      one('the JSON of the last answer is data where its type says so, or where it has none', [
        ...[['application/problem+json', ITEM], [null, ITEM], ['text/plain', null]].map(([type, answer]) =>
          put([ask(), small.reads(), small.append(0, 6, saying(d.done(6), { 'content-type': type }))],
            { source: { size: 6 }, out: { info: { answer } } })),
        put([ask(), small.reads(), small.append(0, 6, { ...d.done(6), body: 'fine' })],
          { source: { size: 6 }, out: { info: { answer: null } } }),
      ]),

      one('of an answer no more than 64 KiB are read', [
        ...[[60000, ITEM], [70000, null]].map(([pad, answer]) =>
          put([ask(), small.reads(), small.append(0, 6, { ...d.done(6), body: { json: ITEM, pad } })],
            { source: { size: 6 }, out: { info: { size: 6, answer } } })),
      ]),

    ],

    // The last bytes went to the session, and it says that it has them and no more.
    told: (): Case => one('a session that has the whole file is told that this is all by an append of no bytes', [
      put([ask(), reads(), first(), second(), last(refusal(500)), reads(LARGE), append(LARGE, LARGE)], { out: DONE }),
      fail([ask(), reads(), first(), second(), last(refusal(500)), reads(LARGE), append(LARGE, LARGE, refusal(404))],
        gone(404, true), { out: { token: null } }),
    ]),

    empty: (wire: any[], info: any = {}): Case[] => [

      one('an empty file is there once the session says so', [
        put([ask(), ...wire], { source: '', out: { info: { size: 0, ...info }, token: null } }),
      ]),

      one('in test mode an empty file is there once the session says so', [
        put([], { source: '', out: { info: { size: 0, status: 200 }, token: null } }),
        { do: 'bytes', out: { bytes: '' } },
      ], { feature: [chunked(), mock()], fact: MOCK_FACTS }),

    ],

  }
}


const WHOLE_SHARES = 'as many whole shares as the chunk option says, and at least one'

// Headers that state no offset within the file, and one that states no size.
const UNSTATED = [...[null, '', 'x', '-1', '1.5', '9'.repeat(20), String(LARGE + 1)].map((offset) =>
  ({ 'upload-offset': offset })), { 'upload-length': '9'.repeat(20) }]


const tus = (t: Talk): Case[] => {
  const { d, reads, first, one, fail } = t
  const { partly, unread, sizes, found, empty } = alike(t, 'tus')
  const nothing = talk('tus', 0)
  return [

    partly(1000),

    ...unread(UNSTATED.map((headers) => saying(d.has(0, LARGE), headers)),
      saying(d.takes(0, LARGE), { 'upload-offset': '9'.repeat(20) })),

    one('a session that does not say how far an append got is given up on', [
      fail([ask(), reads(), first(saying(d.takes(0, LARGE), { 'upload-offset': null }))],
        conflict('without the offset'), { out: { token: { offset: 0 } } }),
    ]),

    ...sizes('as many bytes as the chunk option says', 300001, 300001, 1, 3),

    found(),

    ...empty([nothing.reads()], { status: 200 }),

    one('a session of another size than the file is refused before an append', [
      fail([ask(), reads(0, d.has(0, LARGE + 5))], { code: 'binary_source_refused', has: ['do not agree'] },
        { out: { token: null } }),
    ]),

    one('the size that a session states is that of its token', [
      fail([ask(), reads(1000, d.has(1000, LARGE + 5))], conflict('held 1000 bytes'),
        { out: { token: { size: LARGE + 5 } } }),
      fail([reads(1000, d.has(1000, LARGE + 5))], invalid('sizes differ'), { token: {} }),
    ]),

  ]
}


const ietf = (t: Talk): Case[] => {
  const { d, share, reads, appends, first, second, last, one, put, fail } = t
  const { partly, unread, sizes, found, early, unconfirmed, answered, told, empty } = alike(t, 'ietf')
  const nothing = talk('ietf', 0)
  const small = talk('ietf', 6)
  const DONE = { info: { size: LARGE, ...d.info }, token: null }
  const limited = (limit: string, res: any): any => saying(res, { 'upload-limit': limit })
  return [

    partly(1000),

    ...unread(UNSTATED.map((headers) => saying(d.has(0, LARGE), headers)),
      saying(d.takes(0, LARGE), { 'upload-offset': '9'.repeat(20) })),

    one('an answer that says only that the upload is not complete took the whole append', [
      put([ask(), reads(), first(saying(d.takes(0, LARGE), { 'upload-offset': null })), second(), last()]),
    ]),

    ...sizes('as many bytes as the chunk option says', 300001, 300001, 1, 3),

    one('no append is larger than the limit that the session states', [
      put([ask(), reads(0, limited('max-size=1000000, max-append-size=250000;x=1', d.has(0, LARGE))),
        ...appends(0, 250000)]),
    ]),

    one('a session whose limit is below a kibibyte takes a file that fits it, and no other', [
      fail([ask(), reads(0, limited('max-append-size=1023', d.has(0, LARGE)))],
        conflict('limits an append to 1023 bytes')),
      put([ask(), small.reads(0, limited('max-append-size=6', d.has(0, 6))), small.append(0, 6)],
        { source: { size: 6 } }),
    ]),

    one('an answer with an offset that cannot be read is as good as lost, though it calls the upload complete', [
      put([ask(), reads(), first(saying(d.takes(share, LARGE), {
        'upload-offset': '9'.repeat(20), 'upload-complete': '?1' })), reads(share), second(), last()], { out: DONE }),
    ]),

    one('a header that the session answers may have parameters, which say nothing', [
      put([ask(),
        reads(0, limited('max-append-size=327680;x=1', saying(d.has(0, LARGE), { 'upload-offset': '0;x=1' }))),
        first(saying(d.takes(share, LARGE), { 'upload-offset': share + ' ; x', 'upload-complete': '?0;x=1' })),
        second(), last(saying(d.done(LARGE), { 'upload-complete': '?1;x' }))], { out: DONE }),
    ]),

    found(), early(saying(d.takes(share, LARGE), { 'upload-complete': '?1' })), unconfirmed(), told(), ...answered(),

    one('a last answer that says nothing of the upload does not say that it is complete', [
      put([ask(), reads(), first(), second(), last(json(201, ITEM)), reads(LARGE, d.whole(LARGE))], { out: {
        info: { size: LARGE, status: 204, answer: null }, token: null } }),
    ]),

    one('a refusal that calls the upload complete is the error of the call, and leaves no token', [
      fail([ask(), reads(), first(), second(), last(saying(refusal(422, 'not the file\'s digest'),
        { 'upload-offset': String(LARGE), 'upload-complete': '?1' }))], failure(422, 'not the file\'s digest'),
        { out: { token: null } }),
    ]),

    ...empty([nothing.reads(), nothing.append(0, 0)], { status: 200 }),

    one('a session of another size than the file is refused before an append', [
      fail([ask(), reads(0, saying(d.has(0, LARGE), { 'upload-length': String(LARGE + 5) }))],
        { code: 'binary_source_refused', has: ['do not agree'] }, { out: { token: null } }),
    ]),

  ]
}


const google = (t: Talk): Case[] => {
  const { d, share, reads, appends, first, one, put, fail } = t
  const { partly, unread, sizes, found, early, unconfirmed, answered, told, empty } = alike(t, 'google')
  const nothing = talk('google', 0)
  return [

    partly(65536),

    ...unread(['x', 'bytes=5-9', 'bytes=0-' + '9'.repeat(20), 'bytes=0-' + LARGE].map((range) =>
      ({ status: 308, headers: { range } })), { status: 308, headers: { range: 'bytes=5-9' } }),

    ...sizes(WHOLE_SHARES, 2 * share + 5, 2 * share, share, share + 1),

    found(), early(json(201, ITEM)), unconfirmed(), told(), ...answered(),

    ...empty([nothing.reads(0, d.whole(0))], { status: 200 }),

    one('an empty file goes in a request without a range where the session lacks it', [
      put([ask(), nothing.reads(), nothing.append(0, 0)], { source: '', out: { info: { size: 0, status: 200 } } }),
    ]),

    one('the retry feature sends a read again, and leaves an append to the session', [
      put([ask(), reads(0, refusal(503)), reads(), first(refusal(503)), reads(), ...appends()]),
      fail([ask(), reads(), first(refusal(503)), reads(), first(refusal(503))], failure(503)),
    ], { feature: [chunked({ attempts: 2 }), QUICK] }),

  ]
}


const graph = (t: Talk): Case[] => {
  const { d, share, reads, appends, first, second, last, one, put, fail } = t
  const { partly, unread, sizes, early, answered } = alike(t, 'graph')
  return [

    partly(65536),

    one('a session that expects several ranges goes on from the lowest, whatever their order', [
      put([ask(), reads(0, graphAt(200, [2 * share + '-', '0-' + (share - 1)])),
        first(graphAt(202, [2 * share + '-', share + '-'])), second(), last()]),
    ]),

    ...unread([json(200, {}), graphAt(200, 'x'), graphAt(200, ['x']), graphAt(200, [LARGE + 1 + '-']), { body: 'fine' },
      { ...graphAt(200, ['0-']), headers: { 'content-type': 'text/plain' } }], graphAt(202, ['x']),
      { ...graphAt(202, []), body: '{"nextExpectedRanges":["6553' }),

    ...sizes(WHOLE_SHARES, 2 * share - 5, share, share, share + 1),

    early(json(201, ITEM)), ...answered(),

    one('an upload whose last answer is lost may have arrived where the session is gone', [
      fail([ask(), reads(), first(), second(), last({ lost: true }), reads(LARGE, d.whole(LARGE))], gone(404, true),
        { out: { token: null } }),
    ]),

    one('a session that has the whole file and does not call itself complete is given up on', [
      fail([ask(), reads(), first(), second(), last(d.takes(LARGE, LARGE)), reads(LARGE)],
        conflict('did not confirm the upload complete'), { out: { token: { offset: LARGE } } }),
    ]),

    one('a refusal of the whole file is the error, and stays one where the upload goes on', [
      fail([ask(), reads(), first(), second(), last(refusal(409, 'nameAlreadyExists')), reads(LARGE)],
        failure(409, 'nameAlreadyExists'), { out: { token: upTo(LARGE) } }),
      fail([reads(LARGE)], conflict('has not completed it'), { token: {} }),
    ]),

    one('an empty file is refused before a request', [
      fail([], { code: 'binary_source_refused', has: ['no empty file'] }, { source: '' }),
    ]),

    one('the cache answers no read of what the session has', [
      put([ask(), reads(), first(refusal(500)), reads(), first(refusal(500)), reads(), ...appends()]),
    ], { feature: [chunked(), { name: 'cache', active: true }] }),

  ]
}


// What holds for a session in any dialect, told in one.
const common = (t: Talk, session: string): Case[] => {
  const { d, share, reads, appends, first, second, last, ends, one, put, fail, abort, stopped, goesOn, begun } = t
  const DONE = { info: { size: LARGE, ...d.info }, token: null }
  const ACTION = { slot: { kind: 'action' } }
  const text = talk(session, 6)
  const whole = (link?: any, out?: any): any =>
    put([ask(link), reads(), first(), second(), last()], { out: { ...DONE, ...out } })
  const only = (...ops: string[]): any => ({ client: { options: { 'allow.op': ops } } })
  const held = (...ops: string[]): any => ({ client: { feature: [chunked(), ruled(...ops)] } })
  const mine = { url: HELD, session }
  // A session of the mock's, which a client that may not append leaves as it is.
  const UNAPPENDED = { feature: [chunked(), mock()], options: { 'allow.method': ['POST', 'GET', 'DELETE'] } }
  const halted = (over: any): any =>
    fail([reads(), first(), second(refusal(500, 'gone: ' + HELD))], failure(500, ': direct: ', 'gone: '), over)
  const KIND = { 'x-kind': 'take' }
  // What is kept of a second upload, which ended at an append.
  const failed: any = {
    metrics: { ops: { '#SLOTOP': { count: 2, ok: 1, err: 1 }, '#LINKOP': null } },
    audit: { records: [{}, { via: 'link', outcome: 'error', status: 500 }, null] },
  }
  return [

    one('the session that a load answers stays in the record, and what it says of the file does not', [
      put([ask(), reads(), ...appends()], { out: { ...DONE, record: { title: null, link: { href: at(1) } } } }),
    ], { slot: { kind: 'load' } }),

    one('a session that has ended by the record that holds it is asked for again', [
      { do: 'call', wire: [ask({ expires: { in: -3600 } })] },
      put([ask({ expires: { in: 3600 } }), reads(), ...appends()]),
    ], { slot: { kind: 'load' }, ...UNTIL }),

    one('the session that the answer of a create holds takes the file', [
      { do: 'call', wire: [ask()] },
      put([reads(), ...appends()], { out: DONE }),
    ], { slot: { kind: 'record' } }),

    one('a text goes as its UTF-8 bytes', [
      put([ask(), text.reads(), text.append(0, 6, undefined, 'h\u00e9llo')],
        { source: 'h\u00e9llo', out: { info: { size: 6 } } }),
    ]),

    one('a condition goes with the request for the session alone', [
      put([ask({}, { headers: { 'if-match': '"r1"' } }), reads(), ...appends()], { opts: { ifMatch: '"r1"' } }),
    ]),

    one('args go to the operation that hands the session out', [
      put([ask({}, { has: ['high'] }), reads(), ...appends()], { opts: { args: { quality: 'high' } } }),
    ], ACTION),

    one('the digest option is refused before a request', [
      fail([], { code: 'binary_link_refused', has: ['digest'] }, { opts: { digest: 'sha-256' } }),
    ]),

    one('a size that is stated and is not the file\'s is refused before an append', [
      fail([ask(), reads()], { code: 'binary_source_refused', has: ['do not agree'] },
        { opts: { size: LARGE + 1 }, out: { token: null } }),
    ]),

    one('bytes that the session took are not sent again where it answers a failure', [
      put([ask(), reads(), first(), second(refusal(502)), reads(2 * share), last()], { out: DONE }),
    ]),

    one('an append that the session took nothing of is sent again', [
      put([ask(), reads(), first(), second(d.takes(share, LARGE)), second(), last()], { out: DONE }),
    ]),

    one('a session that takes nothing is given up on once the attempts are spent', [
      fail([ask(), reads(), ...[1, 2, 3].map(() => first(d.takes(0, LARGE)))], conflict('took no bytes'),
        { out: { token: { offset: 0 } } }),
    ], { feature: [chunked({ attempts: 3 })] }),

    one('bytes that the session has lost are sent again', [
      put([ask(), reads(), first(), second(d.takes(0, LARGE)), first(), second(), last()], { out: DONE }),
    ]),

    one('a session that loses bytes again and again is given up on, whatever it takes in between', [
      fail([ask(), reads(), first(), second(d.takes(0, LARGE)), first(), second(d.takes(0, LARGE))],
        conflict('moved its offset back'), { out: { token: upTo(share) } }),
    ], { feature: [chunked({ attempts: 2 })] }),

    one('a session that states more bytes than it was sent is given up on', [
      fail([ask(), reads(), first(d.takes(2 * share, LARGE))], conflict('past the bytes sent'),
        { out: { token: { offset: 0 } } }),
    ]),

    one('a refusal that stands is the error once the attempts are spent, and leaves a token', [
      fail([ask(), ...[1, 2, 3].flatMap(() => [reads(), first(refusal(507, 'no room: ' + at(1)))])],
        failure(507, 'no room: '), { out: { info: null, token: { offset: 0 } } }),
    ], { feature: [chunked({ attempts: 3 })] }),

    one('an append that is taken starts the count of attempts again', [
      put([ask(), reads(), first(refusal(500)), reads(), first(), second(refusal(500)), reads(share), second(),
        last(refusal(500)), reads(2 * share), last()], { out: DONE }),
    ], { feature: [chunked({ attempts: 2 })] }),

    one('an append that no answer comes to leaves a token', [
      fail([ask(), reads(), first(), second({ lost: true })], { status: -1 }, { out: { token: upTo(share) } }),
    ], ONCE),

    one('a time to wait in the answer of a session that takes the bytes holds nothing up', [
      put([ask(), ...[reads(), first(), second(), last()].map(({ req, res }) =>
        ({ req, res: saying(res, { 'retry-after': '30' }) }))], { out: DONE }),
    ]),

    ...[429, 503].map((status) => one('the time to wait that a refusal of ' + status + ' names passes, up to idle', [
      put([ask(), text.reads(), text.append(0, 6, saying(refusal(status), { 'retry-after': '3600' })), text.reads(),
        text.append(0, 6)], { source: { size: 6 }, out: { token: null, took: 190 } }),
    ], { feature: [chunked({}, { idle: 200 })] })),

    one('a time to wait in any other refusal holds nothing up', [
      put([ask(), reads(), first(saying(refusal(500), { 'retry-after': '3600' })), reads(), ...appends()],
        { out: DONE }),
    ]),

    one('a session that does not answer in time is given up on', [
      fail([ask(), late(reads())], { ...SLOW, has: ['connect timeout'] }, { out: { token: null } }),
      fail([ask(), reads(), late(first())], { ...SLOW, has: ['idle timeout'] },
        { client: { feature: [chunked({ attempts: 1 }, { idle: 100 })] }, out: { token: { offset: 0 } } }),
    ], { feature: [chunked({ attempts: 1 }, { connect: 100 })] }),

    one('the deadline of timeout does not hold a session', [
      put([late(reads()), first(), late(second()), last()], { own: mine, out: DONE }),
    ], { feature: [chunked(), DEADLINE] }),

    one('a session that is gone once the last bytes were sent to it may have the file', [
      fail([ask(), reads(), first(), second(), last(refusal(500)), reads(0, refusal(404))], gone(404, true),
        { out: { token: null } }),
    ]),

    one('a session that says it lacks the last bytes, and then is gone, has no file', [
      fail([ask(), reads(), first(), second(), last(refusal(500)), reads(2 * share), last(refusal(404))], gone(404),
        { out: { token: null } }),
    ]),

    one('a refusal at a session is none of the client\'s credential, and asks for no other', [
      put([ask(), reads(), first(refusal(401)), reads(), ...appends()], { out: DONE }),
    ], { feature: [chunked(), EXCHANGE], secret: [EXCHANGE.exchange.refresh] }),

    one('a call that fails shows nothing of the file', [
      fail([ask(), ...[0, 0].flatMap(() => [talk(session, TAKE.length).reads(), talk(session, TAKE.length)
        .append(0, TAKE.length, refusal(500), TAKE)])], failure(500), { source: TAKE }),
    ], { feature: [chunked({ attempts: 2 }), ...KEEPING], secret: SHOWN }),

    one('a session that refuses the first read is not asked for again', [
      ...[401, 403, 500].map((status) => fail([ask(), reads(0, refusal(status, 'not today'))],
        failure(status, 'not today'), { out: { token: null } })),
    ]),

    one('a call that is told not to throw ends without an error, and leaves its token', [
      put([ask(), reads(), first(), second(refusal(500))],
        { ctrl: { throw: false }, out: { info: null, token: upTo(share) } }),
    ], ONCE),

    one('the slot that an upload failed in goes on by its own token', [
      stopped(), goesOn({ out: DONE }),
    ], ONCE),

    one('an upload that fails again leaves a token of what it has come to', [
      stopped(),
      fail([reads(share), second(), last(refusal(500))], failure(500),
        { client: 'new', token: {}, out: { token: upTo(2 * share) } }),
      put([reads(2 * share), last()], { client: 'new', token: {}, out: DONE }),
    ], ONCE),

    one('a session that is handed out again keeps the token of the call that sent its bytes', [
      stopped(),
      fail([ask({ url: at(1) }), reads(share)], conflict('held ' + share + ' bytes'),
        { source: { from: 8, size: LARGE }, out: { token: upTo(share) } }),
      goesOn({ out: DONE }),
    ], ONCE),

    one('a file whose first bytes are not those that the session has is refused before an append', [
      stopped(),
      fail([reads(share)], invalid('first ' + share + ' bytes differ'),
        { token: {}, source: { from: 8, size: LARGE }, out: { token: { offset: share } } }),
    ], ONCE),

    one('the URL of a session stays hidden in what the client says later', [
      stopped(),
      { do: 'call', wire: [{ req: { to: 'api' }, res: refusal(500, 'no more of ' + at(1)) }],
        out: { err: { code: 'request_status', status: 500 } } },
    ], ONCE),

    one('a token past its end is refused, and the slot forgets it', [
      begun(),
      fail([], { code: 'binary_session_expired', has: ['ended at'] },
        { token: { expires: { in: -1 } }, out: { token: null } }),
    ]),

    one('a condition has no request to go with where a token is given', [
      begun(),
      fail([], { code: 'binary_link_refused', has: ['ifMatch'] }, { token: {}, opts: { ifMatch: '"r1"' } }),
    ]),

    one('a token is held to the URLs that a link may have', [
      begun(),
      ...([['hosts option', { client: { feature: [binary({ hosts: ['#OTHERHOST'] })] }, token: {} }],
        ['leaves https for http', { client: 'new', token: { url: 'http://#FARHOST/files/take' } }]] as [string, any][])
        .flatMap(([why, over]) => [fail([], { code: 'binary_link_refused', has: [why] }, over),
          abort([], { ...over, out: { err: { code: 'binary_link_refused', has: [why] } } })]),
    ]),

    one('abort() ends the session, after which its token is of no use', [
      stopped(),
      abort([ends()], { out: { token: null } }),
      fail([reads(0, refusal(404))], gone(404), { token: {}, out: { token: null } }),
    ], ONCE),

    one('abort() takes any of these answers for the end of the session', [200, 404, 410, 499].flatMap((status, i) =>
      [begun(i + 1), abort([ends({ status })], { out: { token: null } })])),

    one('abort() that is refused fails, and the token stays', [
      begun(),
      ...[400, 403, 500, 503].map((status) => abort([ends(refusal(status, 'not now: ' + at(1)))],
        { out: { err: failure(status, 'not now: '), token: { offset: share } } })),
      abort([ends(refusal(500))], { ctrl: { throw: false }, out: { token: { offset: share } } }),
    ]),

    one('abort() ends nothing by what is no token, nor by one that is of no slot', [
      begun(),
      ...[...NO_TOKENS, ...UNENDED_TOKENS].map(([token, why]) => abort([], { token, out: { err: invalid(why) } })),
    ]),

    one('abort() is held by allow.op as an operation that hands the session out, and by allow.method', [
      begun(),
      ...['none', '#SLOTOP'].map((op) => abort([], { ...only(op), out: { err: { code: 'point_op_allow' } } })),
      abort([], { client: { options: { 'allow.method': ['POST', 'GET', 'PUT', 'PATCH'] } },
        out: { err: { code: 'spec_method_allow', has: ['"DELETE"'] } } }),
      abort([ends()], { client: { options: { 'allow.op': ['#LINKOP'], 'allow.method': ['DELETE'] } } }),
    ], APART),

    ...REFUSED_URLS.map(([name, url, why, options]) =>
      one('a session at a URL ' + name + ' is refused before a request', [
        fail([ask({ url })], { code: 'binary_link_refused', has: [why] }, { out: { token: null } }),
      ], { feature: [binary(options)] })),

    one('the headers that a link states go with every request, and are in no token', [
      fail([ask({ headers: { 'X-Ref': REF, 'Content-Length': '7' } }),
        ...each([reads(), first(), second(refusal(500, 'not today, nor for ' + REF))], { ...KIND, 'x-ref': REF })],
        failure(500, 'not today')),
      put(each([reads(share), second(), last()], KIND), { client: 'new', token: {} }),
      abort(each([ends()], KIND)),
    ], { ...ONCE, secret: [REF], fact: { headers: 'link.headers', send: { headers: { 'X-Kind': 'take' } } } }),

    one('no append is a form, whatever the link states', [
      put([ask({ fields: { key: 'k1' } }), reads(), ...appends()]),
    ], { fact: { fields: 'link.fields', send: { file: 'file' } } }),

    one('link() gives the URL of the session and its kind, and no method', [
      { do: 'link', wire: [ask({ expires: { in: 3600 }, headers: { 'X-Ref': 'r1' }, fields: { key: 'k1' } })],
        out: { link: { url: at(1), session, headers: { 'x-ref': 'r1' }, expires: { in: 3600 },
          method: null, fields: null, file: null, complete: { $action: 'take_done' } } } },
    ], { fact: { expires: 'link.until', headers: 'link.headers', fields: 'link.fields', send: { file: 'file' },
      complete: { op: 'update', action: 'take_done' } } }),

    one('a link to the file goes before one to a session, but for a token', [
      put([{ ...ask(), res: { link: {}, record: { link: { single: '#FAR/files/single' } } } },
        send(stored(), { url: '#FAR/files/single' })]),
      stopped(),
      goesOn(),
    ], { ...ONCE, fact: [{ url: 'link.href' }, { url: 'link.single', session: null }] }),

    ...[['at an origin that the model declares', {}, {}, { origins: ['#FAR'] }],
      ['relative to the API', { url: '/files/take?sig=#SIG1' }, { to: 'api', url: '#API/files/take?sig=#SIG1' }, {}]].map(
      ([name, link, req, fact]: any) => one('a session ' + name + ' is asked as the API is', [
        put([ask(link, { headers: { 'x-call': 'c1' } }), ...each([reads(), first(), second(), last()],
          { 'x-call': 'c1', 'idempotency-key': null }, { bare: false, ...req })], {
          ctrl: { headers: { 'Idempotency-Key': 'mine', 'x-call': 'c1' } }, out: DONE,
        }),
      ], { fact })),

    one('a redirect at the origin of the session is followed with the append', [
      put([ask(), reads(), first({ status: 307, headers: { location: '/files/next' } }),
        ...each([first()], {}, { url: '#FAR/files/next' }), second(), last()], { out: DONE }),
    ]),

    one('a redirect to another origin does not take an append there', [
      fail([ask(), reads(), first({ status: 307, headers: { location: '#OTHER/take' } })],
        { code: 'binary_redirect_refused' }, { out: { token: { offset: 0 } } }),
    ]),

    one('write: false refuses an upload, one that goes on, and abort()', [
      begun(),
      fail([], { code: 'binary_denied' }, { client: { feature: [binary({ write: false })] } }),
      fail([], { code: 'binary_denied' }, { token: {} }),
      abort([], { out: { err: { code: 'binary_denied' } } }),
    ]),

    ...([['allow.op', 'point_op_allow', only], ['a rule', 'rbac_denied', held]] as [string, string, any][]).map(
      ([name, code, client]) => one(name + ' is to let both operations of the slot through, for a token as well', [
        begun(),
        ...['#SLOTOP', '#LINKOP'].flatMap((op) =>
          [{}, { token: {} }].map((given) => fail([], { code }, { ...client(op), ...given }))),
        goesOn(client('#SLOTOP', '#LINKOP')),
      ], APART)),

    one('an upload that goes on asks the API for nothing, and so has no price', [
      begun(), goesOn(), whole(), fail([], { code: 'cost_budget' }),
    ], { ...ACTION, feature: [chunked(), budget(2)] }),

    one('validate checks no field of an upload that goes on, since it asks nothing', [
      stopped(),
      goesOn({ client: { feature: [chunked(), VALIDATE] }, out: DONE }),
    ], { ...ACTION, ...ONCE }),

    one('the features that watch a call add nothing to the requests of a session', [
      whole(), whole(),
    ], { ...ACTION, feature: [chunked(), ...WATCHING] }),

    ...counted({ read: 0, written: LARGE }, d.info.status).slice(0, 2).map(([name, options, kept]) =>
      one(name + ' counts an upload once, with all of its bytes, as it does one that fails and one that goes on', [
        whole(undefined, { kept: { [name]: kept } }),
        stopped(undefined, { out: { kept: { [name]: failed[name] } } }),
        goesOn({ client: 'new', out: { kept: { [name]: kept } } }),
      ], { ...APART, feature: [chunked({ attempts: 1 }), { name, active: true, ...options }] })),

    one('a completion has a key of its own, and a session none', [
      put([ask({ part: 'part-1' }, { headers: { 'idempotency-key': 'mine', 'x-call': 'c1' } }), reads(), ...appends(),
        ending('part-1', { record: {} }, { headers: { 'idempotency-key': '#ANY', 'x-call': 'c1' }, lacks: ['mine'] })],
        { ctrl: { headers: { 'Idempotency-Key': 'mine', 'x-call': 'c1' } } }),
    ], { ...COMPLETED, feature: [chunked(), { name: 'idempotency', active: true }] }),

    one('a completion that fails without a throw leaves the token as well', [
      put([ask({ part: 'part-1' }), reads(), ...appends(), ending('part-1', { status: 409 })],
        { ctrl: { throw: false }, out: { token: upTo(LARGE), record: { title: null } } }),
    ], COMPLETED),

    one('a session of the caller\'s own takes a file, and no operation is called', [
      put(each([reads(), first(), second(), last()], { 'x-ref': 'r1' }),
        { own: { ...mine, headers: { 'X-Ref': 'r1' } }, out: DONE }),
    ]),

    one('an upload in a session of the caller\'s own that fails goes on by its token, and there alone', [
      halted({ own: { ...mine, expires: { in: 3600 } }, out: { token: { binary$: 'session', dialect: session,
        entity: 'link', slot: '', url: HELD, size: LARGE, ...upTo(share), expires: { in: 3600 } } } }),
      fail([], invalid('another link'), { own: { ...mine, url: '#FAR/files/mine?sig=#SIG8' }, token: {} }),
      fail([], invalid('not written in an upload session'), { own: { url: HELD }, token: {} }),
      goesOn({ client: 'new', own: { ...mine, expires: { in: -60 } }, out: DONE }),
    ], ONCE),

    one('a session of the caller\'s own that has bytes in it is refused, and goes on by the token until that ends', [
      fail([reads(share)], conflict('held ' + share + ' bytes'),
        { own: mine, out: { token: { entity: 'link', offset: share, sha256: null } } }),
      goesOn({ own: mine, out: DONE }),
      fail([], { code: 'binary_session_expired', has: ['ended at'] }, { own: mine, token: { expires: { in: -1 } } }),
    ]),

    one('a token is one of the handle that gives it, whichever began the session', [
      stopped(),
      fail([reads(share)], conflict('held ' + share + ' bytes'),
        { own: { url: at(1), session }, out: { token: { entity: 'link', slot: '', ...upTo(share) } } }),
      goesOn({ own: { url: at(1), session }, out: DONE }),
    ], ONCE),

    one('a session of the caller\'s own is ended where allow.op lets direct() through', [
      halted({ own: mine }),
      abort([], { ...only('none'), out: { err: { has: ['direct: operation not allowed'] } } }),
      abort([ends()], { client: 'new' }),
    ], ONCE),

    one('a session of the caller\'s own that fails before it says what it has leaves no token', [
      fail([reads(0, refusal(500, 'broken: ' + HELD))], failure(500, ': direct: '),
        { own: mine, out: { token: null } }),
    ]),

    one('without the feature a session names what it needs', [
      begun(),
      fail([], { code: 'binary_feature_inactive', has: ['indirect plugin'] },
        { client: { feature: [binary({ active: false })] } }),
      fail([], { code: 'binary_feature_inactive', has: ['indirect plugin'] }, { token: {} }),
      abort([], { out: { err: { code: 'binary_feature_inactive', has: ['indirect plugin'] } } }),
    ]),

    one('a session of the caller\'s own that is past its end is refused', [
      fail([], { code: 'binary_link_expired' }, { own: { ...mine, expires: { in: -60 } } }),
    ]),

    one('a session of the caller\'s own takes no condition, and is not read', [
      fail([], { code: 'binary_link_refused', has: ['ifMatch'] }, { own: mine, opts: { ifMatch: '"r1"' } }),
      { do: 'bytes', own: mine, wire: [], out: { err: { code: 'binary_link_refused', has: ['never read'] } } },
    ]),

    one('in test mode a URL that the mock did not hand out is one of no session', [
      fail([], gone(404), { own: { session,
        url: 'https://files.test.invalid/files/p1/take?upload=u1&expires=9999999999999&signature=1' } }),
    ], { feature: [chunked(), mock()] }),

    one('in test mode a session is handed out with what the operation that completes it takes', [
      fail([], { code: 'spec_method_allow' }, { out: { token: { completes: '#ANY' } } }),
    ], { slot: { method: 'POST', complete: true }, ...UNAPPENDED }),

    ...Object.entries({ ietf: 'session-rufh', google: 'session-google', graph: 'session-graph' }).map(
      ([other, plugin]) => one('in test mode a session of the mock\'s is none of the kind ' + other, [
        { do: 'link', out: { link: { url: '#ANY', session } } },
        fail([], gone(404), { own: { session: other } }),
        put([], { own: { session } }),
      ], { plugin: [plugin], feature: [chunked(), mock()] })),

    one('in test mode a record has no link to a session where the feature is off', [
      { do: 'call', out: { record: { link: null } } },
    ], { slot: { kind: 'load' }, feature: [binary({ active: false }), mock()] }),

    one('a session of the caller\'s own is of a kind that the SDK knows', [
      ...['parts', '', 'constructor', {}, 1].map((kind) =>
        fail([], { code: 'binary_link_refused', has: ['session option'] }, { own: { ...mine, session: kind } })),
    ]),

  ]
}


const LINK_CASES: Case[] = [
  ...PLAIN_READS, ...CONTROLS, ...HELD_READS, ...shared('read'), ...OWN_WRITES, ...shared('write'), ...BESIDE,
  ...WRONG_WAY, ...OWN_LINKS, ...MOCKED,
]

// Each dialect with all that is its own, the simplest first and with it what holds in any.
const LINK_SESSION_CASES: Case[] = [
  ...spoken('tus'), ...tus(talk('tus')), ...common(talk('tus'), 'tus'),
  ...spoken('ietf'), ...ietf(talk('ietf')),
  ...spoken('google'), ...google(talk('google')),
  ...spoken('graph'), ...graph(talk('graph')),
]


export {
  LINK_CASES,
  LINK_SESSION_CASES,
}
