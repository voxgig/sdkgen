
// The body codec contract as data: a point's body, the request data, and the
// content type and bytes that must be sent, with the multipart boundary fixed
// to BOUNDARY. Bytes are written as latin1 strings. In `data`, `{ $source }`
// is a source built by the target's constructor (`blob: true` from a Blob),
// and `{ $bytes }` plain bytes.

type CodecCase = {
  name: string
  side: 'request'
  op?: string
  body: any
  data: any
  match?: any
  type?: string
  wire?: string
  error?: string
}


const MULTIPART = {
  kind: 'multipart', media: 'multipart/form-data', fields: [
    { name: 'file', binary: true, media: 'audio/wav' },
    { name: 'tags', list: true },
    { name: 'title' },
  ],
}

const FORM = {
  kind: 'form', media: 'application/x-www-form-urlencoded', fields: [
    { name: 'ids', join: ',' },
    { name: 'name' },
    { name: 'tags', list: true },
  ],
}

// Fields that send a list or a map in brackets, beside one that sends JSON text.
const DEEP_FIELDS = [
  { name: 'address', style: 'deepObject' },
  { name: 'expand', style: 'deepObject', list: true },
  { name: 'items', style: 'deepObject', media: 'text/plain' },
  { name: 'files', style: 'deepObject', binary: true, list: true },
  { name: 'note' },
]

const DEEP_FORM = { kind: 'form', media: 'application/x-www-form-urlencoded', fields: DEEP_FIELDS }

const DEEP_MULTIPART = { kind: 'multipart', media: 'multipart/form-data', fields: DEEP_FIELDS }

const MP_TYPE = 'multipart/form-data; boundary=BOUNDARY'

const RIFF = 'RIFF\u0000\u00ff\r\n'


function part(head: string, content: string): string {
  return '--BOUNDARY\r\n' + head + '\r\n\r\n' + content + '\r\n'
}

const END = '--BOUNDARY--\r\n'


