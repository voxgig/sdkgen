import { createHash } from 'node:crypto'


// How an entity's send() uploads a file in numbered parts: the set `parts` of the corpus's
// `binary` section. A generated SDK's `PartsCorpus` suite runs each case on every upload
// that it is for, and says what each key means.


type Case = Record<string, any>

const PART = 1000

const PARTS = [PART, PART, 600]

const total = (parts: number[]): number => parts.reduce((sum, one) => sum + one, 0)

const SIZE = total(PARTS)

const binary = (options: any = {}): any => ({ name: 'binary', active: true, ...options })

// A client whose uploads send nothing again.
const ONCE = [binary({ session: { attempts: 1 } })]


// Some bytes of a case's file, as a runner makes them.
const contents = (from: number, size: number): Buffer =>
  Buffer.from(Array.from({ length: size }, (_v, i) => ((from + i) * 7 + ((from + i) >> 8)) & 255))

const hashOf = (name: string, from: number, size: number): string => {
  const [alg, as] = name.split(':')
  return createHash(alg).update(contents(from, size)).digest('hex' === as ? 'hex' : 'base64')
}

// Each of these hashes of each part, and then of the whole file.
const hashes = (names: string[], parts = PARTS): any => Object.fromEntries(names.map((name) =>
  [name, [...parts.map((size, i) => hashOf(name, total(parts.slice(0, i)), size)), hashOf(name, 0, total(parts))]]))


// A request, by the operation of the upload that it is for, and what it is answered.
const request = (op: string) => (res: any = {}, req: any = {}): any => ({ req: { op, ...req }, res })

const load = request('load')
const complete = request('complete')

// The nth part, whose bytes the answer is to. Where those go to a link, `ask` is the
// request for that, and else it is the part's as well.
const part = (n: number, res: any = {}, req: any = {}): any => ({ req: { op: 'part', part: n, ...req }, res })
const ask = (n: number, res: any = {}): any => ({ req: { op: 'ask', part: n }, res })

// The API's own list of the parts, which holds these.
const held = (parts: number[], res: any = {}): any => ({ req: { op: 'held' }, res: { parts, ...res } })

const refusal = (status: number, headers: any = {}): any => ({ status, headers, body: 'the far end says no' })

const LOST = { lost: true }

// An API that still puts the parts together.
const BUSY = { status: 202, headers: { 'retry-after': '0' } }

// The parts from the nth on. Where an upload has none, a runner leaves the completion out.
const parts = (from = 0, count = PARTS.length): any[] =>
  Array.from({ length: count - from }, (_v, i) => part(from + i))

const flow = (from = 0, count = PARTS.length): any[] => [...parts(from, count), complete()]


const open = (record: any = {}, over: any = {}): any =>
  ({ do: 'open', wire: [{ req: { op: 'open' }, res: { record } }], ...over })

const send = (wire: any[], over: any = {}): any => ({ do: 'send', wire, ...over })

const failing = (wire: any[], err: any, over: any = {}): any => send(wire, { ...over, out: { err, ...over.out } })

const kase = (name: string, steps: any[], { file, ...over }: any = {}): Case => {
  const cuts = file?.parts ?? PARTS
  return { name, feature: [binary()], ...over, file: { size: total(cuts), parts: cuts, ...file }, steps }
}

// A case that opens an upload first.
const upload = (name: string, steps: any[], over?: any): Case => kase(name, [open(), ...steps], over)

const LINKED = { bytes: 'link' }
const COMPLETED = { complete: true }

const DONE = { token: { offset: SIZE } }


