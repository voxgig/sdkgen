// How a file goes by a link that an API's answer hands out, and in an upload
// session at one: the sets `link` and `session` of the corpus's `binary` section.
// A generated SDK's `LinkCorpus` suite runs them, and says what each key means.


type Case = Record<string, any>


const SIZE = 70000

const ETAG = '"v1"'

const OCTETS = 'application/octet-stream'

const BINARY = { name: 'binary', active: true }

// The URL of the nth link that a case hands out.
const at = (n: number): string => '#FAR/files/take?sig=#SIG' + n


// The request for a link, answered with one whose parts are `link`.
const ask = (link: any = {}, req: any = {}): any => ({ req: { to: 'api', ...req }, res: { link } })

// The file as storage answers it, or `size` bytes of it `from` an offset.
const file = (headers: any = {}): any => ({
  headers: { 'content-type': OCTETS, 'content-length': String(SIZE), etag: ETAG, ...headers }, body: {},
})

const part = (from: number, size: number, headers: any = {}): any => ({
  status: 206, body: { from, size },
  headers: { 'content-type': OCTETS, 'content-length': String(size), etag: ETAG,
    'content-range': 'bytes ' + from + '-' + (from + size - 1) + '/' + SIZE, ...headers },
})

// A read of the file at the last link, whose URL a case need not say.
const get = (res: any = file(), req: any = {}): any => ({ req: { to: 'far', method: 'GET', ...req }, res })

const refusal = (status: number, body = 'the far end says no'): any => ({ status, body })

const read = (name: string, steps: any[], over: any = {}): Case => ({
  name, slot: { way: 'read' }, feature: [BINARY], file: { size: SIZE }, steps, ...over,
})

const bytes = (wire: any[], over: any = {}): any => ({ do: 'bytes', wire, out: { bytes: {} }, ...over })

const failing = (wire: any[], err: any, over: any = {}): any => ({ do: 'bytes', wire, out: { err }, ...over })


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


const READS: Case[] = [

  read('a file is read at the link that an operation answers, and nothing of the API goes with it', [
    bytes([ask(), get(file({ 'content-disposition': 'attachment; filename="take.bin"' }))], {
      out: { bytes: {}, info: { status: 200, size: SIZE, type: OCTETS, etag: ETAG, name: 'take.bin' } },
    }),
  ]),

  read('the file is asked for as it is stored', [
    bytes([ask(), get(file(), { headers: { 'accept-encoding': 'identity' } })]),
  ]),

  read('a range goes to the file, and to the API it does not', [
    bytes([ask({}, { headers: { range: null } }), get(part(10, 5), { headers: { range: 'bytes=10-14' } })], {
      opts: { range: { start: 10, length: 5 } },
      out: { bytes: { from: 10, size: 5 }, info: { range: { start: 10, end: 14, total: SIZE }, size: SIZE } },
    }),
  ]),

  read('a condition goes with the request for the link, and not to the file', [
    bytes([ask({}, { headers: { 'if-match': '"r1"', 'if-none-match': null } }), get()], {
      opts: { ifMatch: '"r1"' },
    }),
  ]),

  read('an action is asked for its link at each call', [
    bytes([ask(), get()]),
    bytes([ask(), get()]),
  ], { slot: { way: 'read', kind: 'action' } }),

  read('the answer of a load is the record of the entity, and its link serves the next call', [
    bytes([ask(), get()], { out: { bytes: {}, record: { link: { href: at(1) } } } }),
    bytes([get()]),
  ], { slot: { way: 'read', kind: 'load' } }),

  ...ENDS.map(([name, expires, serves]) =>
    read('the link of a record that ends ' + name + ' ' + (serves ? 'serves' : 'is asked for again'), [
      { do: 'call', wire: [ask({ expires })] },
      bytes(serves ? [get()] : [ask(), get()]),
    ], { slot: { way: 'read', kind: 'load' }, fact: { expires: 'link.until' } })),

  read('an end that stood in a header went with its answer, so the link is asked for again', [
    { do: 'call', wire: [ask({ expires: { in: 3600 } })] },
    bytes([ask({ expires: { in: 3600 } }), get()]),
  ], { slot: { way: 'read', kind: 'load' }, fact: { expires: 'header:x-until' } }),

  read('a link that has just been answered is used whatever its end', [
    bytes([ask({ expires: { in: 5 } }), get()]),
  ], { fact: { expires: 'link.until' } }),

  read('the record of a create holds the only link that there is, and it is not asked for', [
    { do: 'call', wire: [ask({ expires: { in: 5 } })] },
    bytes([get()]),
    bytes([get()]),
  ], { slot: { way: 'read', kind: 'record' }, fact: { expires: 'link.until' } }),

]


// The checks that every case is held to find something here, or they find nothing anywhere.
const CONTROLS: Case[] = [

  read('with masking off, an error shows the link, and the check of secrets finds it', [
    failing([ask(), get(refusal(500, 'no file at #SIG1'))], { code: 'binary_link_failed', status: 500 }),
  ], { control: 'secret', options: { 'clean.active': false } }),

  read('a header added below the SDK is found by the check of a bare request', [
    bytes([ask(), get()]),
  ], { control: 'bare' }),

  read('a request too many, or one too few, is found by the check of the wire', [
    failing([ask()], { status: -1 }),
    bytes([ask(), get(), get()]),
  ], { control: 'wire', slot: { way: 'read', kind: 'action' } }),

]


const LINK_CASES: Case[] = [...READS, ...CONTROLS]

const LINK_SESSION_CASES: Case[] = []


export {
  LINK_CASES,
  LINK_SESSION_CASES,
}