const CODEC_CASES: CodecCase[] = [
  {
    name: 'form: declared fields in model order, then the rest in code point order',
    side: 'request', body: FORM,
    data: { zeta: 'z', name: 'a b&c', tags: ['x', 'y'], ids: [1, 2, 3], extra: true },
    type: 'application/x-www-form-urlencoded',
    wire: 'ids=1%2C2%2C3&name=a+b%26c&tags=x&tags=y&extra=true&zeta=z',
  },
  {
    name: 'form: UTF-8, then every byte outside the unreserved set escaped',
    side: 'request', body: FORM,
    data: { name: 'caf\u00e9 *-._~/' },
    type: 'application/x-www-form-urlencoded',
    wire: 'name=caf%C3%A9+*-._%7E%2F',
  },
  {
    name: 'form: null is omitted, a map is JSON',
    side: 'request', body: FORM,
    data: { name: null, meta: { k: 1 } },
    type: 'application/x-www-form-urlencoded',
    wire: 'meta=%7B%22k%22%3A1%7D',
  },
  {
    name: 'form: no data is an empty body',
    side: 'request', body: FORM, data: {},
    type: 'application/x-www-form-urlencoded',
    wire: '',
  },
  {
    name: 'form: a source in a field not declared binary is refused',
    side: 'request', body: FORM,
    data: { name: { $source: 'x' } },
    error: 'binary_source_refused',
  },
  {
    name: 'form: a deepObject field goes out in brackets, and any other as before',
    side: 'request', body: DEEP_FORM,
    data: {
      note: { k: 1 }, items: [{ price: 'p1', quantity: 2 }, 'x'], expand: ['a', 'b c'],
      address: { city: 'Cork', geo: { at: [1, 2] } },
    },
    type: 'application/x-www-form-urlencoded',
    wire: 'address%5Bcity%5D=Cork&address%5Bgeo%5D%5Bat%5D%5B%5D=1&address%5Bgeo%5D%5Bat%5D%5B%5D=2' +
      '&expand%5B%5D=a&expand%5B%5D=b+c&items%5B0%5D%5Bprice%5D=p1&items%5B0%5D%5Bquantity%5D=2' +
      '&items%5B1%5D=x&note=%7B%22k%22%3A1%7D',
  },
  {
    name: 'form: under deepObject a plain value keeps its name, a null and an empty list or map send nothing',
    side: 'request', body: DEEP_FORM,
    data: { address: { a: null, b: '', c: {}, d: [] }, expand: [], items: 'one' },
    type: 'application/x-www-form-urlencoded',
    wire: 'address%5Bb%5D=&items=one',
  },
  {
    name: 'form: a source in a deepObject field is refused',
    side: 'request', body: DEEP_FORM,
    data: { address: { a: { $source: 'x' } } },
    error: 'binary_source_refused',
  },
  {
    name: 'multipart: a deepObject field is a part for each pair, with the type its field declares',
    side: 'request', body: DEEP_MULTIPART,
    data: {
      address: { city: 'Cork' }, expand: ['a'], items: [{ price: 'p1' }],
      files: [{ $source: 'one', name: 'a.txt', type: 'text/plain' }, { $bytes: 'two' }],
    },
    type: MP_TYPE,
    wire: part('Content-Disposition: form-data; name="address[city]"', 'Cork') +
      part('Content-Disposition: form-data; name="expand[]"', 'a') +
      part('Content-Disposition: form-data; name="items[0][price]"\r\nContent-Type: text/plain', 'p1') +
      part('Content-Disposition: form-data; name="files[]"; filename="a.txt"\r\n' +
        'Content-Type: text/plain', 'one') +
      part('Content-Disposition: form-data; name="files[]"\r\nContent-Type: application/octet-stream',
        'two') + END,
  },
  {
    name: 'multipart: a file inside the map of a deepObject field is refused',
    side: 'request', body: DEEP_MULTIPART,
    data: { files: { a: { $source: 'x' } } },
    error: 'request_body_encode',
  },
  {
    name: 'multipart: a file part, a list and a text field',
    side: 'request', body: MULTIPART,
    data: {
      title: 'Pilot', tags: ['a', 'b'],
      file: { $source: RIFF, name: '/home/me/pilot.wav', type: 'audio/wav' },
    },
    type: MP_TYPE,
    wire: part('Content-Disposition: form-data; name="file"; filename="pilot.wav"\r\n' +
      'Content-Type: audio/wav', RIFF) +
      part('Content-Disposition: form-data; name="tags"', 'a') +
      part('Content-Disposition: form-data; name="tags"', 'b') +
      part('Content-Disposition: form-data; name="title"', 'Pilot') + END,
  },
  {
    name: 'multipart: a quote, a line break or a backslash in a name cannot break out',
    side: 'request', body: MULTIPART,
    data: {
      'a"b\r\nX-Evil: 1\\': 'v',
      file: { $source: 'x', name: 'we"ird\r\n.wav' },
    },
    type: MP_TYPE,
    wire: part('Content-Disposition: form-data; name="file"; filename="we%22ird%0D%0A.wav"\r\n' +
      'Content-Type: audio/wav', 'x') +
      part('Content-Disposition: form-data; name="a%22b%0D%0AX-Evil: 1%5C"', 'v') + END,
  },
  {
    name: 'multipart: a file name is its base name, from either separator',
    side: 'request', body: MULTIPART,
    data: { file: { $source: 'x', name: 'C:\\Users\\me\\take two.wav', type: 'audio/x-wav' } },
    type: MP_TYPE,
    wire: part('Content-Disposition: form-data; name="file"; filename="take two.wav"\r\n' +
      'Content-Type: audio/x-wav', 'x') + END,
  },
  {
    name: 'multipart: a withheld name sends no filename, and the field\'s type',
    side: 'request', body: MULTIPART,
    data: { file: { $source: 'x' } },
    type: MP_TYPE,
    wire: part('Content-Disposition: form-data; name="file"\r\nContent-Type: audio/wav', 'x') + END,
  },
  {
    name: 'multipart: a name that is all path is withheld',
    side: 'request', body: MULTIPART,
    data: { file: { $source: 'x', name: '/tmp/' } },
    type: MP_TYPE,
    wire: part('Content-Disposition: form-data; name="file"\r\nContent-Type: audio/wav', 'x') + END,
  },
  {
    name: 'multipart: a part with no declared type is application/octet-stream',
    side: 'request',
    body: { kind: 'multipart', media: 'multipart/form-data', fields: [{ name: 'doc', binary: true }] },
    data: { doc: { $bytes: '%PDF' } },
    type: MP_TYPE,
    wire: part('Content-Disposition: form-data; name="doc"\r\nContent-Type: application/octet-stream',
      '%PDF') + END,
  },
  {
    name: 'multipart: a path-shaped string is content, never a path',
    side: 'request', body: MULTIPART,
    data: { file: '/etc/passwd' },
    type: MP_TYPE,
    wire: part('Content-Disposition: form-data; name="file"\r\nContent-Type: audio/wav',
      '/etc/passwd') + END,
  },
  {
    name: 'multipart: a media type with a line break is refused',
    side: 'request', body: MULTIPART,
    data: { file: { $source: 'x', type: 'audio/wav\r\nX-Evil: 1' } },
    error: 'binary_source_refused',
  },
  {
    name: 'multipart: a source outside a binary field is refused',
    side: 'request', body: MULTIPART,
    data: { title: { $source: 'x' } },
    error: 'binary_source_refused',
  },
  {
    name: 'multipart: a source nested in other data is refused',
    side: 'request', body: MULTIPART,
    data: { meta: { inner: [{ $source: 'x' }] } },
    error: 'binary_source_refused',
  },
  {
    name: 'multipart: a source in the match is refused',
    side: 'request', body: MULTIPART,
    data: {}, match: { id: { $source: 'x' } },
    error: 'binary_source_refused',
  },
  {
    name: 'multipart: a list of files is a part each',
    side: 'request',
    body: { kind: 'multipart', media: 'multipart/form-data', fields: [{ name: 'files', binary: true, list: true }] },
    data: { files: [{ $source: 'one', name: 'a.txt', type: 'text/plain' }, { $bytes: 'two' }] },
    type: MP_TYPE,
    wire: part('Content-Disposition: form-data; name="files"; filename="a.txt"\r\n' +
      'Content-Type: text/plain', 'one') +
      part('Content-Disposition: form-data; name="files"\r\nContent-Type: application/octet-stream',
        'two') + END,
  },
  {
    name: 'multipart: a Blob source keeps its name and type',
    side: 'request', body: MULTIPART,
    data: { file: { $source: RIFF, blob: true, name: 'b.wav', type: 'audio/wave' } },
    type: MP_TYPE,
    wire: part('Content-Disposition: form-data; name="file"; filename="b.wav"\r\n' +
      'Content-Type: audio/wave', RIFF) + END,
  },
  {
    name: 'multipart: numbers and booleans as text, a map as JSON',
    side: 'request', body: MULTIPART,
    data: { title: 7, live: false, meta: { a: [1] } },
    type: MP_TYPE,
    wire: part('Content-Disposition: form-data; name="title"', '7') +
      part('Content-Disposition: form-data; name="live"', 'false') +
      part('Content-Disposition: form-data; name="meta"', '{"a":[1]}') + END,
  },
  {
    name: 'multipart: no parts is the closing delimiter alone',
    side: 'request', body: MULTIPART, data: {},
    type: MP_TYPE,
    wire: END,
  },
  {
    name: 'raw: a source is sent as its bytes',
    side: 'request', op: 'update',
    body: { kind: 'raw', media: 'audio/wav', binary: true },
    data: { $body: { $source: RIFF, type: 'audio/wav' } },
    type: 'audio/wav',
    wire: RIFF,
  },
  {
    name: 'raw: text is sent as the string it is',
    side: 'request', op: 'update',
    body: { kind: 'raw', media: 'text/vtt' },
    data: { $body: 'WEBVTT' },
    type: 'text/vtt',
    wire: 'WEBVTT',
  },
  {
    name: 'json: a source is refused',
    side: 'request',
    body: { kind: 'json', media: 'application/json' },
    data: { title: 'x', file: { $source: 'x' } },
    error: 'binary_source_refused',
  },
]


export type {
  CodecCase,
}