const FLOWS: Case[] = [

  upload('a file goes in parts, each of them stated as the model says, and send() answers what completes it', [
    send(flow(), { out: { token: { binary$: 'session', dialect: 'parts', offset: SIZE, size: SIZE, part: PART,
      sha256: hashOf('sha256', 0, SIZE) } } }),
  ], { file: { hash: hashes(['sha1']) } }),

  upload('a file smaller than a part is one part', [send(flow(0, 1))], { file: { parts: [700], part: PART } }),

  upload('a file of a whole number of parts has no other part', [send(flow(0, 2))], { file: { parts: [PART, PART] } }),

  upload('a file without a byte is one part', [
    send(flow(0, 1), { out: { token: { offset: 0, size: 0 } } }),
  ], { upload: { ranged: false }, file: { parts: [0], part: PART } }),

  upload('a file without a byte has no range to state, and is refused', [
    failing([], { code: 'binary_source_refused', status: -1, has: ['empty'] }),
  ], { upload: { ranged: true }, file: { parts: [0], part: PART } }),

  upload('an entity whose upload is complete sends no more, and answers as it did', [
    send(flow()),
    send([], { out: DONE }),
    send([], { source: { from: 1 } }),
  ]),

  upload('an upload that is opened after one that is complete begins afresh', [send(flow()), open(), send(flow())]),

  upload('an upload that is opened after one that failed begins afresh', [
    failing([part(0), part(1, refusal(500))], { status: 500 }),
    open(),
    send(flow()),
  ], { feature: ONCE }),

  upload('an entity that a program gave the record of an upload sends to it', [send(flow(), { client: {} })]),

  upload('an entity that loaded the record of an upload sends to it', [
    { do: 'load', client: {}, wire: [load()] },
    send(flow()),
  ], { upload: { loads: true } }),

  upload('an upload whose record spells its key otherwise is found by it', [
    send(flow()),
    send(flow(), { client: {} }),
  ], { key: 'upload_ref' }),

  upload('an upload goes beside the features that hold or shape a request', [send(flow())], { feature: [binary(),
    { name: 'validate', active: true, response: true }, ...['audit', 'cache', 'clienttrack', 'cost', 'debug',
      'idempotency', 'metrics', 'paging', 'ratelimit', 'retry', 'streaming', 'telemetry', 'timeout']
      .map((name) => ({ name, active: true, ...('cost' === name ? { unit: 1 } : {}) }))] }),

]


// What an API can say of the size of a part, what the call asks for, and the parts of
// the file then. An upload's record says the rest.
const LIMITS = { limits: { fixed: 1300, text: '1300' } }

const CUTS: [string, any, number | undefined, number[]][] = [
  ['a number that the API fixes is the size of a part, whatever chunk says', { part: 1300 }, 400, [1300, 1300]],
  ['a size that the record states is that of a part, whatever chunk says', { part: 'limits.fixed' }, 400, [1300, 1300]],
  ['a size that the record states as text is one, whatever the limits say',
    { part: 'limits.text', max: 500 }, 400, [1300, 1300]],
  ['where the API says nothing of the size, chunk does', null, 900, [900, 900, 800]],
  ['a part is no larger than its most', { max: 800 }, 5000, [800, 800, 800, 200]],
  ['a part is no smaller than its least, but for the last', { min: 1200 }, 500, [1200, 1200, 200]],
  ['a part is a multiple of what the API states, but for the last', { multiple: 256 }, 1000, [768, 768, 768, 296]],
  ['the least of a part is a multiple as well', { min: 1000, multiple: 256 }, 100, [1024, 1024, 552]],
  ['a part is as large as the most parts of an upload make it', { count: 2 }, 500, [1300, 1300]],
  ['the size that the most parts make is a multiple as well', { count: 2, multiple: 256, max: 2000 }, 500, [1536, 1064]],
  ['a file goes in one part where no size is within the limits and one part may have it all',
    { min: 4000, max: 3000 }, 500, [SIZE]],
  ['a file goes in one part where neither the API nor the call says a size', {}, undefined, [SIZE]],
]