// A model with every kind of body point, for generating an SDK that drives
// them: a multipart create carrying a file, a form action, raw text read and
// written, raw bytes read and written by action, and an entity whose own
// load answers bytes.
const CODEC_MODEL = `
main: kit: entity: episode: {
  alias: field: {}
  name: "episode"
  id: { field: "id", name: "id" }
  field: {
    id:    { name: "id",    kind: "field", type: "\`$STRING\`", required: true }
    title: { name: "title", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {
    load: {
      name: "load"
      points: [
        {
          g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "e01" } ] }
          m: "GET", o: "/episode/{id}", s: [{ lit: "episode" }, { var: "id" }]
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
        {
          g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "e01" } ] }
          m: "GET", o: "/episode/{id}/audio", s: [{ lit: "episode" }, { var: "id" }, { lit: "audio" }]
          q: { "$action": "audio", exist: ["id"] }
          rs: { kind: "raw", media: "audio/wav", binary: true }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
        {
          g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "e01" } ] }
          m: "GET", o: "/episode/{id}/transcript", s: [{ lit: "episode" }, { var: "id" }, { lit: "transcript" }]
          q: { "$action": "transcript", exist: ["id"] }
          rs: { kind: "raw", media: "text/vtt" }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
      ]
    }
    create: {
      name: "create"
      points: [
        {
          g: {}, m: "POST", o: "/episode", s: [{ lit: "episode" }]
          rb: { kind: "multipart", media: "multipart/form-data", fields: [
            { name: "audio", binary: true, media: "audio/wav" }
            { name: "tags", list: true }
            { name: "title" }
          ] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
        {
          g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "e01" } ] }
          m: "POST", o: "/episode/{id}/note", s: [{ lit: "episode" }, { var: "id" }, { lit: "note" }]
          q: { "$action": "note", exist: ["id"] }
          rb: { kind: "form", media: "application/x-www-form-urlencoded", fields: [
            { name: "ids", join: "," }
            { name: "note" }
            { name: "topics", list: true }
          ] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
      ]
    }
    update: {
      name: "update"
      points: [
        {
          g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "e01" } ] }
          m: "PUT", o: "/episode/{id}", s: [{ lit: "episode" }, { var: "id" }]
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
        {
          g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "e01" } ] }
          m: "PUT", o: "/episode/{id}/audio", s: [{ lit: "episode" }, { var: "id" }, { lit: "audio" }]
          q: { "$action": "audio", exist: ["id"] }
          rb: { kind: "raw", media: "audio/wav", binary: true }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
        {
          g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "e01" } ] }
          m: "PUT", o: "/episode/{id}/transcript", s: [{ lit: "episode" }, { var: "id" }, { lit: "transcript" }]
          q: { "$action": "transcript", exist: ["id"] }
          rb: { kind: "raw", media: "text/vtt" }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
      ]
    }
  }
}

main: kit: entity: artwork: {
  alias: field: {}
  name: "artwork"
  id: { field: "id", name: "id" }
  field: {
    id: { name: "id", kind: "field", type: "\`$STRING\`", required: true }
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
  }
  op: {
    load: {
      name: "load"
      points: [ {
        g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "a01" } ] }
        m: "GET", o: "/artwork/{id}", s: [{ lit: "artwork" }, { var: "id" }]
        rs: { kind: "raw", media: "image/png", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    update: {
      name: "update"
      points: [ {
        g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "a01" } ] }
        m: "PUT", o: "/artwork/{id}", s: [{ lit: "artwork" }, { var: "id" }]
        rb: { kind: "raw", media: "image/png", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: flow: BasicEpisodeFlow: { entity: "episode", kind: "basic", name: "BasicEpisodeFlow", step: [] }

main: kit: flow: BasicArtworkFlow: { entity: "artwork", kind: "basic", name: "BasicArtworkFlow", step: [] }

# The file flows apidef writes for these entities (its fileSteps rule,
# apidef ts/src/transform/flowstep.ts, pinned there by test/flow-file-step.tsv):
# the multipart create sends the audio field and its slot is read; each slot,
# then each text body, is written and read back; with no create, the write is
# off and the read only checks that content arrives.
main: kit: flow: FileEpisodeFlow: {
  entity: "episode", kind: "file", name: "FileEpisodeFlow"
  step: [
    { o: "create", i: { ref: "episode_ref01" }, m: {}, d: {}, s: [], v: []
      f: [ { via: "field", action: "", field: "audio", dir: "put", content: "bytes", size: 512, seed: 1 } ] }
    { o: "load", i: { ref: "episode_ref01", suffix: "_tf0" }, m: { id: "episode01" }, d: {}, s: [], v: []
      f: [ { via: "slot", action: "audio", dir: "get", content: "bytes", size: 512, seed: 1 } ] }
    { o: "update", i: { ref: "episode_ref01", suffix: "_tf1" }, m: { id: "episode01" }, d: {}, s: [], v: []
      f: [ { via: "slot", action: "audio", dir: "put", content: "bytes", size: 512, seed: 2 } ] }
    { o: "load", i: { ref: "episode_ref01", suffix: "_tf2" }, m: { id: "episode01" }, d: {}, s: [], v: []
      f: [ { via: "slot", action: "audio", dir: "get", content: "bytes", size: 512, seed: 2 } ] }
    { o: "update", i: { ref: "episode_ref01", suffix: "_tf3" }, m: { id: "episode01" }, d: {}, s: [], v: []
      f: [ { via: "body", action: "transcript", dir: "put", content: "text", size: 192, seed: 3 } ] }
    { o: "load", i: { ref: "episode_ref01", suffix: "_tf4" }, m: { id: "episode01" }, d: {}, s: [], v: []
      f: [ { via: "body", action: "transcript", dir: "get", content: "text", size: 192, seed: 3 } ] }
  ]
}

main: kit: flow: FileArtworkFlow: {
  entity: "artwork", kind: "file", name: "FileArtworkFlow"
  step: [
    { a: false, o: "update", i: { ref: "artwork_ref01", suffix: "_tf0" }, m: { id: "artwork01" }, d: {}, s: [], v: []
      f: [ { via: "slot", action: "", dir: "put", content: "bytes", size: 512, seed: 1 } ] }
    { o: "load", i: { ref: "artwork_ref01", suffix: "_tf1" }, m: { id: "artwork01" }, d: {}, s: [], v: []
      f: [ { via: "slot", action: "", dir: "get", content: "bytes" } ] }
  ]
}
`


// A form and a multipart body whose fields send a list or a map in brackets.
const DEEP_MODEL = `
main: kit: entity: parcel: {
  alias: field: {}
  name: "parcel"
  id: { field: "id", name: "id" }
  field: {
    id:    { name: "id",    kind: "field", type: "\`$STRING\`", required: true }
    title: { name: "title", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {
    create: { name: "create", points: [ {
      g: {}, m: "POST", o: "/parcel", s: [{ lit: "parcel" }]
      rb: { kind: "form", media: "application/x-www-form-urlencoded", fields: [
        { name: "address", style: "deepObject" }
        { name: "expand", style: "deepObject", list: true }
        { name: "title" }
      ] }
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
    update: { name: "update", points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "p01" } ] }
      m: "PUT", o: "/parcel/{id}", s: [{ lit: "parcel" }, { var: "id" }]
      rb: { kind: "multipart", media: "multipart/form-data", fields: [
        { name: "address", style: "deepObject" }
        { name: "expand", style: "deepObject", list: true }
        { name: "label", binary: true, media: "image/png" }
      ] }
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
  }
}

main: kit: flow: BasicParcelFlow: { entity: "parcel", kind: "basic", name: "BasicParcelFlow", step: [] }
`


// The kept-record case: a multipart create on an entity with no load, which
// must not run; one whose load needs a parameter the create does not take,
// beside a slot its part fills; and a create with no body, the same way.
const KEPT_MODEL = `
main: kit: entity: album: {
  alias: field: {}
  name: "album"
  id: { field: "id", name: "id" }
  field: {
    id:       { name: "id",       kind: "field", type: "\`$STRING\`", required: true }
    label_id: { name: "label_id", kind: "field", type: "\`$STRING\`" }
    title:    { name: "title",    kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "label_id": { h: 'Label Id', n: "label_id", r: false, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {
    load: {
      name: "load"
      points: [ {
        g: { params: [
          { k: "param", n: "label_id", or: "label_id", r: true, t: "\`$STRING\`", ex: "lb01" }
          { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "al01" }
        ] }
        m: "GET", o: "/label/{label_id}/album/{id}"
        s: [{ lit: "label" }, { var: "label_id" }, { lit: "album" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    create: {
      name: "create"
      points: [ {
        g: {}, m: "POST", o: "/album", s: [{ lit: "album" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: entity: clip: {
  alias: field: {}
  name: "clip"
  id: { field: "id", name: "id" }
  field: {
    id:    { name: "id",    kind: "field", type: "\`$STRING\`", required: true }
    title: { name: "title", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {
    create: {
      name: "create"
      points: [ {
        g: {}, m: "POST", o: "/clip", s: [{ lit: "clip" }]
        rb: { kind: "multipart", media: "multipart/form-data", fields: [
          { name: "media", binary: true, media: "video/mp4" }
          { name: "title" }
        ] }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: entity: track: {
  alias: field: {}
  name: "track"
  id: { field: "id", name: "id" }
  field: {
    id:       { name: "id",       kind: "field", type: "\`$STRING\`", required: true }
    album_id: { name: "album_id", kind: "field", type: "\`$STRING\`" }
    title:    { name: "title",    kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "album_id": { h: 'Album Id', n: "album_id", r: false, t: "\`$STRING\`" }
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {
    load: {
      name: "load"
      points: [ {
        g: { params: [
          { k: "param", n: "album_id", or: "album_id", r: true, t: "\`$STRING\`", ex: "al01" }
          { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "t01" }
        ] }
        m: "GET", o: "/album/{album_id}/track/{id}"
        s: [{ lit: "album" }, { var: "album_id" }, { lit: "track" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      }
      {
        g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "t01" } ] }
        m: "GET", o: "/track/{id}/audio", s: [{ lit: "track" }, { var: "id" }, { lit: "audio" }]
        q: { "$action": "audio", exist: ["id"] }
        rs: { kind: "raw", media: "audio/wav", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    create: {
      name: "create"
      points: [ {
        g: {}, m: "POST", o: "/track", s: [{ lit: "track" }]
        rb: { kind: "multipart", media: "multipart/form-data", fields: [
          { name: "audio", binary: true, media: "audio/wav" }
          { name: "title" }
        ] }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: flow: BasicAlbumFlow: { entity: "album", kind: "basic", name: "BasicAlbumFlow", step: [] }

main: kit: flow: BasicClipFlow: { entity: "clip", kind: "basic", name: "BasicClipFlow", step: [] }

main: kit: flow: BasicTrackFlow: { entity: "track", kind: "basic", name: "BasicTrackFlow", step: [] }
`


// Upload sessions, in the shape apidef writes for an entity whose append
// speaks a dialect (its `session` fact, apidef docs/reference/model.md,
// ModelSession): JSON create, load and remove, and a PATCH append whose
// dialect headers are switched off as arguments (`a: false`). `upload` speaks
// tus 1.0.0, as the example app's does; `part` speaks the IETF draft.
const SESSION_MODEL = sessionEntity('upload', 'tus', 'application/offset+octet-stream',
  ['tus_resumable', 'Tus-Resumable'], ['upload_offset', 'Upload-Offset']) +
  sessionEntity('part', 'ietf', 'application/partial-upload',
    ['upload_complete', 'Upload-Complete'], ['upload_offset', 'Upload-Offset'])


function sessionEntity(name: string, dialect: string, media: string, ...own: [string, string][]):
  string {
  const id = `{ k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "${name}01" }`
  const trace = `{ k: "query", n: "trace", or: "trace", r: false, t: "\`$STRING\`" }`
  const headers = own.map(([n, or]) =>
    `{ k: "header", n: "${n}", or: "${or}", r: true, t: "\`$STRING\`", a: false }`).join(' ')
  return `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  session: { dialect: "${dialect}", append: "update", offset: "load" }
  field: {
    id:     { name: "id",     kind: "field", type: "\`$STRING\`", required: true }
    size:   { name: "size",   kind: "field", type: "\`$INTEGER\`" }
    offset: { name: "offset", kind: "field", type: "\`$INTEGER\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "offset": { h: 'Offset', n: "offset", r: false, t: "\`$INTEGER\`", ro: true }
    "size": { h: 'Size', n: "size", r: true, t: "\`$INTEGER\`" }
  }
  op: {
    create: { name: "create", points: [ {
      g: {}, m: "POST", o: "/${name}", s: [{ lit: "${name}" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
    load: { name: "load", points: [ {
      g: { params: [ ${id} ], query: [ ${trace} ] }
      m: "GET", o: "/${name}/{id}", s: [{ lit: "${name}" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
    update: { name: "update", points: [ {
      g: { params: [ ${id} ], query: [ ${trace} ], header: [ ${headers} ] }
      m: "PATCH", o: "/${name}/{id}", s: [{ lit: "${name}" }, { var: "id" }]
      q: { exist: ["id"] }
      rb: { kind: "raw", media: "${media}", binary: true }
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
    remove: { name: "remove", points: [ {
      g: { params: [ ${id} ] }
      m: "DELETE", o: "/${name}/{id}", s: [{ lit: "${name}" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
  }
}

main: kit: flow: Basic${name[0].toUpperCase() + name.slice(1)}Flow: { entity: "${name}", kind: "basic", name: "Basic${name[0].toUpperCase() + name.slice(1)}Flow", step: [] }
`
}


// A slot whose endpoints take arguments outside their path: one renamed, one
// under a name no identifier spells, and some that a call may leave out.
// The plain load beside it needs one that the slot does not take.
const LEDGER_MODEL = ledgerEntity()