const SIZES: Case[] = [

  ...CUTS.map(([name, size, chunk, cuts]) => kase(name, [
    open(LIMITS),
    send(flow(0, cuts.length), { opts: null == chunk ? undefined : { chunk } }),
  ], { size, file: { parts: cuts } })),

  ...[true, false].map((loads) => kase('where the record states no size' + (loads ? ', loaded or not' : '') + ', chunk does', [
    open(LIMITS),
    send([...(loads ? [load({ record: LIMITS })] : []), ...flow()], { opts: { chunk: 900 } }),
  ], { upload: { loads }, size: { part: 'limits.none', max: 5000 }, file: { parts: [900, 900, 800] } })),

  upload('the size of a part can be an option of the client', [send(flow())],
    { size: null, feature: [binary({ session: { chunk: 900 } })], file: { parts: [900, 900, 800] } }),

  upload('a file that no size of a part suits is refused, with each limit', [
    failing([], { code: 'binary_source_refused',
      has: [String(SIZE), 'at least 500', 'at most 1000', 'a multiple of 100', 'at most 2 of them'] }),
  ], { size: { min: 500, max: 1000, multiple: 100, count: 2 } }),

  upload('a size that is not the file\'s is refused', [
    failing([], { code: 'binary_source_refused' }, { opts: { size: SIZE + 1 } }),
  ]),

  kase('a size that the record states and the file does not have is refused', [
    open({ whole: SIZE + 1 }),
    failing([], { code: 'binary_source_refused' }),
  ], { size: { part: PART, total: 'whole' } }),

  kase('a size that the record states as the file has it agrees', [open({ whole: String(SIZE) }), send(flow())],
    { size: { part: PART, total: 'whole' } }),

]


const HASHES = ['md5', 'sha1', 'sha256', 'sha512'].flatMap((name) => [name, name + ':hex'])

// A header for each of these names, whose value they are in braces.
const headers = (names: string[]): any =>
  Object.fromEntries(names.map((name) => ['x-' + name.replace(':', '-'), '{' + name + '}']))


const VALUES: Case[] = [

  upload('a part states its number, its place, its size and its hashes, also within a text', [send(flow())], {
    session: { part: { fields: { ...headers(['number', 'offset', 'size', 'range', ...HASHES]),
      'x-said': 'part {number} of {size} bytes, {md5:hex}' } } },
    plugin: ['digest'], file: { hash: hashes(HASHES) },
  }),

  upload('a completion states the size and the hashes of the whole file', [send(flow())], {
    upload: COMPLETED, session: { complete: { fields: headers(['size', ...HASHES]) } },
    plugin: ['digest'], file: { hash: hashes(HASHES) },
  }),

  upload('a completion states the hash of the whole file also where another client sent its first parts', [
    failing([part(0), part(1), part(2, refusal(500))], { status: 500 }),
    send(flow(2), { client: {}, token: {} }),
  ], {
    upload: COMPLETED, session: { complete: { fields: headers(['sha1', 'sha256:hex']) } },
    plugin: ['digest'], file: { hash: hashes(['sha1', 'sha256:hex']) }, feature: ONCE,
  }),

  upload('a hash of a part that goes again is that of the part alone', [
    send([part(0, refusal(500)), part(0), part(1, refusal(500)), part(1), part(2, refusal(500)), part(2), complete()]),
  ], { session: { part: { fields: headers(['md5']) } }, plugin: ['digest'], file: { hash: hashes(['md5', 'sha1']) } }),

  upload('a wrong hash of a part is found', [send(flow())], {
    session: { part: { fields: headers(['md5']) } }, plugin: ['digest'], control: 'wire',
    file: { hash: { md5: hashes(['md5']).md5.reverse() } },
  }),

  // An answer to the opening that lacks what the parts are to state.
  ...[true, false].map((loads) => {
    const given = { headers: { 'x-code': loads ? 'c-7' : null, 'x-none': null } }
    return kase('a value that the entity does not hold is ' + (loads ? 'loaded once' : 'left out where nothing loads one'), [
      open({ plan: null }),
      send([...(loads ? [load({ record: { plan: { code: 'c-7' } } })] : []),
        ...[0, 1, 2].map((n) => part(n, {}, given)), complete()]),
    ], { upload: { loads }, session: { part: { fields: { 'x-code': 'plan.code', 'x-none': 'plan.nowhere' } } } })
  }),

  kase('a size of the parts that the entity does not hold is loaded once', [
    open({ limits: null }),
    send([load({ record: { limits: { fixed: PART } } }), ...flow()]),
  ], { upload: { loads: true }, size: { part: 'limits.fixed' } }),

  kase('a field of the record fills no argument that the API can do without', [
    open({ limit: 3, offset: 1 }),
    send([...parts(), complete(refusal(400)), held([0, 1], {}), part(2), complete()]
      .map((one) => 'held' === one.req.op ? { ...one, req: { ...one.req, lacks: ['limit=', 'offset='] } } : one)),
  ], { upload: { held: true } }),

  upload('the headers of the call go with each request of it to the API, and its key with none', [
    send(flow().map(({ req, res }) => ({ req: { ...req, headers: { 'x-call': 'c1' }, lacks: ['mine-4'] }, res })),
      { ctrl: { headers: { 'Idempotency-Key': 'mine-4', 'x-call': 'c1' } } }),
  ], { feature: [binary(), { name: 'idempotency', active: true }] }),

]