function ledgerEntity(): string {
  const arg = (kind: string, name: string, wire: string, required: boolean, type = 'STRING') =>
    `{ k: "${kind}", n: "${name}", or: "${wire}", r: ${required}, t: "\`$${type}\`" }`
  const id = `{ k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "l01" }`
  const path = arg('query', 'path', 'path', true)
  const region = arg('header', 'x_region', 'X-Region', true)
  return `
main: kit: entity: ledger: {
  alias: field: {}
  name: "ledger"
  id: { field: "id", name: "id" }
  field: {
    id:    { name: "id",    kind: "field", type: "\`$STRING\`", required: true }
    label: { name: "label", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "label": { h: 'Label', n: "label", r: false, t: "\`$STRING\`" }
  }
  op: {
    load: { name: "load", points: [
      {
        g: {
          params: [ ${id} ]
          query: [ ${arg('query', 'page_size', 'pageSize', false, 'INTEGER')} ${path} ]
          header: [ ${region} ]
          cookie: [ ${arg('cookie', 'viewer_token', 'viewerToken', false)} ]
        }
        m: "GET", o: "/ledger/{id}/content", s: [{ lit: "ledger" }, { var: "id" }, { lit: "content" }]
        q: { "$action": "content", exist: ["id", "path", "x_region"] }
        rs: { kind: "raw", media: "application/zip", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      }
      {
        g: {
          params: [ ${id} ]
          query: [ ${arg('query', 'as_of', 'asOf', true)} ${arg('query', 'page_size', 'pageSize', false, 'INTEGER')} ]
          header: [ ${arg('header', 'x_region', 'X-Region', false)} ]
        }
        m: "GET", o: "/ledger/{id}", s: [{ lit: "ledger" }, { var: "id" }]
        q: { exist: ["as_of", "id"] }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      }
    ] }
    update: { name: "update", points: [ {
      g: {
        params: [ ${id} ]
        query: [ ${path} ${arg('query', 'summary', 'summary', false)} ]
        header: [ ${arg('header', 'X-Trace', 'X-Trace', true)} ${region} ]
      }
      m: "PUT", o: "/ledger/{id}/content", s: [{ lit: "ledger" }, { var: "id" }, { lit: "content" }]
      q: { "$action": "content", exist: ["X-Trace", "id", "path", "x_region"] }
      rb: { kind: "raw", media: "application/zip", binary: true }
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
    create: { name: "create", points: [ {
      m: "POST", o: "/ledger", s: [{ lit: "ledger" }]
      rs: { kind: "json", media: "application/json" }
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
    remove: { name: "remove", points: [ {
      g: { params: [ ${id} ] }
      m: "DELETE", o: "/ledger/{id}", s: [{ lit: "ledger" }, { var: "id" }]
      q: { exist: ["id"] }
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
  }
}

main: kit: flow: BasicLedgerFlow: { entity: "ledger", kind: "basic", name: "BasicLedgerFlow", step: [] }

main: kit: flow: FileLedgerFlow: {
  entity: "ledger", kind: "file", name: "FileLedgerFlow"
  step: [
    { o: "create", i: { ref: "ledger_ref01" }, m: {}, d: {}, s: [], v: [] }
    { o: "update", i: { ref: "ledger_ref01", suffix: "_tf0" }, m: { id: "ledger01" }, d: {}, s: [], v: []
      f: [ { via: "slot", action: "content", dir: "put", content: "bytes", size: 512, seed: 1 } ] }
    { o: "load", i: { ref: "ledger_ref01", suffix: "_tf1" }, m: { id: "ledger01" }, d: {}, s: [], v: []
      f: [ { via: "slot", action: "content", dir: "get", content: "bytes", size: 512, seed: 1 } ] }
    { o: "remove", i: { ref: "ledger_ref01", suffix: "_rm0" }, m: { id: "ledger01" }, d: {}, s: [], v: [] }
  ]
}
`
}


// The example app's upload session (ts/test/podcastdemo/app), as apidef would
// write it from the app's definition once it writes the session fact: tus
// 1.0.0 on PATCH /api/upload/{upload_id}, its dialect headers switched off.
const APP_SESSION_MODEL = `
main: kit: entity: upload: {
  alias: field: {}
  name: "upload"
  id: { field: "id", name: "upload_id" }
  session: { dialect: "tus", append: "update", offset: "load" }
  field: {
    id:         { name: "id",         kind: "field", type: "\`$STRING\`", required: true }
    show_id:    { name: "show_id",    kind: "field", type: "\`$STRING\`" }
    episode_id: { name: "episode_id", kind: "field", type: "\`$STRING\`" }
    slot:       { name: "slot",       kind: "field", type: "\`$STRING\`" }
    size:       { name: "size",       kind: "field", type: "\`$INTEGER\`" }
    offset:     { name: "offset",     kind: "field", type: "\`$INTEGER\`" }
  }
  fields: {
    "episode_id": { h: 'Episode Id', n: "episode_id", r: true, t: "\`$STRING\`" }
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "offset": { h: 'Offset', n: "offset", r: false, t: "\`$INTEGER\`", ro: true }
    "show_id": { h: 'Show Id', n: "show_id", r: true, t: "\`$STRING\`" }
    "size": { h: 'Size', n: "size", r: true, t: "\`$INTEGER\`" }
    "slot": { h: 'Slot', n: "slot", r: false, t: "\`$STRING\`" }
  }
  op: {
    create: { name: "create", points: [ {
      g: {}, m: "POST", o: "/api/upload", s: [{ lit: "api" }, { lit: "upload" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "upload_id", or: "upload_id", r: true, t: "\`$STRING\`", ex: "u01" } ] }
      m: "GET", o: "/api/upload/{upload_id}", s: [{ lit: "api" }, { lit: "upload" }, { var: "upload_id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
    update: { name: "update", points: [ {
      g: {
        params: [ { k: "param", n: "upload_id", or: "upload_id", r: true, t: "\`$STRING\`", ex: "u01" } ]
        header: [
          { k: "header", n: "tus_resumable", or: "Tus-Resumable", r: true, t: "\`$STRING\`", a: false }
          { k: "header", n: "upload_offset", or: "Upload-Offset", r: true, t: "\`$INTEGER\`", a: false }
        ]
      }
      m: "PATCH", o: "/api/upload/{upload_id}", s: [{ lit: "api" }, { lit: "upload" }, { var: "upload_id" }]
      q: { exist: ["upload_id"] }
      rb: { kind: "raw", media: "application/offset+octet-stream", binary: true }
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
  }
}

main: kit: flow: BasicUploadFlow: { entity: "upload", kind: "basic", name: "BasicUploadFlow", step: [] }
`


// The codec model with its basic flows off, and one more entity, logo, that
// reads a file and takes nothing a request could get wrong: the shapes in
// which an entity's test file holds its file test and no basic test.
const FILE_ALONE_MODEL = CODEC_MODEL + `
main: kit: flow: BasicEpisodeFlow: active: false
main: kit: flow: BasicArtworkFlow: active: false

main: kit: entity: logo: {
  alias: field: {}
  name: "logo"
  field: {}
  fields: {}
  op: {
    load: {
      name: "load"
      points: [ {
        g: { params: [] }
        m: "GET", o: "/logo", s: [{ lit: "logo" }]
        rs: { kind: "raw", media: "image/png", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: flow: BasicLogoFlow: { entity: "logo", kind: "basic", name: "BasicLogoFlow", step: [], active: false }

main: kit: flow: FileLogoFlow: {
  entity: "logo", kind: "file", name: "FileLogoFlow"
  step: [
    { o: "load", i: { ref: "logo_ref01", suffix: "_tf0" }, m: {}, d: {}, s: [], v: []
      f: [ { via: "slot", action: "", dir: "get", content: "bytes" } ] }
  ]
}
`


const CLIP_ID = 'g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "`$STRING`", ex: "c01" } ] }'