// An upload that failed for good at its nth part.
const stopped = (went: number): any => failing([...parts(0, went), part(went, refusal(500))], { status: 500 }, {
  out: { token: { binary$: 'session', dialect: 'parts', offset: went * PART, size: SIZE, part: PART,
    sha256: hashOf('sha256', 0, went * PART) } },
})

const NOT_ONE = { code: 'binary_resume_invalid', status: -1 }

// What makes a token one that no upload in parts leaves, and a word of the refusal.
const TOKENS: [any, string][] = [
  [{ part: 0 }, 'size of its parts'],
  [{ part: '1000' }, 'size of its parts'],
  [{ part: null, parts: null }, 'an offset that no part ends at'],
  [{ offset: 999 }, 'an offset that no part ends at'],
  [{ offset: -1 }, 'whole offset'],
  [{ size: 999 }, 'past its size'],
  [{ sha256: 'short' }, 'SHA-256'],
  [{ match: null }, 'no record'],
  [{ match: { id: {} } }, 'no record'],
  [{ dialect: 'tus' }, 'another entity or dialect'],
  [{ entity: 'other' }, 'another entity or dialect'],
  [{ slot: 'a' }, 'slot'],
  [{ binary$: 'partial' }, 'not an upload session'],
]

const LISTS: [any, string][] = [
  [{ parts: 'one' }, 'no list'],
  [{ parts: [null] }, 'no list'],
  [{ parts: [] }, 'another number of parts'],
  [{ parts: [1, 2] }, 'another number of parts'],
  [{ parts: null }, 'another number of parts'],
]

const refusing = (tokens: [any, string][]): any[] =>
  tokens.map(([token, why]) => failing([], { ...NOT_ONE, has: [why] }, { token }))


const RESUMED: Case[] = [

  ...[0, 1, 2].map((went) => upload('another client goes on by the token of an upload that ' + went + ' part(s) went of', [
    stopped(went),
    send(flow(went), { client: {}, token: {}, out: DONE }),
  ], { feature: ONCE })),

  upload('the entity whose upload failed goes on by itself', [stopped(1), send(flow(1))], { feature: ONCE }),

  upload('an upload keeps the size of its parts, whatever chunk says when it goes on', [
    failing([part(0), part(1, refusal(500))], { status: 500 }, { opts: { chunk: PART } }),
    send(flow(1), { client: {}, token: {}, opts: { chunk: 300 } }),
  ], { size: null, feature: ONCE }),

  upload('an upload that no part went of can be cut otherwise', [
    failing([part(0, refusal(500))], { status: 500 }, { opts: { chunk: PART }, parts: PARTS }),
    send(flow(0, 2), { opts: { chunk: 1300 }, parts: [1300, 1300] }),
  ], { size: null, feature: ONCE }),

  upload('an upload whose parts are all there is completed without a byte, also by another client', [
    failing([...parts(), complete(refusal(500))], { status: 500 }, { out: DONE }),
    failing([complete(refusal(500))], { status: 500 }, { out: DONE }),
    send([complete()], { client: {}, token: {} }),
  ], { upload: COMPLETED, feature: ONCE }),

  upload('a file whose parts are all there and that lacks a byte is another', [
    failing([...parts(), complete(refusal(500))], { status: 500 }),
    failing([], { code: 'binary_source_refused' }, { source: { size: SIZE - 1 } }),
    failing([], NOT_ONE, { source: { size: SIZE - 1 }, client: {}, token: {} }),
  ], { upload: COMPLETED, feature: ONCE }),

  upload('a file that is not the one whose parts went is refused', [
    stopped(1),
    ...[{ from: 300 }, { from: 1, size: SIZE - 1 }, { size: PART - 1 }].map((source) =>
      failing([], NOT_ONE, { client: {}, token: {}, source })),
  ], { feature: ONCE }),

  upload('a token that no upload in parts leaves is refused', [stopped(1), ...refusing(TOKENS)], { feature: ONCE }),

  upload('a token that holds another list than the parts that went is refused', [stopped(1), ...refusing(LISTS)],
    { upload: { list: true }, feature: ONCE }),

  upload('the token of an upload whose last part went holds as many entries as it had parts', [
    failing([...parts(), complete(refusal(500))], { status: 500 }),
    ...refusing([[{ parts: ['one'] }, 'another number of parts']]),
  ], { upload: { list: true }, feature: ONCE }),

]


// An answer after which a part, or a completion, goes again.
const PASSING: [string, any][] = [
  ['is answered 500', refusal(500)], ['is answered 503', refusal(503)], ['is answered 429', refusal(429)],
  ['is answered 408', refusal(408)], ['is answered 425', refusal(425)], ['finds the connection lost', LOST],
]

// How long a refusal asks for, the limit on a stall, and what the call takes at least:
// on one kind of upload, since each of these cases waits.
const WAITS: [string, any, any, number][] = [
  ['the time that a refusal names passes', { 'retry-after': '1' }, {}, 990],
  ['no more than idle passes of the time that a refusal names', { 'retry-after': '60' }, { idle: 300 }, 290],
]

const WAITING = { bytes: 'raw', ...COMPLETED }

const GONE = { code: 'binary_session_expired' }

const LATE = 'may have arrived'


const AGAIN: Case[] = [

  ...PASSING.map(([name, res]) => upload('a part that ' + name + ' goes again, and no other', [
    send([part(0), part(1, res), part(1), part(2), complete()]),
  ])),

  ...PASSING.map(([name, res]) => upload('a completion that ' + name + ' goes again, alone', [
    send([...parts(), complete(res), complete()]),
  ], { upload: COMPLETED })),

  upload('a part that keeps failing ends the call once the attempts are spent', [
    failing([part(0), ...Array(3).fill(part(1, refusal(500)))], { status: 500 }, { out: { token: { offset: PART } } }),
    send(flow(1)),
  ], { feature: [binary({ session: { attempts: 3 } })] }),

  upload('an attempt at one part does not count for another', [
    send([0, 1, 2].flatMap((n) => [part(n, refusal(500)), part(n, refusal(500)), part(n)]).concat(complete())),
  ], { feature: [binary({ session: { attempts: 3 } })] }),

  ...WAITS.flatMap(([name, wait, options, took]) => [
    upload(name + ' before a part goes again', [
      send([part(0), part(1, refusal(503, wait)), part(1), part(2), complete()], { out: { took } }),
    ], { upload: WAITING, feature: [binary(options)] }),
    upload(name + ' before a completion goes again', [
      send([...parts(), complete(refusal(429, wait)), complete()], { out: { took } }),
    ], { upload: WAITING, feature: [binary(options)] }),
    upload(name + ' before a completion that the API works on is asked for again', [
      send([...parts(), complete({ status: 202, headers: wait }), complete()], { out: { took } }),
    ], { upload: WAITING, feature: [binary(options)] }),
  ]),

  ...[400, 409, 422].flatMap((status) => [
    upload('a part that is refused with ' + status + ' ends the call at once, and the token stays', [
      failing([part(0), part(1, refusal(status))], { code: 'request_status', status }, { out: { token: { offset: PART } } }),
      send(flow(1)),
    ], { upload: { bytes: ['raw', 'form'] } }),
    upload('a part that two links refuse with ' + status + ' ends the call, and the token stays', [
      failing([part(0), part(1, refusal(status)), part(1, refusal(status))], { code: 'binary_link_failed', status },
        { out: { token: { offset: PART } } }),
      send(flow(1)),
    ], { upload: LINKED }),
  ]),

  ...[404, 410].map((status) => upload('an upload whose part is answered ' + status + ' is gone', [
    failing([part(0), ask(1, refusal(status))], { ...GONE, status, lacks: [LATE] }),
  ])),

  ...[404, 410].flatMap((status) => [
    upload('an upload whose completion is answered ' + status + ' is gone', [
      failing([...parts(), complete(refusal(status))], { ...GONE, status, lacks: [LATE] }),
    ], { upload: COMPLETED }),
    upload('a completion that was lost, and then is answered ' + status + ', may have come', [
      failing([...parts(), complete(LOST), complete(refusal(status))], { ...GONE, status, has: [LATE] }),
    ], { upload: COMPLETED }),
  ]),

  upload('a last part that was lost, and then finds the upload gone, may have come where it ends that', [
    failing([...parts(0, 2), part(2, LOST), ask(2, refusal(404))], { ...GONE, status: 404, has: [LATE] }),
  ], { upload: { complete: false } }),

  upload('a completion that the API still works on is asked for again', [
    send([...parts(), complete(BUSY), complete(BUSY), complete()]),
  ], { upload: COMPLETED }),

  upload('a completion that the API works on for too long leaves the token, by which it ends later', [
    failing([...parts(), complete(BUSY), complete(BUSY)],
      { code: 'binary_session_conflict', status: 202, has: ['still works'] }, { out: DONE }),
    send([complete()]),
  ], { upload: COMPLETED, feature: [binary({ session: { attempts: 2 } })] }),

  upload('an answer of 202 that names no time to wait is the completion\'s', [
    send([...parts(), complete({ status: 202, record: {} })]),
  ], { upload: COMPLETED }),

  upload('a part over limit.buffer goes from the file itself, also when it goes again', [
    send([part(0), part(1, refusal(500)), part(1), part(2), complete()]),
  ], { options: { 'limit.buffer': PART - 1 } }),

  upload('the retry feature sends a part again by itself', [
    send([part(0), part(1, refusal(503)), part(1), part(2), complete()]),
  ], { upload: { bytes: ['raw', 'form'] }, feature: [...ONCE, { name: 'retry', active: true, delay: { min: 1, max: 2 } }] }),

  upload('the retry feature sends a part to its link again by itself', [
    send([part(0), part(1, refusal(503)), { req: { op: 'leg', part: 1 } }, part(2), complete()]),
  ], { upload: LINKED, feature: [...ONCE, { name: 'retry', active: true, delay: { min: 1, max: 2 } }] }),

]