// A link in a plain load's record, in the answers of actions, one of them among
// the headers, and in what a create answers; each part of one stated somewhere.
// The reel's file moves directly too, up to a size.
const INDIRECT_MODEL = `
main: kit: entity: clip: {
  alias: field: {}
  name: "clip"
  id: { field: "id", name: "id" }
  field: {
    id:        { name: "id",        kind: "field", type: "\`$STRING\`" }
    title:     { name: "title",     kind: "field", type: "\`$STRING\`" }
    cover_url: { name: "cover_url", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id":        { h: 'Id',        n: "id",        r: false, t: "\`$STRING\`" }
    "title":     { h: 'Title',     n: "title",     r: false, t: "\`$STRING\`" }
    "cover_url": { h: 'Cover url', n: "cover_url", r: false, t: "\`$STRING\`" }
  }
  op: {
    load: {
      name: "load"
      points: [
        {
          ${CLIP_ID}
          m: "GET", o: "/clip/{id}", s: [{ lit: "clip" }, { var: "id" }]
          t: { req: "\`reqdata\`", res: "\`body\`" }
          bn: { link: [
            { url: "cover_url", slot: "cover", dir: "read", expires: "cover_until", media: "image/*" }
            { url: "cover_upload_url", slot: "cover", dir: "write" }
          ] }
        }
        {
          ${CLIP_ID}
          m: "GET", o: "/clip/{id}/audio", s: [{ lit: "clip" }, { var: "id" }, { lit: "audio" }]
          q: { "$action": "audio", exist: ["id"] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
          bn: { link: [ {
            url: "link.href", slot: "audio", dir: "read", expires: "link.until", method: "link.method"
            headers: "link.headers", digest: "link.sha256", media: "audio/wav", origins: ["https://files.example.net"]
          } ] }
        }
        {
          ${CLIP_ID}
          m: "GET", o: "/clip/{id}/poster-link", s: [{ lit: "clip" }, { var: "id" }, { lit: "poster-link" }]
          q: { "$action": "poster_link", exist: ["id"] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
          bn: { link: [ { url: "header:location", slot: "poster", dir: "read" } ] }
        }
      ]
    }
    create: {
      name: "create"
      points: [
        {
          g: { params: [ { k: "param", n: "shelf_id", or: "shelf_id", r: true, t: "\`$STRING\`", ex: "h01" } ] }
          m: "POST", o: "/shelf/{shelf_id}/clip", s: [{ lit: "shelf" }, { var: "shelf_id" }, { lit: "clip" }]
          q: { exist: ["shelf_id"] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
          bn: { link: [
            { url: "preview.url", slot: "preview", dir: "read", expires: "preview.expires_in" }
            { url: "upload.url", slot: "preview", dir: "write", fields: "upload.fields" }
          ] }
        }
        {
          ${CLIP_ID}
          m: "POST", o: "/clip/{id}/audio-upload-link", s: [{ lit: "clip" }, { var: "id" }, { lit: "audio-upload-link" }]
          q: { "$action": "audio_upload_link", exist: ["id"] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
          bn: { link: [ {
            url: "url", slot: "audio", dir: "write", expires: "expires_in", method: "method"
            headers: { "x-ref": "ref" }
            complete: { op: "update", action: "audio_done", fields: { upload_id: "upload_id" } }
          } ] }
        }
      ]
    }
    update: {
      name: "update"
      points: [
        {
          ${CLIP_ID}
          m: "POST", o: "/clip/{id}/export-link", s: [{ lit: "clip" }, { var: "id" }, { lit: "export-link" }]
          q: { "$action": "export_link", exist: ["id"] }
          bf: ["title"], br: ["title"]
          t: { req: "\`reqdata\`", res: "\`body\`" }
          bn: { link: [ { url: "url", slot: "export", dir: "read", headers: { "x-ref": "ref" } } ] }
        }
        {
          ${CLIP_ID}
          m: "POST", o: "/clip/{id}/audio-done", s: [{ lit: "clip" }, { var: "id" }, { lit: "audio-done" }]
          q: { "$action": "audio_done", exist: ["id"] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
      ]
    }
  }
}

main: kit: entity: reel: {
  alias: field: {}
  name: "reel"
  id: { field: "id", name: "id" }
  field: {
    id:    { name: "id",    kind: "field", type: "\`$STRING\`" }
    title: { name: "title", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id":    { h: 'Id',    n: "id",    r: false, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {
    load: {
      name: "load"
      points: [
        {
          ${CLIP_ID}
          m: "GET", o: "/reel/{id}", s: [{ lit: "reel" }, { var: "id" }]
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
        {
          ${CLIP_ID}
          m: "GET", o: "/reel/{id}/master", s: [{ lit: "reel" }, { var: "id" }, { lit: "master" }]
          q: { "$action": "master", exist: ["id"] }
          rs: { kind: "raw", media: "video/mp4", binary: true }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
      ]
    }
    update: {
      name: "update"
      points: [
        {
          ${CLIP_ID}
          m: "PUT", o: "/reel/{id}/master", s: [{ lit: "reel" }, { var: "id" }, { lit: "master" }]
          q: { "$action": "master", exist: ["id"] }
          rb: { kind: "raw", media: "video/mp4", binary: true }
          bn: { max: 2097152 }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
        {
          ${CLIP_ID}
          m: "POST", o: "/reel/{id}/master-upload-link", s: [{ lit: "reel" }, { var: "id" }, { lit: "master-upload-link" }]
          q: { "$action": "master_upload_link", exist: ["id"] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
          bn: { link: [ {
            url: "url", slot: "master", dir: "write", send: { method: "POST", headers: { "x-kind": "master" }, file: "content" }
          } ] }
        }
      ]
    }
  }
}

main: kit: flow: BasicClipFlow: {
  entity: "clip", kind: "basic", name: "BasicClipFlow"
  step: [
    { o: "load", i: { ref: "clip_ref01", srcdatavar: "clip_ref01_data", suffix: "_dt0" } }
  ]
}

main: kit: flow: BasicReelFlow: {
  entity: "reel", kind: "basic", name: "BasicReelFlow"
  step: [
    { o: "load", i: { ref: "reel_ref01", srcdatavar: "reel_ref01_data", suffix: "_dt0" } }
  ]
}
`


const HAUL_ID = 'g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "`$STRING`", ex: "u01" } ] }'