const INCOMPLETE = { code: 'binary_parts_incomplete', status: 400 }

const PAGED = { headers: { link: '<?from=1>; rel="next"' } }


const LACKING: Case[] = [

  ...[400, 409, 422].flatMap((status) => [
    upload('a completion refused with ' + status + ' though each part is there fails as it was refused', [
      failing([...parts(), complete(refusal(status)), held([0, 1, 2])], { code: 'request_status', status }, { out: DONE }),
    ], { upload: { held: true } }),
    upload('a completion refused with ' + status + ' fails so where the API has no list of the parts', [
      failing([...parts(), complete(refusal(status))], { code: 'request_status', status }, { out: DONE }),
    ], { upload: { ...COMPLETED, held: false } }),
  ]),

  ...[401, 403].map((status) => upload('a completion refused with ' + status + ' has nothing to do with the parts', [
    failing([...parts(), complete(refusal(status))], { code: 'request_status', status }, { out: DONE }),
  ], { upload: COMPLETED })),

  ...[[1], [0, 2], [2]].map((lost) => upload('where a completion is refused, the API lacks part(s) ' + lost.join(' and ') +
    ', and only those go again', [
    send([...parts(), complete(refusal(400)), held([0, 1, 2].filter((n) => !lost.includes(n))),
      ...lost.map((n) => part(n)), complete()]),
  ], { upload: { held: true } })),

  upload('a completion lists what the last answer to each part said', [
    send([...parts(), complete(refusal(400)), held([1, 2]), part(0, refusal(500)), part(0), complete()]),
  ], { upload: { held: true, list: true } }),

  upload('parts that the API lacks also after they went again are named, and the token stays', [
    failing([...parts(), complete(refusal(400)), held([1]), part(0), part(2), complete(refusal(400))],
      { ...INCOMPLETE, has: [': #NO0, #NO2.', 'HTTP 400'] }, { out: DONE }),
    send([complete(refusal(400)), held([1]), part(0), part(2), complete()]),
  ], { upload: { held: true } }),

  upload('a list of the parts that cannot be read leaves the refusal', [
    failing([...parts(), complete(refusal(422)), { req: { op: 'held' }, res: refusal(403) }],
      { code: 'request_status', status: 422 }, { out: DONE }),
  ], { upload: { held: true } }),

  upload('a list of the parts that fails for now is asked for again', [
    send([...parts(), complete(refusal(400)), { req: { op: 'held' }, res: refusal(503) },
      complete(refusal(400)), held([0, 2]), part(1), complete()]),
  ], { upload: { held: true } }),

  upload('the list of the parts is read to its end where the paging feature is on', [
    send([...parts(), complete(refusal(400)), held([0], PAGED), held([1]), part(2), complete()]),
  ], { upload: { held: true }, feature: [binary(), { name: 'paging', active: true }] }),

  upload('the first page of the list is all of it where the paging feature is off', [
    send([...parts(), complete(refusal(400)), held([0], PAGED), part(1), part(2), complete()]),
  ], { upload: { held: true } }),

  upload('a part whose answer lacks what the completion lists of it ends the call, and does not count', [
    failing([part(0), part(1, { status: 204 })], { code: 'binary_session_conflict', has: ['part #NO1'] },
      { out: { token: { offset: PART } } }),
    send(flow(1)),
  ], { upload: { list: true } }),

]


const GIVEN_UP: Case[] = [

  ...[0, 1].map((went) => upload('an upload that ' + went + ' part(s) went of is given up by its own operation', [
    stopped(went),
    { do: 'give up', wire: [{ req: { op: 'abort' } }] },
    failing([ask(went, refusal(404))], { ...GONE, status: 404 }),
  ], { upload: { abort: true }, feature: ONCE })),

  upload('client.binary.abort() names the operation that gives an upload up, and sends nothing', [
    stopped(1),
    { do: 'abort', wire: [], out: { err: { ...NOT_ONE, has: ['#GIVEUP('] } } },
  ], { upload: { abort: true }, plugin: ['indirect'], feature: ONCE }),

  upload('client.binary.abort() says so where no operation gives an upload up', [
    stopped(1),
    { do: 'abort', wire: [], out: { err: { ...NOT_ONE, has: ['no operation'] } } },
  ], { session: { abort: null }, plugin: ['indirect'], feature: ONCE }),

]


// The features that keep something of a call.
const KEEPING = ['audit', 'debug', 'telemetry'].map((name) => ({ name, active: true }))

const SHOWN = { status: 500, body: 'no place #FAR/parts/2?sig=#SIG2' }

// The bytes that were written, with those of a part that the API refused.
const COUNTED = { count: 4, err: 1, bytes: { written: SIZE + PART } }

const RULES = (...ops: string[]): any => ({ name: 'rbac', active: true, deny: true, permissions: ['any'],
  rules: Object.fromEntries(ops.map((op) => [op, 'any'])) })

const OTHERS = ['#OPENOP', '#LOADOP', '#ENDOP']