// A link that opens an upload session, in each dialect and in each kind of answer:
// one to a slot that a plain link reads, one beside a plain link to a slot that has
// a direct write too. The slots annex and peek have no link that an SDK uses.
const LINK_SESSION_MODEL = `
main: kit: entity: haul: {
  alias: field: {}
  name: "haul"
  id: { field: "id", name: "id" }
  field: {
    id:       { name: "id",       kind: "field", type: "\`$STRING\`" }
    title:    { name: "title",    kind: "field", type: "\`$STRING\`" }
    film_url: { name: "film_url", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id":       { h: 'Id',       n: "id",       r: false, t: "\`$STRING\`" }
    "title":    { h: 'Title',    n: "title",    r: false, t: "\`$STRING\`" }
    "film_url": { h: 'Film url', n: "film_url", r: false, t: "\`$STRING\`" }
  }
  op: {
    load: {
      name: "load"
      points: [
        {
          ${HAUL_ID}
          m: "GET", o: "/haul/{id}", s: [{ lit: "haul" }, { var: "id" }]
          t: { req: "\`reqdata\`", res: "\`body\`" }
          bn: { link: [
            { url: "draft_url", slot: "draft", dir: "write", session: "ietf", expires: "draft_until" }
            { url: "film_url", slot: "film", dir: "read", media: "video/mp4" }
          ] }
        }
        {
          ${HAUL_ID}
          m: "GET", o: "/haul/{id}/content", s: [{ lit: "haul" }, { var: "id" }, { lit: "content" }]
          q: { "$action": "content", exist: ["id"] }
          rs: { kind: "raw", media: "application/octet-stream", binary: true }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
      ]
    }
    create: {
      name: "create"
      points: [
        {
          g: {}
          m: "POST", o: "/haul", s: [{ lit: "haul" }]
          t: { req: "\`reqdata\`", res: "\`body\`" }
          bn: { link: [ { url: "intake.href", slot: "intake", dir: "write", session: "tus", expires: "intake.ends" } ] }
        }
        {
          ${HAUL_ID}
          m: "POST", o: "/haul/{id}/film-session", s: [{ lit: "haul" }, { var: "id" }, { lit: "film-session" }]
          q: { "$action": "film_session", exist: ["id"] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
          bn: { link: [ {
            url: "uploadUrl", slot: "film", dir: "write", session: "graph", expires: "expirationDateTime"
            complete: { op: "update", action: "film_done", fields: { upload_id: "upload_id" } }
          } ] }
        }
        {
          ${HAUL_ID}
          m: "POST", o: "/haul/{id}/sound-session", s: [{ lit: "haul" }, { var: "id" }, { lit: "sound-session" }]
          q: { "$action": "sound_session", exist: ["id"] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
          bn: { link: [ {
            url: "header:location", slot: "sound", dir: "write", session: "google"
            send: { headers: { "x-kind": "sound" } }
          } ] }
        }
      ]
    }
    update: {
      name: "update"
      points: [
        {
          ${HAUL_ID}
          m: "PUT", o: "/haul/{id}/content", s: [{ lit: "haul" }, { var: "id" }, { lit: "content" }]
          q: { "$action": "content", exist: ["id"] }
          rb: { kind: "raw", media: "application/octet-stream", binary: true }
          bn: { max: 2097152 }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
        {
          ${HAUL_ID}
          m: "POST", o: "/haul/{id}/content-session", s: [{ lit: "haul" }, { var: "id" }, { lit: "content-session" }]
          q: { "$action": "content_session", exist: ["id"] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
          bn: { link: [
            { url: "session_url", slot: "content", dir: "write", session: "graph", headers: { "x-ref": "ref" } }
            { url: "single_url", slot: "content", dir: "write" }
            { url: "parts_url", slot: "annex", dir: "write", session: "parts" }
            { url: "peek_url", slot: "peek", dir: "read", session: "tus" }
          ] }
        }
        {
          ${HAUL_ID}
          m: "POST", o: "/haul/{id}/film-done", s: [{ lit: "haul" }, { var: "id" }, { lit: "film-done" }]
          q: { "$action": "film_done", exist: ["id"] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
      ]
    }
  }
}

main: kit: flow: BasicHaulFlow: {
  entity: "haul", kind: "basic", name: "BasicHaulFlow"
  step: [
    { o: "load", i: { ref: "haul_ref01", srcdatavar: "haul_ref01_data", suffix: "_dt0" } }
  ]
}
`


type EndpointText = { action?: string, args?: string[], more?: string, res?: string }

// An endpoint by its path, in which `{id<crate_id}` is a parameter that the model
// gives another name than the path does, as `header:digest<Digest` is among `args`.
function endpoint(method: string, path: string, { action, args = [], more = '', res = 'body' }: EndpointText = {}):
  string {
  const parts = path.slice(1).split('/')
    .map((part) => ({ lit: part, names: /^\{(\w+)(?:<(\w+))?\}$/.exec(part)?.slice(1) }))
  const params = parts.filter(({ names }) => null != names).map(({ names }) => ({ kind: 'params', names: names! }))
  const all = [...params, ...args.map((arg) => {
    const [, kind, name, wire] = /^(\w+):([^<?]+)(?:<([^?]+))?/.exec(arg)!
    return { kind, names: [name, wire], open: arg.endsWith('?') }
  })].map((arg: any) => ({ ...arg, name: arg.names[0], wire: arg.names[1] ?? arg.names[0], open: true === arg.open }))
  const text = ['params', 'query', 'header'].map((kind) => [kind, all.filter((arg) => kind === arg.kind)] as const)
    .filter(([, list]) => 0 < list.length)
    .map(([kind, list]) => `${kind}: [ ${list.map(({ name, wire, open }) =>
      `{ k: "${kind.replace(/s$/, '')}", n: "${name}", or: "${wire}", r: ${!open}, t: "\`$STRING\`" }`).join(' ')} ]`)
  const exist = all.filter(({ open }) => !open).map(({ name }) => JSON.stringify(name)).sort()
  return `{
    g: { ${text.join(', ')} }
    m: "${method}", o: "/${parts.map(({ lit, names }) => null == names ? lit : `{${names[1] ?? names[0]}}`).join('/')}"
    s: [${parts.map(({ lit, names }) => null == names ? `{ lit: "${lit}" }` : `{ var: "${names[0]}" }`).join(', ')}]
    q: { ${null == action ? '' : `"$action": "${action}", `}exist: [${exist.join(', ')}] }
    t: { req: "\`reqdata\`", res: "\`${res}\`" }
    ${more}
  }`
}


// An entity by its fields, `size:INTEGER` for one that is not text.
function entityText(name: string, fields: string[], ops: Record<string, string[]>, session = ''): string {
  const flow = 'Basic' + name.split('_').map((part) => part[0].toUpperCase() + part.slice(1)).join('') + 'Flow'
  return `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  ${session}
  fields: {
    ${fields.map((field) => field.split(':')).map(([n, type = 'STRING']) =>
      `"${n}": { h: '${n}', n: "${n}", r: false, t: "\`$${type}\`" }`).join('\n    ')}
  }
  op: {
    ${Object.entries(ops).map(([op, points]) => `${op}: { name: "${op}", points: [ ${points.join('\n')} ] }`).join('\n    ')}
  }
}

main: kit: flow: ${flow}: { entity: "${name}", kind: "basic", name: "${flow}", step: [] }
`
}


const RAW_PART = 'rb: { kind: "raw", media: "application/octet-stream", binary: true }'