const HELD: Case[] = [

  ...[['', []], [' where the cache feature is on', [{ name: 'cache', active: true }]]].map(([name, more]) =>
    upload('a link that is refused is asked for once more in each part, and none serves twice' + name, [
      send([part(0, refusal(403)), part(0), part(1, refusal(403)), part(1), part(2), complete()]),
    ], { upload: LINKED, feature: [...ONCE, ...more as any[]] })),

  upload('a part whose new link is refused as well ends the call, and the token stays', [
    failing([part(0), part(1, refusal(403)), part(1, refusal(403))], { code: 'binary_link_expired', status: 403 },
      { out: { token: { offset: PART } } }),
    send(flow(1)),
  ], { upload: LINKED }),

  upload('nothing shows the link of a part that failed', [
    failing([part(0), part(1, SHOWN)], { status: 500, has: ['no place'] }),
  ], { upload: LINKED, feature: [...ONCE, ...KEEPING] }),

  upload('a link that shows is found', [
    failing([part(0), part(1, SHOWN)], { status: 500, has: ['no place'] }),
  ], { upload: LINKED, feature: [...ONCE, ...KEEPING], options: { 'clean.active': false }, control: 'secret' }),

  upload('a header that no one stated is found at a link', [send(flow())], { upload: LINKED, control: 'bare' }),

  upload('a completion that lists each part whole lists it without its link', [send(flow())],
    { upload: { ...LINKED, list: true }, session: { complete: { item: null } } }),

  upload('each part is a call of its own operation, as is the completion', [
    send([part(0), part(1, refusal(500)), part(1), part(2), complete()], { out: { kept: {
      metrics: { ops: { '#WRITEOP': COUNTED, '#ENDOP': { count: 1, ok: 1 } } },
      audit: { records: ['#ANY', ...['ok', 'error', 'ok', 'ok', 'ok'].map((outcome) => ({ outcome }))] },
    } } }),
  ], { upload: { ...COMPLETED, apart: true },
    feature: [binary(), { name: 'metrics', active: true }, { name: 'audit', active: true }] }),

  ...[['allows', (...ops: string[]) => ({ options: { 'allow.op': ops } }), 'point_op_allow'],
    ['has a rule of', (...ops: string[]) => ({ feature: [binary(), RULES(...ops)] }), 'rbac_denied']].flatMap(
    ([name, only, code]: any) => [
      upload('an upload goes where the client ' + name + ' the operation of its parts', [send(flow())],
        { upload: { apart: true }, ...only(...OTHERS, '#PARTOP', '#WRITEOP') }),
      upload('an upload does not go where the client ' + name + ' any other operation', [
        failing([], { code }, { out: { token: { offset: 0 } } }),
      ], { upload: { apart: true }, ...only(...OTHERS) }),
      ...['#PARTOP', '#WRITEOP'].map((op) => upload('a part that a read hands a link out to is a write as well: the client ' +
        name + ' ' + op + ' alone', [failing([], { code })], { upload: { reads: true }, ...only(...OTHERS, op) })),
    ]),

  upload('write: false refuses an upload', [
    stopped(1),
    ...[{}, undefined].map((token) => failing([], { code: 'binary_denied' },
      { client: { feature: [binary({ write: false })] }, token })),
  ], { feature: ONCE }),

]


const MOCK = { name: 'test', active: true }

// How test mode states a stored file.
const stored = (size: number): any => ({ size, etag: '"' + hashOf('sha256:hex', 0, size).slice(0, 32) + '"' })

const mocked = (name: string, steps: any[], { mock, give, ...over }: any = {}): Case =>
  kase('test mode: ' + name, [{ do: 'open', give }, ...steps], { ...over, feature: [{ ...MOCK, ...mock }, binary()] })


const MOCKED: Case[] = [

  ...[[PARTS, ''], [[PART], ' in one part'], [[700], ' in one part that is not whole']].map(([cuts, name]: any) =>
    mocked('a file goes to its slot' + name, [send([], { out: { slot: stored(total(cuts)) } })],
      { file: { parts: cuts, part: PART } })),

  mocked('a file without a byte goes to its slot', [send([], { out: { slot: stored(0) } })],
    { upload: { ranged: false }, file: { parts: [0], part: PART } }),

  mocked('a file goes nowhere where the model names no slot for it', [send([], { out: { slot: null } })],
    { session: { slot: null } }),

  mocked('a file goes to its slot where no operation completes the upload', [send([], { out: { slot: stored(SIZE) } })],
    { session: { complete: null } }),

  mocked('an upload that was given up is gone', [
    { do: 'give up' },
    failing([], GONE, { out: { slot: null } }),
  ], { upload: { abort: true } }),

  mocked('a completion answers the record that the upload names', [send([], { out: { made: 'p2' } })],
    { upload: { made: true }, give: { '#MADE_id': 'p2' } }),

  mocked('a completion answers the first record where the upload names none', [send([], { out: { made: 'p1' } })],
    { upload: { made: true } }),

  mocked('a completion is refused where there is no record for the file to go to', [
    failing([], { status: 400, has: ['no #MADE'] }),
  ], { upload: { made: true }, mock: { empty: true } }),

]


const PARTS_CASES: Case[] = JSON.parse(JSON.stringify([
  ...FLOWS, ...SIZES, ...VALUES, ...RESUMED, ...AGAIN, ...LACKING, ...GIVEN_UP, ...HELD, ...MOCKED,
]))


export {
  PARTS_CASES,
}