// Uploads in parts, in each shape: `crate` states the range and the hash of each
// part, and an operation of its own puts them together; `batch` sends each in a
// form; those of `bundle` and `relay` go to a link, which a create and a read hand
// out; and the last part completes a `tape`. The installed schema asks a session
// for the append that apidef writes for no such one: makeModel takes it out.
const PARTS_SESSION_MODEL = [
  entityText('crate', ['id', 'name', 'part_size:INTEGER', 'size:INTEGER'], {
    create: [
      endpoint('POST', '/crate', { more: 'bf: ["name", "size"], br: ["size"]' }),
      endpoint('POST', '/crate/{id<crate_id}/commit', { action: 'commit', args: ['header:digest<Digest'],
        more: 'bf: ["parts"], br: ["parts"]' }),
    ],
    load: [endpoint('GET', '/crate/{id<crate_id}')],
    update: [endpoint('PUT', '/crate/{id<crate_id}', { args: ['header:content-range<Content-Range', 'header:digest<Digest'],
      more: RAW_PART, res: 'body.part' })],
    remove: [endpoint('DELETE', '/crate/{id<crate_id}')],
  }, `session: { dialect: "parts", append: ""
    part: { op: "update", fields: { "content-range": "{range}", digest: "sha={sha1}" } }
    complete: { op: "create", action: "commit", fields: { digest: "sha={sha1}" }, list: "parts" }
    abort: { op: "remove" }
    held: { entity: "crate_part", op: "list", fields: { crate_id: "id" } }
    size: { part: "part_size" } }`),
  entityText('crate_part', ['part_id', 'offset:INTEGER', 'size:INTEGER', 'sha1'], {
    list: [endpoint('GET', '/crate/{crate_id}/part', { args: ['query:limit?', 'query:offset?'], res: 'body.entries' })],
  }),

  entityText('batch', ['id', 'filename', 'bytes:INTEGER', 'status'], {
    create: [
      endpoint('POST', '/batch', { more: 'bf: ["bytes", "filename"], br: ["bytes", "filename"]' }),
      endpoint('POST', '/batch/{id<batch_id}/complete', { action: 'complete',
        more: 'bf: ["slice_ids"], br: ["slice_ids"]' }),
      endpoint('POST', '/batch/{id<batch_id}/cancel', { action: 'cancel' }),
    ],
  }, `session: { dialect: "parts", append: ""
    part: { entity: "slice", op: "create", fields: { batch_id: "id" } }
    complete: { op: "create", action: "complete", list: "slice_ids", item: "id" }
    abort: { op: "create", action: "cancel" }
    size: { max: 67108864 } }`),
  entityText('slice', ['id', 'batch_id'], {
    create: [endpoint('POST', '/batch/{batch_id}/slice', {
      more: 'rb: { kind: "multipart", media: "multipart/form-data", fields: [ { name: "data", binary: true, required: true } ] }' })],
  }),

  entityText('bundle', ['id', 'film_id', 'part_size:INTEGER', 'size:INTEGER'], {
    create: [endpoint('POST', '/bundle', { more: 'bf: ["film_id", "size"], br: ["film_id", "size"]' })],
    load: [endpoint('GET', '/bundle/{id<bundle_id}')],
    remove: [endpoint('DELETE', '/bundle/{id<bundle_id}')],
  }, `session: { dialect: "parts", append: ""
    part: { entity: "piece", op: "create", fields: { bundle_id: "id", id: "{number}", size: "{size}" } }
    complete: { entity: "film", op: "create", fields: { bundle_id: "id" }
      list: "parts", item: { part_number: "{number}", etag: "header:etag" } }
    abort: { op: "remove" }
    held: { entity: "piece", op: "list", fields: { bundle_id: "id" } }
    size: { part: "part_size" }
    slot: { entity: "film", action: "reel" } }`),
  entityText('piece', ['id', 'part_number:INTEGER', 'etag', 'size:INTEGER', 'upload_url', 'expires_at'], {
    create: [endpoint('POST', '/bundle/{bundle_id}/piece/{id<part_number}', { more: 'bf: ["size"], br: ["size"]\n' +
      '    bn: { link: [ { url: "upload_url", slot: "", dir: "write", expires: "expires_at" } ] }' })],
    list: [endpoint('GET', '/bundle/{bundle_id}/piece')],
  }),
  entityText('film', ['id', 'genre', 'studio_id', 'title', 'year:INTEGER'], {
    create: [
      endpoint('POST', '/bundle/{bundle_id}/complete', { more: 'bf: ["film_id", "parts"], br: ["film_id", "parts"]' }),
      endpoint('POST', '/studio/{studio_id}/film',
        { more: 'bf: ["genre", "title", "year"], br: ["genre", "title", "year"]' }),
    ],
    load: [
      endpoint('GET', '/film/{id}'),
      endpoint('GET', '/film/{id}/reel', { action: 'reel',
        more: 'rs: { kind: "raw", media: "application/octet-stream", binary: true }' }),
    ],
    update: [endpoint('PUT', '/film/{id}/reel', { action: 'reel', more: RAW_PART })],
  }),

  entityText('relay', ['id', 'depot_id', 'size:INTEGER', 'ticket:OBJECT'], {
    create: [
      endpoint('POST', '/depot/{depot_id}/relay', { more: 'bf: ["size"], br: false' }),
      endpoint('POST', '/depot/{depot_id}/relay/{id<relay_id}/finish', { action: 'finish', args: ['query:ticket'],
        more: 'bf: ["etags"], br: ["etags"]' }),
    ],
    load: [endpoint('GET', '/depot/{depot_id}/relay/{id<relay_id}')],
    remove: [endpoint('DELETE', '/depot/{depot_id}/relay/{id<relay_id}')],
  }, `session: { dialect: "parts", append: ""
    part: { entity: "gate", op: "load", first: 0, fields: { ticket: "ticket.id", no: "{number}" } }
    complete: { op: "create", action: "finish", fields: { ticket: "ticket.id" }, list: "etags", item: "header:etag" }
    abort: { op: "remove" }
    size: { part: "ticket.chunk" } }`),
  entityText('gate', ['no:INTEGER', 'upload_url', 'expires_at'], {
    load: [endpoint('GET', '/depot/{depot_id}/ticket/{ticket}/gate/{no}', {
      more: 'bn: { link: [ { url: "upload_url", slot: "", dir: "write", expires: "expires_at" } ] }' })],
  }),

  entityText('tape', ['id', 'size:INTEGER'], {
    create: [endpoint('POST', '/tape', { more: 'bf: ["size"], br: false' })],
    load: [endpoint('GET', '/tape/{id}')],
    update: [endpoint('PATCH', '/tape/{id}', { args: ['header:content-range<Content-Range'], more: RAW_PART })],
  }, 'session: { dialect: "parts", append: "", part: { op: "update", fields: { "content-range": "{range}" } } }'),
].join('')


export {
  APP_SESSION_MODEL,
  CODEC_CASES,
  CODEC_MODEL,
  DEEP_MODEL,
  FILE_ALONE_MODEL,
  INDIRECT_MODEL,
  KEPT_MODEL,
  LEDGER_MODEL,
  LINK_SESSION_MODEL,
  PARTS_SESSION_MODEL,
  SESSION_MODEL,
}
