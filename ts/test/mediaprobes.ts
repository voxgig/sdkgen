// The media types a point declares, driven through a generated SDK: each probe
// calls the operations its cases name, and what reaches the wire is compared
// here, once, for every target.

type MediaCase = {
  name: string
  entity: string
  // An operation of the entity, or `direct`, whose input is the raw request.
  op: string
  input: Record<string, any>
  // Client `headers` option for this case alone.
  headers?: Record<string, string>
  // The operation's control.
  ctrl?: Record<string, any>
  // The raw body, passed as `$body`: bytes from hex, or text.
  bodyHex?: string
  bodyText?: string
  // What the call returns: the text its record holds under `$body`, or direct()'s data.
  answer?: string
  expect: {
    // Text the error line holds, where the operation raises before sending.
    raises?: string[]
    // Text the error line holds, where the answer fails the call.
    fails?: string[]
    method: string
    path: string
    // null: no Accept header at all.
    accept: string | null
    contentType?: string
    bodyHex?: string
    // No body, no content type but `contentType`, and an answer the server gave.
    noBody?: true
    json?: Record<string, any>
    // The whole body as JSON, whatever its type.
    jsonValue?: any
    // Keys the JSON body must not hold.
    absent?: string[]
    // Header values, by lowercased name.
    headers?: Record<string, string>
    // Pieces the cookie header must hold.
    cookies?: string[]
    query?: Record<string, string>
    // Query parameters that must not be sent.
    queryAbsent?: string[]
    // The query as it stands in the URL.
    search?: string
    // The body as text, with a multipart body's boundary written BOUNDARY.
    bodySent?: string
  }
}

type MediaRecord = {
  case: number
  method: string
  path: string
  query: Record<string, string>
  search: string
  headers: Record<string, string>
  bodyHex: string
}


const point = (method: string, path: string, extra: string, req = '`reqdata`', args = '',
  res = '"`body`"') => {
  const segs = path.split('/').filter((s) => '' !== s)
  const params = segs.filter((s) => s.startsWith('{')).map((s) => s.slice(1, -1))
  return `{
        g: { params: [${params.map((p) =>
    `{ k: "param", n: "${p}", or: "${p}", r: true, t: "\`$STRING\`", ex: "${p}01" }`).join(' ')}] ${args} }
        m: "${method}", o: "${path}"
        s: [${segs.map((s) => s.startsWith('{') ?
    `{ var: "${s.slice(1, -1)}" }` : `{ lit: "${s}" }`).join(', ')}]
        t: { req: "${req}", res: ${res} }
        ${extra}
      }`
}

// `readOnly` names fields of `more` that the entity marks read-only.
const entity = (name: string, ops: Record<string, string>, more: string[] = [],
  readOnly: string[] = []) => `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  field: {
    id:    { name: "id",    kind: "field", type: "\`$STRING\`", required: true }
    title: { name: "title", kind: "field", type: "\`$STRING\`" }${more.map((f) => `
    ${f}: { name: "${f}", kind: "field", type: "\`$STRING\`" }`).join('')}
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }${more.map((f) => `
    "${f}": { h: '${f}', n: "${f}", r: false, t: "\`$STRING\`"${readOnly.includes(f) ? ', ro: true' : ''} }`).join('')}
  }
  op: {${Object.entries(ops).map(([op, pt]) => `
    ${op}: { name: "${op}", points: [ ${pt} ] }`).join('')}
  }
}

main: kit: flow: Basic${name.charAt(0).toUpperCase() + name.slice(1)}Flow: {
  entity: "${name}", kind: "basic", name: "Basic${name.charAt(0).toUpperCase() + name.slice(1)}Flow"
  step: []
}
`

const JSON_RS = 'rs: { kind: "json", media: "application/json" }'

const arg = (kind: string, name: string, orig: string) =>
  `{ k: "${kind}", n: "${name}", or: "${orig}", t: "\`$STRING\`" }`

// A header, a cookie and a query argument that the body declares as a field
// too, each beside one that is no field, and query arguments named like a
// field the body does not keep: `tag`, which it does not declare, and the
// read-only `version`, which it does.
const ROUTED_ARGS = `
        header: [${arg('header', 'locale', 'X-Locale')} ${arg('header', 'trace', 'X-Trace')}]
        cookie: [${arg('cookie', 'theme', 'theme')} ${arg('cookie', 'session_id', 'SESSIONID')}]
        query: [${arg('query', 'lang', 'lang')} ${arg('query', 'verbose', 'verbose')}
          ${arg('query', 'tag', 'tag')} ${arg('query', 'version', 'version')}]`

const ROUTED_BODY = 'bf: ["lang", "locale", "theme", "title", "version"]'

// Arguments whose declared names are no identifiers, a keyword, or one word
// spelled in several ways, or open as the runtime's own keys do, and one whose
// map goes out as a name in brackets for each of its names.
const NAMED_ARGS = `
        header: [${arg('header', 'X-Request-Id', 'X-Request-Id')}]
        cookie: [${arg('cookie', 'session-id', 'session-id')}]
        query: [${['$top', 'class', 'filter.name', 'pageSize', 'page[size]', 'page_size']
    .map((name) => arg('query', name, name)).join(' ')}
          { k: "query", n: "range", or: "range", r: false, t: "\`$OBJECT\`", style: "deepObject", explode: true }]`


function cardPoint(method: string, path: string, param: string, segs: string, args: string) {
  return `{
        g: { params: [${param}] ${args} }
        m: "${method}", o: "${path}"
        s: ${segs}
        t: {
          req: {
            cardSettings: "\`reqdata.card_setting\`"
            allowedPaymentMethods: "\`reqdata.allowed_payment_method\`"
            label: "\`reqdata.label\`"
          }
          res: "\`body\`"
        }
        ${JSON_RS}
      }`
}

// Fields and arguments that send a list or a map in brackets.
const deep = (name: string, more = '') => `{ name: "${name}", style: "deepObject"${more} }`

const DEEP_FIELDS = [deep('address'), deep('expand', ', list: true'), deep('items'), '{ name: "note" }'].join(' ')

const DEEP_ARGS = `query: [
          { k: "query", n: "expand", or: "expand", r: false, t: "\`$ARRAY\`", style: "deepObject", explode: true }
          { k: "query", n: "filter", or: "filter", r: false, t: "\`$OBJECT\`", style: "deepObject", explode: true }]`

const shelved = (method: string, path: string) =>
  point(method, path, `q: { exist: ["shelf_id"] } ${JSON_RS}`)

const byAction = (action: string, needs: string[], pt: string) =>
  `{ q: { "$action": "${action}", exist: ${JSON.stringify(needs)} }` + pt.slice(1 + pt.indexOf('{'))

// cataas: JPEG, PNG, HTML and JSON, which the server picks between by Accept.
const CATAAS_RS = `rs: { kind: "json", media: "application/json", alternatives: [
          { kind: "raw", media: "image/jpeg", binary: true }
          { kind: "raw", media: "image/png", binary: true }
          { kind: "raw", media: "text/html" }
        ] }`

// A GraphQL operation that takes each argument as a variable of its own, `!` after the type of
// one a call must give. An argument with no name is the input object.
const graphql = (optype: string, field: string, picked: string, ...args: [string, string][]) => {
  const vars = args.map(([from, type]) => ({ name: '' === from ? 'input' : from, from, type }))
  const doc = `${optype} ${field}(${vars.map((v) => `$${v.name}: ${v.type}`).join(', ')}) ` +
    `{ ${field}(${vars.map((v) => `${v.name}: $${v.name}`).join(', ')}) { ${picked} } }`
  return `{
        g: { params: [${vars.filter((v) => '' !== v.from).map((v) =>
    `{ k: "param", n: "${v.from}", or: "${v.from}", r: ${v.type.endsWith('!')}, ` +
    `t: "\`${'Int' === v.type ? '$INTEGER' : /Filter/.test(v.type) ? '$OBJECT' : '$STRING'}\`" }`).join(' ')}] }
        k: "graphql", m: "POST", o: "${field}"
        gq: { optype: "${optype}", field: "${field}", doc: "${doc}"
          vars: [${vars.map((v) => `{ name: "${v.name}", from: "${v.from}", gqltype: "${v.type}" }`).join(' ')}] }
        t: { req: "\`reqdata\`", res: "\`body.data.${field}${picked.startsWith('nodes') ? '.nodes' : ''}\`" }
      }`
}

const MEDIA_MODEL =
  entity('cat', {
    load: point('GET', '/cat/{id}', CATAAS_RS),
    list: point('GET', '/cat', JSON_RS, undefined, NAMED_ARGS),
    create: point('POST', '/cat', `rb: { kind: "raw", media: "application/pdf", binary: true,
          alternatives: [ { kind: "raw", media: "image/png", binary: true } ] }
        ${JSON_RS}`),
    update: point('PUT', '/cat/{id}', 'rb: { kind: "raw", media: "text/plain" }'),
    // By its id, or by its id with a reason, neither of which the second's path holds.
    remove: point('DELETE', '/cat/{id}', '') + ' ' + point('DELETE', '/stray',
      'q: { exist: ["id", "reason"] }', undefined, `query: [${arg('query', 'id', 'id')} ${arg('query', 'reason', 'reason')}]`),
  }) +
  entity('picture', {
    // Text, so that a plain load may read it: bytes are read through a slot's handle.
    load: point('GET', '/picture/{id}', `rs: { kind: "raw", media: "text/csv",
          alternatives: [ { kind: "raw", media: "text/plain" } ] }`),
    update: point('PUT', '/picture/{id}', `rb: { kind: "json", media: "application/merge-patch+json" }
        ${ROUTED_BODY}`, undefined, ROUTED_ARGS),
    // The body declares the path parameter too, which the update's does not.
    patch: point('PATCH', '/picture/{id}', `rb: { kind: "json", media: "application/merge-patch+json" }
        bf: ["id", "title"]`),
    // A request transform that selects one field, so the body is that field's value.
    create: point('POST', '/picture', 'rb: { kind: "json", media: "application/json" }',
      '`reqdata.payload`'),
  }, ['locale', 'theme', 'lang', 'tag', 'version'], ['version']) +
  // A list whose items each wrap the record under the entity's name.
  entity('badge', {
    list: point('GET', '/badge', JSON_RS, '`reqdata`', '',
      '["`$EACH`", "body", { "`$MERGE`": "`.badge`" }]'),
    load: point('GET', '/badge/{id}', JSON_RS),
  }) +
  // A list, a load and a remove routed to POST, each sending the fields its
  // request body declares as JSON, as a search or a delete by body does. The
  // writes declare no request body, as ones that only change a state do.
  entity('finding', {
    list: point('POST', '/finding/search', `bf: ["range", "limit"]
        ${JSON_RS}`, '`reqdata`', `query: [${arg('query', 'page', 'page')}]`),
    load: point('POST', '/finding/{id}/read', 'bf: ["id", "detail"]'),
    remove: point('POST', '/finding/delete', 'bf: ["id"]') + ' ' + point('DELETE', '/finding/{id}/share',
      'bf: ["secret", "reason"], br: ["secret"], q: { "$action": "unshare", exist: ["id"] }'),
    create: point('POST', '/finding', 'nb: true'),
    update: point('PUT', '/finding/{id}/seen', 'nb: true', undefined, `
        header: [${arg('header', 'trace', 'X-Trace')}]
        cookie: [${arg('cookie', 'session_id', 'SESSIONID')}]
        query: [${arg('query', 'verbose', 'verbose')}]`) +
      ' ' + point('PUT', '/finding/{id}/close', 'nb: true, q: { "$action": "close", exist: ["id"] }'),
    patch: point('PATCH', '/finding/{id}', 'nb: true'),
  }) +
  // Bodies that send each field under the API's own name, as a closed request
  // body does, routed by path parameters whose API names differ from the SDK's.
  entity('card', {
    create: cardPoint('POST', '/account/{accountId}/card',
      '{ k: "param", n: "account_id", or: "accountId", r: true, t: "`$STRING`", ex: "a01" }',
      '[{ lit: "account" }, { var: "account_id" }, { lit: "card" }]', ''),
    update: cardPoint('PUT', '/card/{resourceId}',
      '{ k: "param", n: "id", or: "resourceId", r: true, t: "`$STRING`", ex: "k01" }',
      '[{ lit: "card" }, { var: "id" }]', `header: [${arg('header', 'trace', 'X-Trace')}]`),
    patch: point('PATCH', '/card/{id}', `rb: { kind: "form", media: "application/x-www-form-urlencoded",
          fields: [{ name: "label" }] } ${JSON_RS}`),
  }, ['label', 'card_setting', 'allowed_payment_method']) +
  // A form, a multipart body and a query that send lists and maps in brackets.
  entity('parcel', {
    list: point('GET', '/parcel', JSON_RS, undefined, DEEP_ARGS),
    create: point('POST', '/parcel', `rb: { kind: "form", media: "application/x-www-form-urlencoded",
          fields: [${DEEP_FIELDS}] } ${JSON_RS}`),
    update: point('PUT', '/parcel/{id}', `rb: { kind: "multipart", media: "multipart/form-data",
          fields: [${DEEP_FIELDS}] } ${JSON_RS}`),
  }) +
  // A list whose route requires a path and a query parameter, which the test mock matches.
  entity('search', {
    list: point('GET', '/engine/{engine}/search', JSON_RS, '`reqdata`',
      'query: [{ k: "query", n: "q", or: "q", r: true, t: "`$STRING`" }]') + ' ' +
      byAction('recent', ['engine'], point('GET', '/engine/{engine}/search/recent', JSON_RS)),
  }) +
  // A record reached by its id or by its parent, so that a call's route is not
  // always the one the test mock would take for the entity's own.
  entity('volume', {
    list: point('GET', '/volume', JSON_RS) + ' ' + shelved('GET', '/shelf/{shelf_id}/volume'),
    load: point('GET', '/volume/{id}', JSON_RS) + ' ' + shelved('GET', '/shelf/{shelf_id}/top'),
    create: point('POST', '/volume', JSON_RS) + ' ' +
      byAction('scan', ['id'], point('POST', '/volume/{id}/scan', JSON_RS)),
    update: point('PUT', '/volume/{id}', JSON_RS) + ' ' + shelved('PUT', '/shelf/{shelf_id}/top') + ' ' +
      byAction('lend', ['id'], point('PUT', '/volume/{id}/lend', JSON_RS)),
    remove: point('DELETE', '/volume/{id}', JSON_RS) + ' ' + shelved('DELETE', '/shelf/{shelf_id}/top') + ' ' +
      byAction('lock', ['id'], point('DELETE', '/volume/{id}/lock', JSON_RS)),
  }) +
  // A record whose routes name their parameter after it, which the test mock finds it by,
  // beside an action's shorter route, whose last parameter names no record.
  entity('nova', {
    load: point('GET', '/nova/{nova_id}/{kind}',
      `q: { "$action": "bykind", exist: ["nova_id", "kind"] } ${JSON_RS}`) + ' ' +
      point('GET', '/sky/chart/nova/{nova_id}', JSON_RS),
    create: point('POST', '/nova', JSON_RS),
    update: point('PUT', '/sky/chart/nova/{nova_id}', JSON_RS),
  }) +
  entity('ticket', {
    create: graphql('mutation', 'ticketCreate', 'id title', ['', 'TicketInput!']),
    list: graphql('query', 'tickets', 'nodes { id title }', ['after', 'String'], ['first', 'Int'],
      ['filter', 'TicketFilter']),
    update: byAction('assign', ['id', 'reader_id'],
      graphql('mutation', 'ticketAssign', 'id title', ['id', 'String!'], ['reader_id', 'String!'])) + ' ' +
      graphql('mutation', 'ticketUpdate', 'id title', ['id', 'String!'], ['label_id', 'String!'],
        ['', 'TicketInput!']),
  })


const BYTES = '89504e470d0a1a0a00ff'
const TEXT = '# Café ☕\n'

// The event stream that answers a URL ending in `stream`, and its source in the probes.
const EVENTS = 'data: one\n\ndata: two\n\n'
const EVENTS_TYPE = 'Text/Event-Stream; charset=utf-8'
const EVENTS_SOURCE = JSON.stringify(EVENTS)

const FORM_MEDIA = 'application/x-www-form-urlencoded'

const pair = (name: string, value: string) => encodeURIComponent(name) + '=' + encodeURIComponent(value)

const part = (name: string, value: string) =>
  `--BOUNDARY\r\nContent-Disposition: form-data; name="${name}"\r\n\r\n${value}\r\n`

const MEDIA_CASES: MediaCase[] = [
  {
    name: 'JSON beside images and HTML asks for JSON alone',
    entity: 'cat', op: 'load', input: { id: 'c01' },
    expect: { method: 'GET', path: '/cat/c01', accept: 'application/json' },
  },
  {
    name: 'a JSON-only response asks for JSON',
    entity: 'cat', op: 'list', input: {},
    expect: { method: 'GET', path: '/cat', accept: 'application/json' },
  },
  {
    name: 'an argument goes out under the name its parameter declares, whatever characters it has',
    entity: 'cat', op: 'list',
    input: {
      $top: '5', class: 'c', 'filter.name': 'n', pageSize: '4', 'page[size]': '2', page_size: '3',
      'X-Request-Id': 'r1', 'session-id': 's1',
    },
    expect: {
      method: 'GET', path: '/cat', accept: 'application/json',
      headers: { 'x-request-id': 'r1' },
      cookies: ['session-id=s1'],
      query: { $top: '5', class: 'c', 'filter.name': 'n', pageSize: '4', 'page[size]': '2', page_size: '3' },
      queryAbsent: ['X-Request-Id', 'session-id'],
    },
  },
  {
    name: 'a list in the map of a deepObject parameter goes out as its items, and a deeper map or list in brackets',
    entity: 'cat', op: 'list',
    input: { range: { hp: [500, 1000], name: ['Brand', 'a, b'], at: { b: 1 }, on: [[1], 2] } },
    expect: {
      method: 'GET', path: '/cat', accept: 'application/json',
      query: {
        'range[hp]': '500,1000', 'range[name]': 'Brand,a, b', 'range[at][b]': '1',
        'range[on][0][]': '1', 'range[on][1]': '2',
      },
      queryAbsent: ['range', 'hp', 'range[at]', 'range[on]'],
    },
  },
  {
    name: 'a deepObject parameter sends a pair for each item, and what a map holds in brackets',
    entity: 'parcel', op: 'list',
    input: {
      expand: ['data.x', 'y'],
      filter: { created: { gte: 1, lt: 2 }, items: [{ sku: 's', tags: ['t', 'u'] }, 'v'], name: ['Brand', 'Twitch'] },
    },
    expect: {
      method: 'GET', path: '/parcel', accept: 'application/json',
      search: [
        ['expand[]', 'data.x'], ['expand[]', 'y'], ['filter[created][gte]', '1'], ['filter[created][lt]', '2'],
        ['filter[items][0][sku]', 's'], ['filter[items][0][tags][]', 't'], ['filter[items][0][tags][]', 'u'],
        ['filter[items][1]', 'v'], ['filter[name]', 'Brand,Twitch'],
      ].map(([name, value]) => pair(name, value)).join('&'),
    },
  },
  {
    name: 'a deepObject field of a form goes out in brackets, and any other as its JSON text',
    entity: 'parcel', op: 'create',
    input: {
      address: { city: 'Cork', geo: { at: [1, 2], on: 'x y' } }, expand: ['a', 'b'],
      items: [{ price: 'p1', quantity: 2 }, { price: 'p2' }], note: { k: 1 },
    },
    expect: {
      method: 'POST', path: '/parcel', accept: 'application/json', contentType: FORM_MEDIA,
      bodySent: [
        ['address[city]', 'Cork'], ['address[geo][at][]', '1'], ['address[geo][at][]', '2'], ['address[geo][on]', 'x y'],
        ['expand[]', 'a'], ['expand[]', 'b'], ['items[0][price]', 'p1'], ['items[0][quantity]', '2'],
        ['items[1][price]', 'p2'], ['note', '{"k":1}'],
      ].map(([name, value]) => pair(name, value)).join('&').replace(/%20/g, '+'),
    },
  },
  {
    name: 'under deepObject a null, an empty list and an empty map send nothing, and an empty text goes out empty',
    entity: 'parcel', op: 'create',
    input: { address: { a: null, b: '', c: {}, d: [] }, expand: [], items: [1, { e: true }], note: 'n' },
    expect: {
      method: 'POST', path: '/parcel', accept: 'application/json', contentType: FORM_MEDIA,
      bodySent: 'address%5Bb%5D=&items%5B0%5D=1&items%5B1%5D%5Be%5D=true&note=n',
    },
  },
  {
    name: 'each pair of a deepObject field is a part of a multipart body',
    entity: 'parcel', op: 'update',
    input: { id: 'p01', address: { city: 'Cork' }, expand: ['a', 'b'], items: [{ price: 'p1', quantity: 2 }], note: { k: 1 } },
    expect: {
      method: 'PUT', path: '/parcel/p01', accept: 'application/json', contentType: 'multipart/form-data',
      bodySent: part('address[city]', 'Cork') + part('expand[]', 'a') + part('expand[]', 'b') +
        part('items[0][price]', 'p1') + part('items[0][quantity]', '2') + part('note', '{"k":1}') + '--BOUNDARY--\r\n',
    },
  },
  {
    name: 'no JSON asks for every declared type, in order',
    entity: 'picture', op: 'load', input: { id: 'p01' },
    expect: { method: 'GET', path: '/picture/p01', accept: 'text/csv, text/plain' },
  },
  {
    name: 'no declared response body sends no Accept',
    entity: 'cat', op: 'remove', input: { id: 'c01' },
    expect: { method: 'DELETE', path: '/cat/c01', accept: null },
  },
  {
    name: 'the client accept option wins',
    entity: 'cat', op: 'load', input: { id: 'c01' }, headers: { accept: 'image/png' },
    expect: { method: 'GET', path: '/cat/c01', accept: 'image/png' },
  },
  {
    name: 'a call accept names a declared alternative',
    entity: 'cat', op: 'load', input: { id: 'c01' }, ctrl: { accept: 'image/png' },
    expect: { method: 'GET', path: '/cat/c01', accept: 'image/png' },
  },
  {
    name: 'a call accept wins over the client accept option',
    entity: 'cat', op: 'load', input: { id: 'c01' }, headers: { accept: 'text/html' },
    ctrl: { accept: 'image/jpeg' },
    expect: { method: 'GET', path: '/cat/c01', accept: 'image/jpeg' },
  },
  {
    name: 'a call accept the point does not declare raises before sending',
    entity: 'cat', op: 'load', input: { id: 'c01' }, ctrl: { accept: 'application/xml' },
    expect: { raises: ['application/xml', 'image/png'], method: 'GET', path: '/cat/c01', accept: null },
  },
  {
    name: 'an action whose point lacks a required field names the field',
    entity: 'planet', op: 'create', input: { title: 'Mars', $action: 'terraform' },
    expect: { raises: ['terraform', 'missing: id'], method: 'POST', path: '/planet', accept: null },
  },
  {
    name: 'an action no point declares is not valid',
    entity: 'planet', op: 'create', input: { title: 'Mars', $action: 'nosuch' },
    expect: { raises: ['nosuch', 'not valid'], method: 'POST', path: '/planet', accept: null },
  },
  {
    name: 'binary bytes go out unencoded, under the declared type',
    entity: 'cat', op: 'create', input: { title: 'a.pdf' }, bodyHex: BYTES,
    expect: {
      method: 'POST', path: '/cat', accept: 'application/json',
      contentType: 'application/pdf', bodyHex: BYTES,
    },
  },
  {
    name: 'a content-type option that is not JSON is kept',
    entity: 'cat', op: 'create', input: {}, headers: { 'content-type': 'image/png' }, bodyHex: BYTES,
    expect: {
      method: 'POST', path: '/cat', accept: 'application/json',
      contentType: 'image/png', bodyHex: BYTES,
    },
  },
  {
    name: 'text goes out as its UTF-8 bytes',
    entity: 'cat', op: 'update', input: { id: 'c01' }, bodyText: TEXT,
    expect: {
      method: 'PUT', path: '/cat/c01', accept: null,
      contentType: 'text/plain', bodyHex: Buffer.from(TEXT, 'utf8').toString('hex'),
    },
  },
  ...[42, 0, 2.5, true, false].map((value): MediaCase => ({
    name: 'a text body given as ' + value + ' goes out as its text',
    entity: 'cat', op: 'update', input: { id: 'c01', $body: value },
    expect: {
      method: 'PUT', path: '/cat/c01', accept: null,
      contentType: 'text/plain', bodyHex: Buffer.from(String(value)).toString('hex'),
    },
  })),
  ...[42, false].map((value): MediaCase => ({
    name: 'a raw request\'s body given as ' + value + ' goes out as its text',
    entity: 'cat', op: 'direct', input: { method: 'POST', path: '/cat', body: value },
    expect: {
      method: 'POST', path: '/cat', accept: 'application/json',
      bodyHex: Buffer.from(String(value)).toString('hex'),
    },
  })),
  {
    name: 'a declared JSON type replaces the default',
    entity: 'picture', op: 'update', input: { id: 'p01', title: 'Mars' },
    expect: {
      method: 'PUT', path: '/picture/p01', accept: null,
      contentType: 'application/merge-patch+json', json: { title: 'Mars' }, absent: ['id'],
    },
  },
  {
    name: 'a form leaves out a path parameter that it does not declare',
    entity: 'card', op: 'patch', input: { id: 'k01', label: 'New one' },
    expect: {
      method: 'PATCH', path: '/card/k01', accept: 'application/json',
      contentType: 'application/x-www-form-urlencoded', bodyHex: Buffer.from('label=New+one', 'utf8').toString('hex'),
    },
  },
  {
    name: 'a patch goes out as a PATCH, with only the fields given',
    entity: 'picture', op: 'patch', input: { id: 'p01', title: 'Phobos' },
    expect: {
      method: 'PATCH', path: '/picture/p01', accept: null,
      contentType: 'application/merge-patch+json', json: { title: 'Phobos' },
    },
  },
  {
    name: 'a path parameter the body declares too goes out in both places',
    entity: 'picture', op: 'patch', input: { id: 'p02', title: 'Deimos' },
    expect: {
      method: 'PATCH', path: '/picture/p02', accept: null,
      contentType: 'application/merge-patch+json', json: { id: 'p02', title: 'Deimos' },
    },
  },
  {
    name: 'an argument that is also a field goes out in the body too',
    entity: 'picture', op: 'update',
    input: {
      id: 'p01', title: 'Mars', locale: 'en', theme: 'dark', lang: 'fr',
      trace: 't1', session_id: 's1', verbose: 'yes',
    },
    expect: {
      method: 'PUT', path: '/picture/p01', accept: null,
      contentType: 'application/merge-patch+json',
      json: { title: 'Mars', locale: 'en', theme: 'dark', lang: 'fr' },
      absent: ['id', 'trace', 'session_id', 'verbose'],
      headers: { 'x-locale': 'en', 'x-trace': 't1' },
      cookies: ['theme=dark', 'SESSIONID=s1'],
      query: { lang: 'fr', verbose: 'yes' },
    },
  },
  {
    name: 'an argument named like a field the body does not keep goes out alone',
    entity: 'picture', op: 'update',
    input: { id: 'p01', title: 'Mars', tag: 'red', version: '2' },
    expect: {
      method: 'PUT', path: '/picture/p01', accept: null,
      contentType: 'application/merge-patch+json',
      json: { title: 'Mars' },
      absent: ['id', 'tag', 'version'],
      query: { tag: 'red', version: '2' },
    },
  },
  {
    name: 'a JSON body that is a list goes out as a JSON array',
    entity: 'picture', op: 'create', input: { payload: ['red', 'dusty'] },
    expect: {
      method: 'POST', path: '/picture', accept: null,
      contentType: 'application/json', jsonValue: ['red', 'dusty'],
    },
  },
  {
    name: 'a JSON body that is a string goes out as a JSON string',
    entity: 'picture', op: 'create', input: { payload: 'a moon' },
    expect: {
      method: 'POST', path: '/picture', accept: null,
      contentType: 'application/json', jsonValue: 'a moon',
    },
  },
  {
    name: 'a list routed to POST sends its filters as JSON, and the rest in the query',
    entity: 'finding', op: 'list', input: { range: '1h', limit: '5', page: '2' },
    expect: {
      method: 'POST', path: '/finding/search', accept: 'application/json',
      contentType: 'application/json', json: { range: '1h', limit: '5' }, absent: ['page'],
      query: { page: '2' }, queryAbsent: ['range', 'limit'],
    },
  },
  {
    name: 'a load routed to POST keeps its id in the path and its fields in the body',
    entity: 'finding', op: 'load', input: { id: 'f01', detail: 'full' },
    expect: {
      method: 'POST', path: '/finding/f01/read', accept: null,
      contentType: 'application/json', json: { detail: 'full' }, absent: ['id'],
      queryAbsent: ['id', 'detail'],
    },
  },
  {
    name: 'a remove routed to POST sends the id its body declares',
    entity: 'finding', op: 'remove', input: { id: 'f01' },
    expect: {
      method: 'POST', path: '/finding/delete', accept: null,
      contentType: 'application/json', json: { id: 'f01' }, queryAbsent: ['id'],
    },
  },
  {
    name: 'a DELETE sends the fields its body declares as JSON, and none in the query',
    entity: 'finding', op: 'remove', input: { id: 'f01', secret: 's1', reason: 'done', $action: 'unshare' },
    expect: {
      method: 'DELETE', path: '/finding/f01/share', accept: null,
      contentType: 'application/json', json: { secret: 's1', reason: 'done' }, absent: ['id', '$action'],
      queryAbsent: ['id', 'secret', 'reason', '$action'],
    },
  },
  {
    name: 'a DELETE given no field of its body sends none',
    entity: 'finding', op: 'remove', input: { id: 'f01', $action: 'unshare' },
    expect: { method: 'DELETE', path: '/finding/f01/share', accept: null, noBody: true, queryAbsent: ['$action'] },
  },
  {
    name: 'a body field given under its original name is sent under it',
    entity: 'card', op: 'create',
    input: { account_id: 'a01', label: 'L', cardSettings: { theme: 'dark' }, allowedPaymentMethods: ['visa', 'amex'] },
    expect: {
      method: 'POST', path: '/account/a01/card', accept: 'application/json', contentType: 'application/json',
      json: { label: 'L', cardSettings: { theme: 'dark' }, allowedPaymentMethods: ['visa', 'amex'] },
      absent: ['account_id', 'accountId', 'card_setting', 'allowed_payment_method'],
    },
  },
  {
    name: 'a body field given under its canonical name is sent under the original',
    entity: 'card', op: 'create',
    input: { account_id: 'a01', label: 'L', card_setting: { theme: 'dark' }, allowed_payment_method: ['visa'] },
    expect: {
      method: 'POST', path: '/account/a01/card', accept: 'application/json', contentType: 'application/json',
      json: { label: 'L', cardSettings: { theme: 'dark' }, allowedPaymentMethods: ['visa'] },
      absent: ['account_id', 'card_setting', 'allowed_payment_method'],
    },
  },
  {
    name: 'a body field given under both names is sent once, from the canonical',
    entity: 'card', op: 'create',
    input: { account_id: 'a01', card_setting: { theme: 'canonical' }, cardSettings: { theme: 'original' } },
    expect: {
      method: 'POST', path: '/account/a01/card', accept: 'application/json', contentType: 'application/json',
      json: { cardSettings: { theme: 'canonical' } },
      absent: ['account_id', 'card_setting', 'label', 'allowedPaymentMethods'],
    },
  },
  {
    name: 'a body field the model does not know is sent under the name given',
    entity: 'card', op: 'create',
    input: { account_id: 'a01', label: 'L', googlePaySettings: { mode: 'on' }, google_pay_setting: 'g' },
    expect: {
      method: 'POST', path: '/account/a01/card', accept: 'application/json', contentType: 'application/json',
      json: { label: 'L', googlePaySettings: { mode: 'on' }, google_pay_setting: 'g' },
      absent: ['account_id'],
    },
  },
  {
    name: 'path parameters and routed arguments stay out of a body that passes fields through',
    entity: 'card', op: 'update',
    input: { id: 'k01', resourceId: 'k01', label: 'L', trace: 't1', mystery: 'm' },
    expect: {
      method: 'PUT', path: '/card/k01', accept: 'application/json', contentType: 'application/json',
      json: { label: 'L', mystery: 'm' },
      absent: ['id', 'resourceId', 'trace', 'X-Trace'],
      headers: { 'x-trace': 't1' },
    },
  },
  {
    name: 'a write that declares no body sends its arguments, no body and no content type',
    entity: 'finding', op: 'update',
    input: { id: 'f01', trace: 't1', session_id: 's1', verbose: 'yes' },
    expect: {
      method: 'PUT', path: '/finding/f01/seen', accept: null, noBody: true,
      headers: { 'x-trace': 't1' }, cookies: ['SESSIONID=s1'], query: { verbose: 'yes' },
    },
  },
  {
    name: 'a text outside ASCII goes out in a URL and in a cookie as its UTF-8 bytes',
    entity: 'finding', op: 'update',
    input: { id: 'é€😀', session_id: 'ü', verbose: '日本' },
    expect: {
      method: 'PUT', path: '/finding/%C3%A9%E2%82%AC%F0%9F%98%80/seen', accept: null, noBody: true,
      cookies: ['SESSIONID=%C3%BC'], query: { verbose: '日本' },
    },
  },
  {
    name: 'a list or a map inside another goes out as its JSON text',
    entity: 'finding', op: 'update',
    input: { id: { a: { b: 1 } }, trace: [{ b: 1 }, 2], session_id: [[1, 2]], verbose: { c: [1, 'x'] } },
    expect: {
      method: 'PUT', path: '/finding/a,%7B%22b%22%3A1%7D/seen', accept: null, noBody: true,
      headers: { 'x-trace': '{"b":1},2' }, cookies: ['SESSIONID=%5B1%2C2%5D'], query: { c: '[1,"x"]' },
    },
  },
  {
    name: 'a list or a map inside another goes out as its JSON text in a raw request too',
    entity: 'cat', op: 'direct',
    input: {
      path: '/cat/{id}', params: { id: [[1, 2]] }, query: { c: [{ b: 1 }] }, headers: { 'X-Trace': { a: [1, 2] } },
    },
    expect: {
      method: 'GET', path: '/cat/%5B1%2C2%5D', accept: 'application/json',
      headers: { 'x-trace': 'a,[1,2]' }, query: { c: '{"b":1}' },
    },
  },
  {
    name: 'a write that declares no body and is given nothing sends none',
    entity: 'finding', op: 'create', input: {},
    expect: { method: 'POST', path: '/finding', accept: null, noBody: true },
  },
  {
    name: 'an action that declares no body sends none',
    entity: 'finding', op: 'update', input: { id: 'f01', $action: 'close' },
    expect: { method: 'PUT', path: '/finding/f01/close', accept: null, noBody: true, queryAbsent: ['$action'] },
  },
  {
    name: 'a call without a body keeps the content type it gives itself',
    entity: 'finding', op: 'patch', input: { id: 'f01' }, ctrl: { headers: { 'Content-Type': 'text/plain' } },
    expect: { method: 'PATCH', path: '/finding/f01', accept: null, noBody: true, contentType: 'text/plain' },
  },
  {
    name: 'a DELETE without a body states no content type',
    entity: 'cat', op: 'remove', input: { id: 'c01' },
    expect: { method: 'DELETE', path: '/cat/c01', accept: null, noBody: true },
  },
  {
    name: 'a call that gives what another route asks for beyond its own takes that one',
    entity: 'cat', op: 'remove', input: { id: 'c01', reason: 'lost' },
    expect: {
      method: 'DELETE', path: '/stray', accept: null, noBody: true, query: { id: 'c01', reason: 'lost' },
    },
  },
  {
    name: 'a direct DELETE without a body states no content type',
    entity: 'cat', op: 'direct', input: { method: 'DELETE', path: '/cat/{id}', params: { id: 'c01' } },
    expect: { method: 'DELETE', path: '/cat/c01', accept: 'application/json', noBody: true },
  },
  {
    name: 'a direct POST without a body states its length, and no content type',
    entity: 'cat', op: 'direct', input: { method: 'POST', path: '/cat' },
    expect: { method: 'POST', path: '/cat', accept: 'application/json', noBody: true },
  },
  {
    name: 'a direct DELETE without a body keeps the content type it gives itself',
    entity: 'cat', op: 'direct',
    input: { method: 'DELETE', path: '/cat/{id}', params: { id: 'c01' }, headers: { 'Content-Type': 'text/plain' } },
    expect: { method: 'DELETE', path: '/cat/c01', accept: 'application/json', noBody: true, contentType: 'text/plain' },
  },
  {
    name: 'a name beyond the arguments goes out as JSON where no body is declared',
    entity: 'finding', op: 'update', input: { id: 'f01', trace: 't1', title: 'Cracked', note: 'n' },
    expect: {
      method: 'PUT', path: '/finding/f01/seen', accept: null,
      contentType: 'application/json', json: { title: 'Cracked', note: 'n' }, absent: ['id', 'trace'],
      headers: { 'x-trace': 't1' },
    },
  },
  {
    name: 'an event stream that answers a JSON operation is its record\'s text',
    entity: 'cat', op: 'load', input: { id: 'stream' }, answer: EVENTS,
    expect: { method: 'GET', path: '/cat/stream', accept: 'application/json' },
  },
  {
    name: 'an event stream that answers direct() is its data',
    entity: 'cat', op: 'direct', input: { path: '/cat/stream' }, answer: EVENTS,
    expect: { method: 'GET', path: '/cat/stream', accept: 'application/json' },
  },
  {
    name: 'an event stream that answers a list fails it',
    entity: 'cat', op: 'list', input: { class: 'stream' },
    expect: {
      fails: ['expected JSON, got Text/Event-Stream'],
      method: 'GET', path: '/cat', accept: 'application/json', query: { class: 'stream' },
    },
  },
  {
    name: 'a GraphQL input object holds what a call passes',
    entity: 'ticket', op: 'create', input: { id: 't01', title: 'Mars' },
    expect: {
      method: 'POST', path: '', accept: null, contentType: 'application/json',
      json: { variables: { input: { id: 't01', title: 'Mars' } } },
    },
  },
  {
    name: 'a GraphQL input object leaves out what another variable takes',
    entity: 'ticket', op: 'update', input: { id: 't01', label_id: 'l01', title: 'Mars' },
    expect: {
      method: 'POST', path: '', accept: null, contentType: 'application/json',
      json: { variables: { id: 't01', label_id: 'l01', input: { title: 'Mars' } } },
    },
  },
  {
    name: 'a GraphQL list without arguments sends no variable',
    entity: 'ticket', op: 'list', input: {},
    expect: {
      method: 'POST', path: '', accept: null, contentType: 'application/json', json: { variables: {} },
    },
  },
  {
    name: 'a GraphQL list sends the one argument a call gives',
    entity: 'ticket', op: 'list', input: { first: 2 },
    expect: {
      method: 'POST', path: '', accept: null, contentType: 'application/json', json: { variables: { first: 2 } },
    },
  },
  {
    name: 'a GraphQL argument that is an input object goes out as a call gives it',
    entity: 'ticket', op: 'list', input: { filter: { title: { eq: 'Mars' } }, first: 2 },
    expect: {
      method: 'POST', path: '', accept: null, contentType: 'application/json',
      json: { variables: { filter: { title: { eq: 'Mars' } }, first: 2 } },
    },
  },
  {
    name: 'a GraphQL argument that is a dot goes out, since no path holds it',
    entity: 'ticket', op: 'list', input: { after: '.' },
    expect: {
      method: 'POST', path: '', accept: null, contentType: 'application/json', json: { variables: { after: '.' } },
    },
  },
  {
    name: 'a body with no declared type is JSON, as before',
    entity: 'planet', op: 'create', input: { title: 'Mars' },
    expect: {
      method: 'POST', path: '/planet', accept: null,
      contentType: 'application/json', json: { title: 'Mars' },
    },
  },
]


const MEDIA_RAN = /media-probe: ran (\d+) cases/


// One case per operation: each sends one request when the server answers, and
// must raise when nothing does.
const UNSENT_CASES: MediaCase[] = [
  'JSON beside images and HTML asks for JSON alone',
  'a JSON-only response asks for JSON',
  'a body with no declared type is JSON, as before',
  'a declared JSON type replaces the default',
  'a patch goes out as a PATCH, with only the fields given',
  'no declared response body sends no Accept',
].map((name) => MEDIA_CASES.find((c) => name === c.name)!)


// What a probe printed, a line at a time. A test runner may indent it, and
// zig's build runner opens a step's captured stderr with terminal codes.
function printedLines(out: string): string[] {
  return out.replace(/\x1b(?:\[[0-?]*[ -\/]*[@-~]|[()][0-9A-Za-z])/g, '')
    .split(/\r?\n/).map((line) => line.trim())
}


// The error line each case's operation printed, or null where it returned.
function mediaRaised(cases: MediaCase[], out: string): (string | null)[] {
  const lines = printedLines(out)
  return cases.map((_c, i) =>
    lines.find((line) => line.startsWith('media-probe: case ' + i + ': ')) ?? null)
}


// A case that must raise, against the error line its operation printed, and
// one without a body or with an answer to compare, which must return.
function mediaRaises(cases: MediaCase[], out: string): string[] {
  const raised = mediaRaised(cases, out)
  return cases.flatMap((c, i) => (c.expect.noBody || null != c.answer) && null != raised[i] ?
    [i + ' ' + c.name + ': the call raised ' + JSON.stringify(raised[i])] :
    (c.expect.raises || c.expect.fails || [])
      .filter((text) => !String(raised[i] ?? '').includes(text))
      .map((text) => i + ' ' + c.name + ': the error ' + JSON.stringify(raised[i]) +
        ' does not name ' + JSON.stringify(text)))
}


function baseMedia(type: string | undefined): string {
  return String(type ?? '').split(';')[0].trim().toLowerCase()
}


// JSON text with object keys sorted, so that values compare whatever
// order a target serialised their keys in.
function sortedJson(value: any): string {
  const sorted = (v: any): any => Array.isArray(v) ? v.map(sorted) :
    null != v && 'object' === typeof v ?
      Object.fromEntries(Object.keys(v).sort().map((k) => [k, sorted(v[k])])) : v
  return JSON.stringify(sorted(value)) ?? 'undefined'
}


// What a case sent, against what it should have: an empty list when they agree.
function mediaFailures(cases: MediaCase[], records: MediaRecord[]): string[] {
  const out: string[] = []

  cases.forEach((c, i) => {
    const sent = records.filter((r) => i === r.case)
    if (null != c.expect.raises) {
      if (0 !== sent.length) out.push(i + ' ' + c.name + ': expected no request, got ' + sent.length)
      return
    }
    if (1 !== sent.length) {
      out.push(i + ' ' + c.name + ': expected one request, got ' + sent.length)
      return
    }
    const r = sent[0]
    const fail = (what: string, got: any, want: any) =>
      out.push(i + ' ' + c.name + ': ' + what + ' was ' + JSON.stringify(got) +
        ', expected ' + JSON.stringify(want))

    if (c.expect.method !== r.method.toUpperCase()) fail('method', r.method, c.expect.method)
    if (c.expect.path !== r.path) fail('path', r.path, c.expect.path)

    // A transport's own default, such as fetch's, asks for anything.
    const accept = '*/*' === r.headers.accept ? null : r.headers.accept ?? null
    if (c.expect.accept !== accept) fail('accept', accept, c.expect.accept)

    if (null != c.expect.contentType &&
      c.expect.contentType !== baseMedia(r.headers['content-type'])) {
      fail('content-type', r.headers['content-type'], c.expect.contentType)
    }

    if (null != c.expect.bodyHex && c.expect.bodyHex !== r.bodyHex) {
      fail('body', r.bodyHex, c.expect.bodyHex)
    }

    if (null != c.expect.bodySent) {
      const boundary = /boundary="?([^";]+)/.exec(r.headers['content-type'] ?? '')?.[1]
      const text = Buffer.from(r.bodyHex, 'hex').toString('utf8')
      const sent = null == boundary ? text : text.split(boundary).join('BOUNDARY')
      if (c.expect.bodySent !== sent) fail('body text', sent, c.expect.bodySent)
    }

    if (c.expect.noBody) {
      if ('' !== r.bodyHex) fail('body', Buffer.from(r.bodyHex, 'hex').toString('utf8'), '')
      if (null == c.expect.contentType && null != r.headers['content-type']) {
        fail('content-type', r.headers['content-type'], null)
      }
    }

    if (undefined !== c.expect.jsonValue) {
      const text = Buffer.from(r.bodyHex, 'hex').toString('utf8')
      let value: any
      try { value = JSON.parse(text) }
      catch (_e) { value = undefined }
      if (JSON.stringify(value) !== JSON.stringify(c.expect.jsonValue)) {
        fail('body text', text, JSON.stringify(c.expect.jsonValue))
      }
    }

    if (null != c.expect.json || null != c.expect.absent) {
      let json: any
      try { json = JSON.parse(Buffer.from(r.bodyHex, 'hex').toString('utf8')) }
      catch (_e) { json = undefined }
      for (const [key, value] of Object.entries(c.expect.json || {})) {
        if (sortedJson(value) !== sortedJson(json?.[key])) fail('JSON body ' + key, json, c.expect.json)
      }
      for (const key of c.expect.absent || []) {
        if (null == json || 'object' !== typeof json || key in json) {
          fail('JSON body without ' + key, json, c.expect.absent)
        }
      }
    }

    for (const [name, value] of Object.entries(c.expect.headers || {})) {
      if (value !== r.headers[name]) fail('header ' + name, r.headers[name], value)
    }

    const cookies = String(r.headers.cookie ?? '').split(';').map((piece) => piece.trim())
    for (const piece of c.expect.cookies || []) {
      if (!cookies.includes(piece)) fail('cookie ' + piece, r.headers.cookie, c.expect.cookies)
    }

    for (const [name, value] of Object.entries(c.expect.query || {})) {
      if (value !== r.query[name]) fail('query ' + name, r.query[name], value)
    }
    for (const name of c.expect.queryAbsent || []) {
      if (name in r.query) fail('query without ' + name, r.query, c.expect.queryAbsent)
    }
    if (null != c.expect.search && c.expect.search !== r.search) fail('query text', r.search, c.expect.search)
  })

  return out
}


// A case's request, as a record: the case comes from the `/c<N>` the probe
// put in front of every route.
function mediaRecord(method: string, url: string, headers: Record<string, any>,
  bodyHex: string): MediaRecord {
  const parsed = new URL(url, 'http://media.test')
  const path = parsed.pathname
  const m = /^\/c(\d+)(\/.*)?$/.exec(path)
  const lower: Record<string, string> = {}
  for (const [k, v] of Object.entries(headers || {})) {
    lower[k.toLowerCase()] = Array.isArray(v) ? v.join(', ') : String(v)
  }
  return {
    case: null == m ? -1 : Number(m[1]),
    method: String(method || 'GET'),
    path: null == m ? path : m[2] ?? '',
    query: Object.fromEntries(parsed.searchParams),
    search: parsed.search.slice(1),
    headers: lower,
    bodyHex: String(bodyHex || '').toLowerCase(),
  }
}


// A probe without a live transport prints each request as a line of its own.
function mediaPrinted(out: string): MediaRecord[] {
  return printedLines(out)
    .filter((line) => line.startsWith('MEDIA-REQUEST '))
    .map((line) => {
      const r = JSON.parse(line.slice('MEDIA-REQUEST '.length))
      return mediaRecord(r.method, r.url, r.headers, r.bodyHex)
    })
}


// Records each request, and answers JSON, a list for a collection route, or an
// event stream where the URL ends in `stream`. A write or a DELETE is refused
// where servers refuse one: its empty body is declared as JSON or as a type
// Fastify has no parser for, its body is declared as nothing, or it is a write
// that states no length.
const MEDIA_SERVER = `
const http = require('node:http')
const fs = require('node:fs')
const log = process.argv[2]
const server = http.createServer((req, res) => {
  const chunks = []
  req.on('data', (c) => chunks.push(c))
  req.on('end', () => {
    const sent = Buffer.concat(chunks)
    fs.appendFileSync(log, JSON.stringify({
      method: req.method, url: req.url, headers: req.headers,
      bodyHex: sent.toString('hex'),
    }) + '\\n')
    if (/[/=]stream$/.test(req.url)) {
      res.writeHead(200, { 'content-type': '${EVENTS_TYPE}' })
      res.write(${EVENTS_SOURCE}.slice(0, 11))
      return setTimeout(() => res.end(${EVENTS_SOURCE}.slice(11)), 10)
    }
    const type = req.headers['content-type']?.split(';')[0].trim().toLowerCase()
    const chunked = null != req.headers['transfer-encoding']
    const length = req.headers['content-length']
    const refused = !['POST', 'PUT', 'PATCH', 'DELETE'].includes(req.method) ? 0 :
      'DELETE' !== req.method && !chunked && null == length ? 411 :
        null == type ? (chunked || 0 < Number(length) ? 415 : 0) :
          0 < sent.length || 'text/plain' === type ? 0 : 'application/json' === type ? 400 : 415
    const list = 'GET' === req.method && /^\\/c\\d+\\/[^/]+$/.test(req.url.split('?')[0])
    const body = JSON.stringify(0 < refused ? { statusCode: refused } : list ? [] : { id: 'x01', title: 'x' })
    res.writeHead(refused || 200, { 'content-type': 'application/json', 'content-length': Buffer.byteLength(body) })
    res.end(body)
  })
})
server.listen(0, '127.0.0.1', () => console.log('listening ' + server.address().port))
`


const NODE_PROBE = `
const cases = require('./media-cases.json')
const { SDK } = require('SDK_MODULE')

const base = process.env.MEDIA_BASE

;(async () => {
  for (let i = 0; i < cases.length; i++) {
    const c = cases[i]
    const client = new SDK({ base: base + '/c' + i, ...(c.headers ? { headers: c.headers } : {}) })
    const input = { ...c.input }
    if (null != c.bodyHex) input.$body = Buffer.from(c.bodyHex, 'hex')
    if (null != c.bodyText) input.$body = c.bodyText
    const accessor = c.entity.charAt(0).toUpperCase() + c.entity.slice(1)
    try {
      const direct = 'direct' === c.op
      const res = direct ? await client.direct(input) : await client[accessor]()[c.op](input, c.ctrl)
      if (direct && !res.ok) throw new Error('the direct call failed')
      const got = null == c.answer ? undefined : direct ? res.data : res.data().$body
      if (c.answer !== got) throw new Error('the answer was ' + JSON.stringify(got))
    }
    catch (err) {
      console.log('media-probe: case ' + i + ': ' + err.message)
    }
  }
  console.log('media-probe: ran ' + cases.length + ' cases')
})()
`


const GO_PROBE = String.raw`package sdktest

import (
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"testing"

	sdk "GOMODULE"
)

func TestMediaProbe(t *testing.T) {
	data, err := os.ReadFile("../media-cases.json")
	if err != nil {
		t.Fatal(err)
	}
	var cases []map[string]any
	if err := json.Unmarshal(data, &cases); err != nil {
		t.Fatal(err)
	}
	base := os.Getenv("MEDIA_BASE")
	for i, c := range cases {
		opts := map[string]any{"base": fmt.Sprintf("%s/c%d", base, i)}
		if h, ok := c["headers"].(map[string]any); ok {
			opts["headers"] = h
		}
		client := newClient(opts)
		input := map[string]any{}
		if in, ok := c["input"].(map[string]any); ok {
			for k, v := range in {
				input[k] = v
			}
		}
		if h, ok := c["bodyHex"].(string); ok {
			b, _ := hex.DecodeString(h)
			input["$body"] = b
		}
		if s, ok := c["bodyText"].(string); ok {
			input["$body"] = s
		}
		var ent sdk.DemoEntity
		switch c["entity"] {
		case "cat":
			ent = client.Cat(nil)
		case "picture":
			ent = client.Picture(nil)
		case "planet":
			ent = client.Planet(nil)
		case "finding":
			ent = client.Finding(nil)
		case "card":
			ent = client.Card(nil)
		case "ticket":
			ent = client.Ticket(nil)
		case "parcel":
			ent = client.Parcel(nil)
		}
		ctrl, _ := c["ctrl"].(map[string]any)
		var cerr error
		var got any
		switch c["op"] {
		case "load":
			var out any
			if out, cerr = ent.Load(input, ctrl); cerr == nil {
				record, _ := out.(sdk.DemoEntity).Data().(map[string]any)
				got = record["$body"]
			}
		case "list":
			_, cerr = ent.List(input, ctrl)
		case "create":
			_, cerr = ent.Create(input, ctrl)
		case "update":
			_, cerr = ent.Update(input, ctrl)
		case "patch":
			_, cerr = ent.Patch(input, ctrl)
		case "remove":
			_, cerr = ent.Remove(input, ctrl)
		case "direct":
			var res map[string]any
			res, cerr = client.Direct(input)
			got = res["data"]
			if cerr == nil && res["ok"] != true {
				cerr = fmt.Errorf("the direct call failed")
			}
		}
		if want, ok := c["answer"]; ok && cerr == nil && want != got {
			cerr = fmt.Errorf("the answer was %#v", got)
		}
		if cerr != nil {
			fmt.Printf("media-probe: case %d: %v\n", i, cerr)
		}
	}
	fmt.Printf("media-probe: ran %d cases\n", len(cases))
}
`


// Without a live transport, MEDIA_SEAM prints each
// request instead of sending it.
const PY_PROBE = String.raw`
import json, os
from demo_sdk import DemoSDK

with open('media-cases.json', encoding='utf-8') as f:
    cases = json.load(f)
base = os.environ['MEDIA_BASE']
seam = 'MEDIA_SEAM' in os.environ


def printer(url, fetchdef):
    body = fetchdef.get('body')
    if hasattr(body, 'read'):
        body = body.read()
    if isinstance(body, str):
        body = body.encode('utf-8')
    print('MEDIA-REQUEST ' + json.dumps({
        'url': url, 'method': fetchdef.get('method'), 'headers': fetchdef.get('headers'),
        'bodyHex': bytes(body or b'').hex()}))
    if url.endswith(('/stream', '=stream')):
        return {'status': 200, 'statusText': 'OK', 'headers': {'content-type': '${EVENTS_TYPE}'},
                'json': lambda: None, 'body': ${EVENTS_SOURCE}, 'unreadable': True}, None
    return {'status': 200, 'statusText': 'OK', 'headers': {},
            'json': lambda: {'id': 'x01'}, 'body': '{}'}, None


for i, c in enumerate(cases):
    opts = {'base': base + '/c' + str(i)}
    if c.get('headers'):
        opts['headers'] = c['headers']
    if seam:
        opts['system'] = {'fetch': printer}
    client = DemoSDK(opts)
    data = dict(c['input'])
    if 'bodyHex' in c:
        data['$body'] = bytes.fromhex(c['bodyHex'])
    if 'bodyText' in c:
        data['$body'] = c['bodyText']
    ent = getattr(client, c['entity'].capitalize())()
    try:
        direct = 'direct' == c['op']
        res = client.direct(data) if direct else getattr(ent, c['op'])(data, c.get('ctrl'))
        if direct and not res.get('ok'):
            raise Exception('the direct call failed')
        if 'answer' in c:
            got = res['data'] if direct else res.data_get().get('$body')
            if c['answer'] != got:
                raise Exception('the answer was ' + repr(got))
    except Exception as e:
        print('media-probe: case %d: %s' % (i, e))
print('media-probe: ran %d cases' % len(cases))
`


const RB_PROBE = String.raw`
require 'json'
require_relative 'Demo_sdk'

cases = JSON.parse(File.read('media-cases.json', encoding: 'UTF-8'))
base = ENV['MEDIA_BASE']
cases.each_with_index do |c, i|
  opts = { 'base' => "#{base}/c#{i}" }
  opts['headers'] = c['headers'] if c['headers']
  client = DemoSDK.new(opts)
  data = c['input'].dup
  data['$body'] = [c['bodyHex']].pack('H*') if c['bodyHex']
  data['$body'] = c['bodyText'] if c['bodyText']
  ent = client.send(c['entity'].capitalize)
  begin
    direct = 'direct' == c['op']
    res = direct ? client.direct(data) : ent.send(c['op'], data, c['ctrl'])
    raise 'the direct call failed' if direct && !res['ok']
    if c['answer']
      got = direct ? res['data'] : res.data_get['$body']
      raise "the answer was #{got.inspect}" if c['answer'] != got
    end
  rescue StandardError => e
    puts "media-probe: case #{i}: #{e.message}"
  end
end
puts "media-probe: ran #{cases.length} cases"
`


const PHP_PROBE = String.raw`<?php
require_once __DIR__ . '/demo_sdk.php';
$cases = json_decode(file_get_contents('media-cases.json'), true, 512, JSON_THROW_ON_ERROR);
$base = getenv('MEDIA_BASE');
foreach ($cases as $i => $c) {
    $opts = ['base' => $base . '/c' . $i];
    if (isset($c['headers'])) {
        $opts['headers'] = $c['headers'];
    }
    $client = new DemoSDK($opts);
    $data = $c['input'];
    if (isset($c['bodyHex'])) {
        $data['$body'] = hex2bin($c['bodyHex']);
    }
    if (isset($c['bodyText'])) {
        $data['$body'] = $c['bodyText'];
    }
    $accessor = ucfirst($c['entity']);
    try {
        $direct = 'direct' === $c['op'];
        $res = $direct ? $client->direct($data) : $client->$accessor()->{$c['op']}($data, $c['ctrl'] ?? null);
        if ($direct && empty($res['ok'])) {
            throw new Exception('the direct call failed');
        }
        if (isset($c['answer'])) {
            $got = $direct ? $res['data'] : ($res->data_get()['$body'] ?? null);
            if ($c['answer'] !== $got) {
                throw new Exception('the answer was ' . var_export($got, true));
            }
        }
    } catch (Throwable $e) {
        echo 'media-probe: case ' . $i . ': ' . $e->getMessage() . "\n";
    }
}
echo 'media-probe: ran ' . count($cases) . " cases\n";
`


const PERL_PROBE = String.raw`
use strict;
use warnings;
use lib 'lib';
use JSON::PP;
use DemoSDK;

open my $fh, '<', 'media-cases.json' or die $!;
my $cases = decode_json(do { local $/; <$fh> });
my $base = $ENV{MEDIA_BASE};
for my $i (0 .. $#$cases) {
  my $c = $cases->[$i];
  my $opts = { base => "$base/c$i" };
  $opts->{headers} = $c->{headers} if $c->{headers};
  my $client = DemoSDK->new($opts);
  my %data = %{ $c->{input} };
  $data{'$body'} = pack('H*', $c->{bodyHex}) if defined $c->{bodyHex};
  $data{'$body'} = $c->{bodyText} if defined $c->{bodyText};
  my $accessor = ucfirst $c->{entity};
  my $op = $c->{op};
  eval {
    my $direct = 'direct' eq $op;
    my $res = $direct ? $client->direct(\%data) : $client->$accessor->$op(\%data, $c->{ctrl});
    die "the direct call failed\n" if $direct && !$res->{ok};
    if (defined $c->{answer}) {
      my $got = $direct ? $res->{data} : $res->data_get->{'$body'};
      die 'the answer was ' . ($got // 'undef') . "\n" if !defined $got || $c->{answer} ne $got;
    }
    1;
  } or print "media-probe: case $i: $@\n";
}
print 'media-probe: ran ' . scalar(@$cases) . " cases\n";
`


// lua's live transport needs luasocket; without it MEDIA_SEAM prints.
const LUA_PROBE = String.raw`
local json = require("dkjson")
local sdk = require("demo_sdk")

local f = assert(io.open("media-cases.json", "rb"))
local cases = json.decode(f:read("a"))
f:close()
local base = os.getenv("MEDIA_BASE")
local seam = os.getenv("MEDIA_SEAM") ~= nil

local function hex(s)
  return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function unhex(h)
  return (h:gsub("..", function(cc) return string.char(tonumber(cc, 16)) end))
end

local function printer(url, fetchdef)
  local body = fetchdef.body
  print("MEDIA-REQUEST " .. json.encode({
    url = url, method = fetchdef.method, headers = fetchdef.headers,
    bodyHex = type(body) == "string" and hex(body) or "",
  }))
  if url:find("[/=]stream$") then
    return { status = 200, statusText = "OK", headers = { ["content-type"] = "${EVENTS_TYPE}" },
      json = function() return nil end, body = ${EVENTS_SOURCE}, unreadable = true }, nil
  end
  return { status = 200, statusText = "OK", headers = {},
    json = function() return { id = "x01" } end, body = "{}" }, nil
end

for i, c in ipairs(cases) do
  local n = i - 1
  local opts = { base = base .. "/c" .. n }
  if c.headers then opts.headers = c.headers end
  if seam then opts.system = { fetch = printer } end
  local client = sdk.new(opts)
  local data = {}
  for k, v in pairs(c.input) do data[k] = v end
  if c.bodyHex then data["$body"] = unhex(c.bodyHex) end
  if c.bodyText then data["$body"] = c.bodyText end
  local accessor = c.entity:sub(1, 1):upper() .. c.entity:sub(2)
  local ok, res, err = pcall(function()
    local got
    if c.op == "direct" then
      local out = client:direct(data)
      if not out.ok then return nil, "the direct call failed" end
      got = out.data
    else
      local ent = client[accessor](client)
      local out, failed = ent[c.op](ent, data, c.ctrl)
      if failed ~= nil then return nil, failed end
      got = c.answer and out:data_get()["$body"]
    end
    return nil, c.answer and c.answer ~= got and "the answer was " .. tostring(got) or nil
  end)
  if not ok then
    print("media-probe: case " .. n .. ": " .. tostring(res))
  elseif err ~= nil then
    print("media-probe: case " .. n .. ": " .. tostring(err))
  end
end
print("media-probe: ran " .. #cases .. " cases")
`


const JAVA_PROBE = String.raw`
import java.nio.file.*;
import java.util.*;
import voxgig.demosdk.core.*;
import voxgig.demosdk.utility.Json;

public class MediaProbe {
  @SuppressWarnings("unchecked")
  public static void main(String[] args) throws Exception {
    var cases = (List<Map<String, Object>>) Json.parse(Files.readString(Path.of("media-cases.json")));
    String base = System.getenv("MEDIA_BASE");
    for (int i = 0; i < cases.size(); i++) {
      var c = cases.get(i);
      Map<String, Object> opts = new LinkedHashMap<>();
      opts.put("base", base + "/c" + i);
      if (c.get("headers") != null) opts.put("headers", c.get("headers"));
      var client = new DemoSDK(opts);
      Map<String, Object> data = new LinkedHashMap<>((Map<String, Object>) c.get("input"));
      if (c.get("bodyHex") != null) data.put("$body", HexFormat.of().parseHex((String) c.get("bodyHex")));
      if (c.get("bodyText") != null) data.put("$body", c.get("bodyText"));
      try {
        SdkEntity ent = switch ((String) c.get("entity")) {
          case "cat" -> client.cat(null);
          case "picture" -> client.picture(null);
          case "finding" -> client.finding(null);
          case "card" -> client.card(null);
          case "ticket" -> client.ticket(null);
          case "parcel" -> client.parcel(null);
          default -> client.planet(null);
        };
        var ctrl = (Map<String, Object>) c.get("ctrl");
        Object got = null;
        switch ((String) c.get("op")) {
          case "direct" -> {
            var res = client.direct(data);
            if (!Boolean.TRUE.equals(res.get("ok"))) throw new Exception("the direct call failed");
            got = res.get("data");
          }
          case "load" -> got = ((Map<String, Object>) ((Entity) ent.load(data, ctrl)).data()).get("$body");
          case "list" -> ent.list(data, ctrl);
          case "create" -> ent.create(data, ctrl);
          case "update" -> ent.update(data, ctrl);
          case "patch" -> ent.patch(data, ctrl);
          default -> ent.remove(data, ctrl);
        }
        if (c.get("answer") != null && !c.get("answer").equals(got)) {
          throw new Exception("the answer was " + got);
        }
      }
      catch (Exception e) {
        System.out.println("media-probe: case " + i + ": " + e.getMessage());
      }
    }
    System.out.println("media-probe: ran " + cases.size() + " cases");
  }
}
`


const KOTLIN_PROBE = String.raw`package voxgig.demosdk.sdktest

import java.io.File

import org.junit.jupiter.api.Test

import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.core.SdkEntity
import voxgig.demosdk.utility.Json

class MediaProbe {

  @Suppress("UNCHECKED_CAST")
  @Test
  fun mediaProbe() {
    val cases = Json.parse(File("media-cases.json").readText()) as List<Map<String, Any?>>
    val base = System.getenv("MEDIA_BASE")
    for ((i, c) in cases.withIndex()) {
      val opts = linkedMapOf<String, Any?>("base" to base + "/c" + i)
      if (c["headers"] != null) opts["headers"] = c["headers"]
      val client = DemoSDK(opts)
      val data = LinkedHashMap(c["input"] as Map<String, Any?>)
      (c["bodyHex"] as String?)?.let { h ->
        data["\$body"] = ByteArray(h.length / 2) { h.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
      }
      (c["bodyText"] as String?)?.let { data["\$body"] = it }
      try {
        val ent: SdkEntity = when (c["entity"]) {
          "cat" -> client.cat(null)
          "picture" -> client.picture(null)
          "finding" -> client.finding(null)
          "card" -> client.card(null)
          "ticket" -> client.ticket(null)
          "parcel" -> client.parcel(null)
          else -> client.planet(null)
        }
        val ctrl = c["ctrl"] as MutableMap<String, Any?>?
        var got: Any? = null
        when (c["op"]) {
          "direct" -> {
            val res = client.direct(data)
            check(res["ok"] == true) { "the direct call failed" }
            got = res["data"]
          }
          "load" -> got = ((ent.load(data, ctrl) as SdkEntity).data() as Map<*, *>)["\$body"]
          "list" -> ent.list(data, ctrl)
          "create" -> ent.create(data, ctrl)
          "update" -> ent.update(data, ctrl)
          "patch" -> ent.patch(data, ctrl)
          else -> ent.remove(data, ctrl)
        }
        check(c["answer"] == null || c["answer"] == got) { "the answer was " + got }
      } catch (e: Exception) {
        println("media-probe: case " + i + ": " + e.message)
      }
    }
    println("media-probe: ran " + cases.size + " cases")
  }
}
`


const SCALA_PROBE = String.raw`
import java.nio.file.{Files, Paths}
import java.util.{LinkedHashMap, List => JList, Map => JMap}
import voxgig.demosdk.core.{DemoSDK, Entity, SdkEntity}
import voxgig.demosdk.utility.Json

object MediaProbeMain {
  def main(args: Array[String]): Unit = {
    val cases = Json.parse(new String(Files.readAllBytes(Paths.get("media-cases.json")), "UTF-8"))
      .asInstanceOf[JList[JMap[String, Object]]]
    val base = System.getenv("MEDIA_BASE")
    for (i <- 0 until cases.size()) {
      val c = cases.get(i)
      val opts = new LinkedHashMap[String, Object]()
      opts.put("base", base + "/c" + i)
      if (c.get("headers") != null) opts.put("headers", c.get("headers"))
      val client = new DemoSDK(opts)
      val data = new LinkedHashMap[String, Object](c.get("input").asInstanceOf[JMap[String, Object]])
      c.get("bodyHex") match {
        case h: String => data.put("$body", h.grouped(2).map(Integer.parseInt(_, 16).toByte).toArray)
        case _ =>
      }
      c.get("bodyText") match {
        case t: String => data.put("$body", t)
        case _ =>
      }
      try {
        val ent: SdkEntity = c.get("entity") match {
          case "cat" => client.cat(null)
          case "picture" => client.picture(null)
          case "finding" => client.finding(null)
          case "card" => client.card(null)
          case "ticket" => client.ticket(null)
          case "parcel" => client.parcel(null)
          case _ => client.planet(null)
        }
        val ctrl = c.get("ctrl").asInstanceOf[JMap[String, Object]]
        var got: Object = null
        c.get("op") match {
          case "direct" =>
            val res = client.direct(data)
            if (java.lang.Boolean.TRUE != res.get("ok")) throw new Exception("the direct call failed")
            got = res.get("data")
          case "load" =>
            got = ent.load(data, ctrl).asInstanceOf[Entity].data().asInstanceOf[JMap[String, Object]].get("$body")
          case "list" => ent.list(data, ctrl)
          case "create" => ent.create(data, ctrl)
          case "update" => ent.update(data, ctrl)
          case "patch" => ent.patch(data, ctrl)
          case _ => ent.remove(data, ctrl)
        }
        if (c.get("answer") != null && c.get("answer") != got) throw new Exception("the answer was " + got)
      }
      catch {
        case e: Exception => println("media-probe: case " + i + ": " + e.getMessage)
      }
    }
    println("media-probe: ran " + cases.size() + " cases")
  }
}
`


const CSHARP_PROBE = String.raw`
using DemoSdk;
using System.Text.Json;

public static class MediaProbe
{
    static object? Value(JsonElement e) => e.ValueKind switch
    {
        JsonValueKind.Object => e.EnumerateObject().ToDictionary(p => p.Name, p => Value(p.Value)),
        JsonValueKind.Array => e.EnumerateArray().Select(Value).ToList(),
        JsonValueKind.String => e.GetString(),
        JsonValueKind.Number => e.TryGetInt64(out var n) ? (object)n : e.GetDouble(),
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        JsonValueKind.Null => null,
        _ => throw new Exception("unexpected fixture value"),
    };

    public static void Main()
    {
        using var fixture = JsonDocument.Parse(File.ReadAllText("media-cases.json"));
        var cases = (List<object?>)Value(fixture.RootElement)!;
        var mbase = Environment.GetEnvironmentVariable("MEDIA_BASE");
        for (var i = 0; i < cases.Count; i++)
        {
            var c = (Dictionary<string, object?>)cases[i]!;
            var opts = new Dictionary<string, object?> { ["base"] = mbase + "/c" + i };
            if (c.TryGetValue("headers", out var h) && h != null) opts["headers"] = h;
            var client = new DemoSDK(opts);
            var data = new Dictionary<string, object?>((Dictionary<string, object?>)c["input"]!);
            if (c.TryGetValue("bodyHex", out var hex) && hex is string hs) data["$body"] = Convert.FromHexString(hs);
            if (c.TryGetValue("bodyText", out var text) && text is string ts) data["$body"] = ts;
            try
            {
                var ent = (string)c["entity"]! switch
                {
                    "cat" => client.Cat(),
                    "picture" => client.Picture(),
                    "finding" => client.Finding(),
                    "card" => client.Card(),
                    "ticket" => client.Ticket(),
                    "parcel" => client.Parcel(),
                    _ => client.Planet(),
                };
                var ctrl = c.TryGetValue("ctrl", out var cv) ? cv as Dictionary<string, object?> : null;
                object? got = null;
                switch ((string)c["op"]!)
                {
                    case "direct":
                        var res = client.Direct(data);
                        if (res.GetValueOrDefault("ok") is not true) throw new Exception("the direct call failed");
                        got = res.GetValueOrDefault("data");
                        break;
                    case "load":
                        got = ((Dictionary<string, object?>)((IEntity)ent.Load(data, ctrl)!).Data()!).GetValueOrDefault("$body");
                        break;
                    case "list": ent.List(data, ctrl); break;
                    case "create": ent.Create(data, ctrl); break;
                    case "update": ent.Update(data, ctrl); break;
                    case "patch": ent.Patch(data, ctrl); break;
                    default: ent.Remove(data, ctrl); break;
                }
                if (c.TryGetValue("answer", out var answer) && !Equals(answer, got)) throw new Exception("the answer was " + got);
            }
            catch (Exception e)
            {
                Console.WriteLine($"media-probe: case {i}: {e.Message}");
            }
        }
        Console.WriteLine($"media-probe: ran {cases.Count} cases");
    }
}
`


const SWIFT_PROBE = String.raw`import Foundation
import XCTest
@testable import DemoSdk

final class MediaProbeTest: XCTestCase {
  func testMediaProbe() throws {
    let env = ProcessInfo.processInfo.environment
    let text = try String(contentsOfFile: env["MEDIA_CASES"] ?? "media-cases.json", encoding: .utf8)
    let cases = try JSON.parse(text).asList?.items ?? []
    let base = env["MEDIA_BASE"] ?? ""
    for (i, c) in cases.enumerated() {
      let opts = VMap()
      opts.entries["base"] = .string(base + "/c" + String(i))
      let headers = gp(c, "headers")
      if !isNil(headers) { opts.entries["headers"] = headers }
      let client = try DemoSDK(opts)
      let data = VMap()
      for (k, v) in gp(c, "input").asMap?.entries ?? [:] { data.entries[k] = v }
      if let hex = gp(c, "bodyHex").asString {
        var bytes = [UInt8]()
        var idx = hex.startIndex
        while idx < hex.endIndex {
          let next = hex.index(idx, offsetBy: 2)
          bytes.append(UInt8(hex[idx..<next], radix: 16)!)
          idx = next
        }
        data.entries["$body"] = .nat(Data(bytes))
      }
      if let t = gp(c, "bodyText").asString { data.entries["$body"] = .string(t) }
      do {
        let ent: DemoEntityBase
        switch gp(c, "entity").asString {
        case "cat": ent = client.Cat(nil)
        case "picture": ent = client.Picture(nil)
        case "finding": ent = client.Finding(nil)
        case "card": ent = client.Card(nil)
        case "ticket": ent = client.Ticket(nil)
        case "parcel": ent = client.Parcel(nil)
        default: ent = client.Planet(nil)
        }
        let ctrl = gp(c, "ctrl").asMap
        var got: Value = .noval
        switch gp(c, "op").asString {
        case "direct":
          let res = client.direct(data)
          if gp(res, "ok") != .bool(true) { print("media-probe: case \(i): the direct call failed") }
          got = gp(res, "data")
        case "load":
          let loaded = try ent.load(data, ctrl).asNative as? DemoEntityBase
          got = gp(loaded?.data(nil) ?? .noval, "$body")
        case "list": _ = try ent.list(data, ctrl)
        case "create": _ = try ent.create(data, ctrl)
        case "update": _ = try ent.update(data, ctrl)
        case "patch": _ = try ent.patch(data, ctrl)
        default: _ = try ent.remove(data, ctrl)
        }
        let answer = gp(c, "answer")
        if !isNil(answer) && answer != got { print("media-probe: case \(i): the answer was \(stringify(got))") }
      } catch {
        print("media-probe: case \(i): \(error)")
      }
    }
    print("media-probe: ran \(cases.count) cases")
  }
}
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.MediaProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  test "media probe" do
    cases = Demo.Json.parse(File.read!("media-cases.json"))
    base = System.get_env("MEDIA_BASE")
    n = S.size(cases)

    Enum.each(0..(n - 1), fn i ->
      c = S.getelem(cases, i)
      opts = S.jm(["base", base <> "/c" <> Integer.to_string(i)])
      headers = S.getprop(c, "headers")
      if headers != nil, do: S.setprop(opts, "headers", headers)
      client = Demo.new(opts)
      data = S.clone(S.getprop(c, "input"))
      hex = S.getprop(c, "bodyHex")
      if hex != nil, do: S.setprop(data, "$body", Base.decode16!(hex, case: :lower))
      text = S.getprop(c, "bodyText")
      if text != nil, do: S.setprop(data, "$body", text)

      try do
        {ent, mod} =
          case S.getprop(c, "entity") do
            "cat" -> {Demo.cat(client), Demo.Entity.Cat}
            "picture" -> {Demo.picture(client), Demo.Entity.Picture}
            "finding" -> {Demo.finding(client), Demo.Entity.Finding}
            "card" -> {Demo.card(client), Demo.Entity.Card}
            "ticket" -> {Demo.ticket(client), Demo.Entity.Ticket}
            "parcel" -> {Demo.parcel(client), Demo.Entity.Parcel}
            _ -> {Demo.planet(client), Demo.Entity.Planet}
          end

        got =
          case S.getprop(c, "op") do
            "direct" ->
              res = Demo.direct(client, data)
              if S.getprop(res, "ok") != true, do: raise("the direct call failed")
              S.getprop(res, "data")

            op ->
              loaded = apply(mod, String.to_atom(op), [ent, data, S.getprop(c, "ctrl")])
              if S.getprop(c, "answer") != nil, do: S.getprop(mod.data_get(loaded), "$body")
          end

        want = S.getprop(c, "answer")
        if want != nil and got != want, do: raise("the answer was " <> inspect(got))
      rescue
        e -> IO.puts("media-probe: case #{i}: #{Exception.message(e)}")
      end
    end)

    IO.puts("media-probe: ran #{n} cases")
  end
end
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.api :as api]
         '[sdk.core :as core]
         '[voxgig.struct :as vs]
         '[sdk.entity.cat :as e-cat]
         '[sdk.entity.picture :as e-picture]
         '[sdk.entity.planet :as e-planet]
         '[sdk.entity.finding :as e-finding]
         '[sdk.entity.card :as e-card]
         '[sdk.entity.ticket :as e-ticket]
         '[sdk.entity.parcel :as e-parcel])

(def cases (core/json-parse (slurp "media-cases.json")))
(def base (System/getenv "MEDIA_BASE"))

(defn- unhex [^String h]
  (byte-array (map (fn [i] (unchecked-byte (Integer/parseInt (subs h (* 2 i) (+ 2 (* 2 i))) 16)))
                   (range (quot (count h) 2)))))

(doseq [i (range (vs/size cases))]
  (let [c (vs/getelem cases i)
        opts (vs/jm "base" (str base "/c" i))
        _ (when-let [h (vs/getprop c "headers")] (.put ^java.util.Map opts "headers" h))
        client (api/make-sdk opts)
        data (vs/clone (vs/getprop c "input"))]
    (when-let [h (vs/getprop c "bodyHex")] (.put ^java.util.Map data "$body" (unhex h)))
    (when-let [t (vs/getprop c "bodyText")] (.put ^java.util.Map data "$body" t))
    (try
      (let [entity (vs/getprop c "entity")
            op (vs/getprop c "op")
            ent (case entity
                  "cat" (api/cat client nil)
                  "picture" (api/picture client nil)
                  "finding" (api/finding client nil)
                  "card" (api/card client nil)
                  "ticket" (api/ticket client nil)
                  "parcel" (api/parcel client nil)
                  (api/planet client nil))
            f (case [entity op]
                ["cat" "load"] e-cat/load
                ["cat" "list"] e-cat/list
                ["cat" "create"] e-cat/create
                ["cat" "update"] e-cat/update
                ["cat" "remove"] e-cat/remove
                ["cat" "direct"] (fn [_ent args _ctrl]
                                   (let [res (api/direct client args)]
                                     (when-not (true? (vs/getprop res "ok"))
                                       (throw (Exception. "the direct call failed")))
                                     res))
                ["picture" "load"] e-picture/load
                ["picture" "update"] e-picture/update
                ["picture" "patch"] e-picture/patch
                ["picture" "create"] e-picture/create
                ["finding" "list"] e-finding/list
                ["finding" "load"] e-finding/load
                ["finding" "remove"] e-finding/remove
                ["finding" "create"] e-finding/create
                ["finding" "update"] e-finding/update
                ["finding" "patch"] e-finding/patch
                ["card" "create"] e-card/create
                ["card" "update"] e-card/update
                ["card" "patch"] e-card/patch
                ["ticket" "create"] e-ticket/create
                ["ticket" "list"] e-ticket/list
                ["ticket" "update"] e-ticket/update
                ["parcel" "list"] e-parcel/list
                ["parcel" "create"] e-parcel/create
                ["parcel" "update"] e-parcel/update
                e-planet/create)
            out (f ent data (or (vs/getprop c "ctrl") (vs/jm)))
            want (vs/getprop c "answer")
            got (when want (if (= "direct" op) (vs/getprop out "data") (vs/getprop ((:data-get out)) "$body")))]
        (when (not= want got) (throw (Exception. (str "the answer was " (pr-str got))))))
      (catch Throwable e (println (str "media-probe: case " i ": " (.getMessage e)))))))

(println (str "media-probe: ran " (vs/size cases) " cases"))
`


const RUST_PROBE = String.raw`
use demo_sdk::core::helpers::{getp, jo, setp};
use demo_sdk::utility::voxgigstruct as vs;
use demo_sdk::{bytes_value, json_parse, DemoEntity, DemoSDK, Entity, Value};

macro_rules! call {
    ($ent:expr, $op:ident, $data:expr, $ctrl:expr) => {
        $ent.$op($data, $ctrl).map(|_| ()).map_err(|e| e.to_string())
    };
}

#[test]
fn media_probe() {
    let cases = json_parse(&std::fs::read_to_string("media-cases.json").unwrap()).unwrap();
    let base = std::env::var("MEDIA_BASE").unwrap();
    let n = match &cases {
        Value::List(l) => l.borrow().len(),
        _ => 0,
    };
    for i in 0..n {
        let c = vs::get_elem(&cases, &Value::Num(i as f64), Value::Noval);
        let opts = jo(vec![("base", Value::str(format!("{}/c{}", base, i)))]);
        let headers = getp(&c, "headers");
        if !headers.is_noval() {
            setp(&opts, "headers", headers);
        }
        let client = DemoSDK::new(opts).unwrap();
        let data = vs::clone(&getp(&c, "input"));
        if let Value::Str(h) = getp(&c, "bodyHex") {
            let bytes: Vec<u8> = (0..h.len() / 2)
                .map(|j| u8::from_str_radix(&h[2 * j..2 * j + 2], 16).unwrap())
                .collect();
            setp(&data, "$body", bytes_value(&bytes));
        }
        if let Value::Str(t) = getp(&c, "bodyText") {
            setp(&data, "$body", Value::Str(t));
        }
        let text = |k: &str| match getp(&c, k) {
            Value::Str(s) => s,
            _ => String::new(),
        };
        let mut got = Value::Noval;
        let res = match (text("entity").as_str(), text("op").as_str()) {
            ("cat", "load") => client
                .cat(Value::Noval)
                .load(data, getp(&c, "ctrl"))
                .map(|ent| got = getp(&ent.data(None), "$body"))
                .map_err(|e| e.to_string()),
            ("cat", "list") => call!(client.cat(Value::Noval), list, data, getp(&c, "ctrl")),
            ("cat", "create") => call!(client.cat(Value::Noval), create, data, getp(&c, "ctrl")),
            ("cat", "update") => call!(client.cat(Value::Noval), update, data, getp(&c, "ctrl")),
            ("cat", "remove") => call!(client.cat(Value::Noval), remove, data, getp(&c, "ctrl")),
            ("cat", "direct") => match client.direct(data) {
                Ok(res) if matches!(getp(&res, "ok"), Value::Bool(true)) => {
                    got = getp(&res, "data");
                    Ok(())
                }
                Ok(_) => Err(String::from("the direct call failed")),
                Err(e) => Err(e.to_string()),
            },
            ("picture", "load") => call!(client.picture(Value::Noval), load, data, getp(&c, "ctrl")),
            ("picture", "update") => call!(client.picture(Value::Noval), update, data, getp(&c, "ctrl")),
            ("picture", "patch") => call!(client.picture(Value::Noval), patch, data, getp(&c, "ctrl")),
            ("picture", "create") => call!(client.picture(Value::Noval), create, data, getp(&c, "ctrl")),
            ("finding", "list") => call!(client.finding(Value::Noval), list, data, getp(&c, "ctrl")),
            ("finding", "load") => call!(client.finding(Value::Noval), load, data, getp(&c, "ctrl")),
            ("finding", "remove") => call!(client.finding(Value::Noval), remove, data, getp(&c, "ctrl")),
            ("finding", "create") => call!(client.finding(Value::Noval), create, data, getp(&c, "ctrl")),
            ("finding", "update") => call!(client.finding(Value::Noval), update, data, getp(&c, "ctrl")),
            ("finding", "patch") => call!(client.finding(Value::Noval), patch, data, getp(&c, "ctrl")),
            ("card", "create") => call!(client.card(Value::Noval), create, data, getp(&c, "ctrl")),
            ("card", "update") => call!(client.card(Value::Noval), update, data, getp(&c, "ctrl")),
            ("card", "patch") => call!(client.card(Value::Noval), patch, data, getp(&c, "ctrl")),
            ("ticket", "create") => call!(client.ticket(Value::Noval), create, data, getp(&c, "ctrl")),
            ("ticket", "list") => call!(client.ticket(Value::Noval), list, data, getp(&c, "ctrl")),
            ("ticket", "update") => call!(client.ticket(Value::Noval), update, data, getp(&c, "ctrl")),
            ("parcel", "list") => call!(client.parcel(Value::Noval), list, data, getp(&c, "ctrl")),
            ("parcel", "create") => call!(client.parcel(Value::Noval), create, data, getp(&c, "ctrl")),
            ("parcel", "update") => call!(client.parcel(Value::Noval), update, data, getp(&c, "ctrl")),
            _ => call!(client.planet(Value::Noval), create, data, getp(&c, "ctrl")),
        };
        let res = match getp(&c, "answer") {
            Value::Noval => res,
            want if res.is_err() || want == got => res,
            _ => Err(format!("the answer was {}", vs::stringify(&got, None, false))),
        };
        if let Err(e) = res {
            println!("media-probe: case {}: {}", i, e);
        }
    }
    println!("media-probe: ran {} cases", n);
}
`


// With MEDIA_SEAM, system.fetch prints each request instead of sending it.
const C_PROBE = String.raw`
#include "sdk.h"
#include "api.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static voxgig_value* printer(void* ud, voxgig_value* args) {
  (void)ud;
  voxgig_list* a = voxgig_as_list(args);
  voxgig_value* fetchdef = a->items[1];
  voxgig_value* body = getp(fetchdef, "body");
  char* headers = voxgig_jsonify(getp(fetchdef, "headers"), cmap(1, "indent", v_int(0)));
  printf("MEDIA-REQUEST {\"url\":\"%s\",\"method\":\"%s\",\"headers\":%s,\"bodyHex\":\"",
    voxgig_as_string(a->items[0]), get_str(fetchdef, "method"), headers ? headers : "{}");
  if (voxgig_is_string(body)) {
    const unsigned char* b = (const unsigned char*)voxgig_as_string(body);
    for (size_t i = 0; i < voxgig_string_len(body); i++) printf("%02x", b[i]);
  }
  printf("\"}\n");
  free(headers);
  const char* url = voxgig_as_string(a->items[0]);
  if (6 < strlen(url) && 0 == strcmp(url + strlen(url) - 6, "stream")) {
    return cmap(5, "status", v_num(200), "statusText", v_str("OK"),
      "headers", cmap(1, "content-type", v_str("${EVENTS_TYPE}")), "body", v_str(${EVENTS_SOURCE}),
      "unreadable", v_bool(true));
  }
  return cmap(5, "status", v_num(200), "statusText", v_str("OK"), "headers", v_map(),
    "body", v_str("{}"), "json", json_thunk(cmap(1, "id", v_str("x01"))));
}

static voxgig_value* unhex(const char* h) {
  size_t n = strlen(h) / 2;
  char* b = (char*)malloc(n + 1);
  for (size_t i = 0; i < n; i++) {
    unsigned int x = 0;
    sscanf(h + 2 * i, "%2x", &x);
    b[i] = (char)x;
  }
  voxgig_value* v = voxgig_new_string_n(b, n);
  free(b);
  return v;
}

int main(void) {
  voxgig_list* cases = voxgig_as_list(voxgig_parse_json_file("media-cases.json"));
  const char* base = getenv("MEDIA_BASE");
  size_t n = voxgig_list_len(cases);
  for (size_t i = 0; i < n; i++) {
    voxgig_value* c = voxgig_list_get(cases, i);
    char url[512];
    snprintf(url, sizeof(url), "%s/c%zu", base, i);
    voxgig_value* opts = cmap(1, "base", v_str(url));
    if (getenv("MEDIA_SEAM")) setp(opts, "system", cmap(1, "fetch", vfn(printer, NULL)));
    voxgig_value* headers = getp(c, "headers");
    if (!v_is_noval(headers)) setp(opts, "headers", headers);
    DemoSDK* sdk = demo_sdk_new(opts, NULL);
    voxgig_value* input = voxgig_clone(getp(c, "input"));
    const char* hex = get_str(c, "bodyHex");
    if (hex) setp(input, "$body", unhex(hex));
    const char* text = get_str(c, "bodyText");
    if (text) setp(input, "$body", v_str(text));
    const char* entity = get_str(c, "entity");
    const char* op = get_str(c, "op");
    Entity* e = 0 == strcmp(entity, "cat") ? demo_cat(sdk, NULL) :
      0 == strcmp(entity, "picture") ? demo_picture(sdk, NULL) :
      0 == strcmp(entity, "finding") ? demo_finding(sdk, NULL) :
      0 == strcmp(entity, "card") ? demo_card(sdk, NULL) :
      0 == strcmp(entity, "ticket") ? demo_ticket(sdk, NULL) :
      0 == strcmp(entity, "parcel") ? demo_parcel(sdk, NULL) : demo_planet(sdk, NULL);
    PNError* err = NULL;
    voxgig_value* got = v_undef();
    voxgig_value* ctrl = voxgig_is_map(getp(c, "ctrl")) ? getp(c, "ctrl") : v_map();
    if (0 == strcmp(op, "direct")) {
      bool done = false;
      voxgig_value* res = sdk_direct(sdk, input, &err);
      if (!err && !(get_bool(res, "ok", &done) && done)) printf("media-probe: case %zu: the direct call failed\n", i);
      got = getp(res, "data");
    }
    else if (0 == strcmp(op, "load")) {
      Entity* loaded = e->vt->load(e, input, ctrl, &err);
      if (NULL != loaded) got = getp(loaded->vt->data(loaded, NULL), "$body");
    }
    else if (0 == strcmp(op, "list")) e->vt->list(e, input, ctrl, &err);
    else if (0 == strcmp(op, "create")) e->vt->create(e, input, ctrl, &err);
    else if (0 == strcmp(op, "update")) e->vt->update(e, input, ctrl, &err);
    else if (0 == strcmp(op, "patch")) e->vt->patch(e, input, ctrl, &err);
    else e->vt->remove(e, input, ctrl, &err);
    if (err) printf("media-probe: case %zu: %s\n", i, err->msg);
    else if (!v_is_noval(getp(c, "answer")) && !v_eq(getp(c, "answer"), got)) {
      printf("media-probe: case %zu: the answer was %s\n", i, voxgig_stringify(got, -1));
    }
  }
  printf("media-probe: ran %zu cases\n", n);
  return 0;
}
`


const CPP_PROBE = String.raw`
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <sstream>
#include <stdexcept>

#include "harness.hpp"

using namespace sdk;

static std::string hexOf(const std::string& s) {
  static const char* digits = "0123456789abcdef";
  std::string out;
  for (unsigned char ch : s) {
    out += digits[ch >> 4];
    out += digits[ch & 15];
  }
  return out;
}

static std::string unhex(const std::string& h) {
  std::string out;
  for (size_t i = 0; i + 1 < h.size(); i += 2) out += (char)std::stoi(h.substr(i, 2), nullptr, 16);
  return out;
}

int main() {
  std::ifstream in("media-cases.json");
  std::stringstream text;
  text << in.rdbuf();
  Value cases = vs::parse_json(text.str());
  if (!cases.is_list()) return 1;
  std::string base = std::getenv("MEDIA_BASE") ? std::getenv("MEDIA_BASE") : "";
  vs::Injector fetch = [](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    Value fetchdef = vs::getelem(args, Value(int64_t(1)));
    Value body = getp(fetchdef, "body");
    std::cout << "MEDIA-REQUEST " << vs::jsonify(vmap({
      {"url", vs::getelem(args, Value(int64_t(0)))},
      {"method", getp(fetchdef, "method")},
      {"headers", getp(fetchdef, "headers")},
      {"bodyHex", Value(body.is_string() ? hexOf(body.as_string()) : std::string())},
    }), 0) << std::endl;
    Value out = vmap();
    map_put(out, "status", Value(200));
    map_put(out, "statusText", Value("OK"));
    std::string url = as_str(vs::getelem(args, Value(int64_t(0))));
    if (6 < url.size() && 0 == url.compare(url.size() - 6, 6, "stream")) {
      map_put(out, "headers", vmap({{"content-type", Value("${EVENTS_TYPE}")}}));
      map_put(out, "body", Value(${EVENTS_SOURCE}));
      map_put(out, "unreadable", Value(true));
      return out;
    }
    map_put(out, "headers", vmap());
    map_put(out, "body", Value("{}"));
    map_put(out, "json", json_thunk(vmap({{"id", Value("x01")}})));
    return out;
  };
  size_t i = 0;
  for (const auto& c : *cases.as_list()) {
    Value opts = vmap({
      {"base", Value(base + "/c" + std::to_string(i))},
      {"system", vmap({{"fetch", Value(fetch)}})},
    });
    Value headers = getp(c, "headers");
    if (headers.is_map()) map_put(opts, "headers", headers);
    auto client = std::make_shared<DemoSDK>(opts);
    Value data = vs::clone(getp(c, "input"));
    Value hex = getp(c, "bodyHex");
    if (hex.is_string()) map_put(data, "$body", Value(unhex(hex.as_string())));
    Value txt = getp(c, "bodyText");
    if (txt.is_string()) map_put(data, "$body", txt);
    std::string entity = as_str(getp(c, "entity"));
    std::string op = as_str(getp(c, "op"));
    try {
      SdkEntityPtr ent = "cat" == entity ? SdkEntityPtr(client->cat()) :
        "picture" == entity ? SdkEntityPtr(client->picture()) :
        "finding" == entity ? SdkEntityPtr(client->finding()) :
        "card" == entity ? SdkEntityPtr(client->card()) :
        "ticket" == entity ? SdkEntityPtr(client->ticket()) :
        "parcel" == entity ? SdkEntityPtr(client->parcel()) : SdkEntityPtr(client->planet());
      Value ctrl = getp(c, "ctrl").is_map() ? getp(c, "ctrl") : vmap();
      Value got = Value::undef();
      if ("direct" == op) {
        Value res = client->direct(data);
        Value ok = getp(res, "ok");
        if (!ok.is_bool() || !ok.as_bool()) throw std::runtime_error("the direct call failed");
        got = getp(res, "data");
      }
      else if ("load" == op) got = getp(ent->load(data, ctrl)->data(), "$body");
      else if ("list" == op) ent->list(data, ctrl);
      else if ("create" == op) ent->create(data, ctrl);
      else if ("update" == op) ent->update(data, ctrl);
      else if ("patch" == op) ent->patch(data, ctrl);
      else ent->remove(data, ctrl);
      Value want = getp(c, "answer");
      if (!want.is_undef() && !(want == got)) throw std::runtime_error("the answer was " + vs::jsonify(got, 0));
    }
    catch (const std::exception& e) {
      std::cout << "media-probe: case " << i << ": " << e.what() << std::endl;
    }
    catch (const SdkErrorPtr& e) {
      std::cout << "media-probe: case " << i << ": " << e->what() << std::endl;
    }
    i++;
  }
  std::cout << "media-probe: ran " << i << " cases" << std::endl;
  return 0;
}
`


// zig ships no live transport either, so the base is a placeholder.
const ZIG_PROBE = String.raw`
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;
const vs = sdk.vs;
const Value = sdk.Value;

fn vnull() Value {
    return Value{ .null = {} };
}

fn hexOf(bytes: []const u8) []const u8 {
    const digits = "0123456789abcdef";
    const out = h.A().alloc(u8, bytes.len * 2) catch unreachable;
    for (bytes, 0..) |b, i| {
        out[2 * i] = digits[b >> 4];
        out[2 * i + 1] = digits[b & 15];
    }
    return out;
}

fn unhex(text: []const u8) []const u8 {
    const out = h.A().alloc(u8, text.len / 2) catch unreachable;
    for (out, 0..) |*b, i| b.* = std.fmt.parseInt(u8, text[2 * i .. 2 * i + 2], 16) catch 0;
    return out;
}

fn printer(_: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
    const fetchdef = h.get_elem(arg, h.vnum(1), vnull());
    const body = h.getp(fetchdef, "body");
    const line = h.jsonify_compact(h.jo(&.{
        .{ "url", h.get_elem(arg, h.vnum(0), vnull()) },
        .{ "method", h.getp(fetchdef, "method") },
        .{ "headers", h.getp(fetchdef, "headers") },
        .{ "bodyHex", h.vstr(if (body == .string) hexOf(body.string) else "") },
    }));
    std.debug.print("MEDIA-REQUEST {s}\n", .{line});
    if (std.mem.endsWith(u8, h.scalar_str(h.get_elem(arg, h.vnum(0), vnull())), "stream")) return h.jo(&.{
        .{ "status", h.vnum(200) },
        .{ "statusText", h.vstr("OK") },
        .{ "headers", h.jo(&.{.{ "content-type", h.vstr("${EVENTS_TYPE}") }}) },
        .{ "body", h.vstr(${EVENTS_SOURCE}) },
        .{ "unreadable", h.vbool(true) },
    });
    return h.jo(&.{
        .{ "status", h.vnum(200) },
        .{ "statusText", h.vstr("OK") },
        .{ "headers", h.omap() },
        .{ "json", h.json_thunk(h.jo(&.{.{ "id", h.vstr("x01") }})) },
        .{ "body", h.vstr("{}") },
    });
}
var printer_dummy: u8 = 0;

fn report(i: usize, r: anytype) void {
    switch (r) {
        .ok => {},
        .err => |e| std.debug.print("media-probe: case {d}: {s}\n", .{ i, e.msg }),
    }
}

fn answered(i: usize, c: Value, got: Value) void {
    const want = h.getp(c, "answer");
    if (want == .string and !h.veq(want, got)) {
        std.debug.print("media-probe: case {d}: the answer was {s}\n", .{ i, h.jsonify_compact(got) });
    }
}

test "media probe" {
    const io = std.Io.Threaded.global_single_threaded.io();
    const text = try std.Io.Dir.cwd().readFileAlloc(io, "media-cases.json", h.A(), .unlimited);
    const parsed = try std.json.parseFromSlice(std.json.Value, h.A(), text, .{});
    const cases = try vs.fromStdJson(h.A(), parsed.value);
    for (cases.array.data.items, 0..) |c, i| {
        const base = std.fmt.allocPrint(h.A(), "http://media.test/c{d}", .{i}) catch unreachable;
        const opts = h.jo(&.{
            .{ "base", h.vstr(base) },
            .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(&printer_dummy), printer) }}) },
        });
        const headers = h.getp(c, "headers");
        if (headers == .object) h.setp(opts, "headers", headers);
        const client = sdk.SDK.new(opts).ok;
        const data = h.clone(h.getp(c, "input"));
        const hex = h.getp(c, "bodyHex");
        if (hex == .string) h.setp(data, "$body", h.vstr(unhex(hex.string)));
        const txt = h.getp(c, "bodyText");
        if (txt == .string) h.setp(data, "$body", txt);
        const entity = h.scalar_str(h.getp(c, "entity"));
        const op = h.scalar_str(h.getp(c, "op"));
        const is = std.mem.eql;
        const ctrl = if (h.getp(c, "ctrl") == .object) h.getp(c, "ctrl") else h.omap();
        if (is(u8, entity, "cat") and is(u8, op, "load")) {
            const loaded = client.cat(vnull()).load(data, ctrl);
            report(i, loaded);
            if (loaded == .ok) answered(i, c, h.getp(loaded.ok.asEntity().data(null), "$body"));
        }
        if (is(u8, entity, "cat") and is(u8, op, "list")) report(i, client.cat(vnull()).list(data, ctrl));
        if (is(u8, entity, "cat") and is(u8, op, "create")) report(i, client.cat(vnull()).create(data, ctrl));
        if (is(u8, entity, "cat") and is(u8, op, "update")) report(i, client.cat(vnull()).update(data, ctrl));
        if (is(u8, entity, "cat") and is(u8, op, "remove")) report(i, client.cat(vnull()).remove(data, ctrl));
        if (is(u8, op, "direct")) {
            const res = client.direct(data);
            const okv = h.getp(res, "ok");
            if (okv != .bool or !okv.bool) std.debug.print("media-probe: case {d}: the direct call failed\n", .{i});
            answered(i, c, h.getp(res, "data"));
        }
        if (is(u8, entity, "picture") and is(u8, op, "load")) report(i, client.picture(vnull()).load(data, ctrl));
        if (is(u8, entity, "picture") and is(u8, op, "update")) report(i, client.picture(vnull()).update(data, ctrl));
        if (is(u8, entity, "picture") and is(u8, op, "patch")) report(i, client.picture(vnull()).patch(data, ctrl));
        if (is(u8, entity, "picture") and is(u8, op, "create")) report(i, client.picture(vnull()).create(data, ctrl));
        if (is(u8, entity, "finding") and is(u8, op, "list")) report(i, client.finding(vnull()).list(data, ctrl));
        if (is(u8, entity, "finding") and is(u8, op, "load")) report(i, client.finding(vnull()).load(data, ctrl));
        if (is(u8, entity, "finding") and is(u8, op, "remove")) report(i, client.finding(vnull()).remove(data, ctrl));
        if (is(u8, entity, "finding") and is(u8, op, "create")) report(i, client.finding(vnull()).create(data, ctrl));
        if (is(u8, entity, "finding") and is(u8, op, "update")) report(i, client.finding(vnull()).update(data, ctrl));
        if (is(u8, entity, "finding") and is(u8, op, "patch")) report(i, client.finding(vnull()).patch(data, ctrl));
        if (is(u8, entity, "card") and is(u8, op, "create")) report(i, client.card(vnull()).create(data, ctrl));
        if (is(u8, entity, "card") and is(u8, op, "update")) report(i, client.card(vnull()).update(data, ctrl));
        if (is(u8, entity, "card") and is(u8, op, "patch")) report(i, client.card(vnull()).patch(data, ctrl));
        if (is(u8, entity, "ticket") and is(u8, op, "create")) report(i, client.ticket(vnull()).create(data, ctrl));
        if (is(u8, entity, "ticket") and is(u8, op, "list")) report(i, client.ticket(vnull()).list(data, ctrl));
        if (is(u8, entity, "ticket") and is(u8, op, "update")) report(i, client.ticket(vnull()).update(data, ctrl));
        if (is(u8, entity, "parcel") and is(u8, op, "list")) report(i, client.parcel(vnull()).list(data, ctrl));
        if (is(u8, entity, "parcel") and is(u8, op, "create")) report(i, client.parcel(vnull()).create(data, ctrl));
        if (is(u8, entity, "parcel") and is(u8, op, "update")) report(i, client.parcel(vnull()).update(data, ctrl));
        if (is(u8, entity, "planet")) report(i, client.planet(vnull()).create(data, ctrl));
    }
    std.debug.print("media-probe: ran {d} cases\n", .{cases.array.data.items.len});
}
`


// ocaml ships no live transport either.
const OCAML_PROBE = String.raw`
(* Prints what system.fetch is given for each media case. *)
open Voxgig_struct
open Sdk_types
open Sdk_helpers

let hex_of (s : string) : string =
  String.concat "" (List.init (String.length s) (fun i -> Printf.sprintf "%02x" (Char.code s.[i])))

let unhex (h : string) : string =
  String.init (String.length h / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub h (2 * i) 2)))

let fetch = Func (fun _ args _ _ ->
    let fetchdef = getelem args (Num 1.) in
    let body = match getp fetchdef "body" with Str b -> hex_of b | _ -> "" in
    print_endline ("MEDIA-REQUEST " ^ jsonify ~flags:(jo [("indent", Num 0.)]) (jo [
        ("url", getelem args (Num 0.));
        ("method", getp fetchdef "method");
        ("headers", getp fetchdef "headers");
        ("bodyHex", Str body)]));
    if String.ends_with ~suffix:"stream" (vstring (getelem args (Num 0.))) then
      jo [("status", Num 200.); ("statusText", Str "OK");
          ("headers", jo [("content-type", Str "${EVENTS_TYPE}")]);
          ("body", Str ${EVENTS_SOURCE}); ("unreadable", Bool true)]
    else
      jo [("status", Num 200.); ("statusText", Str "OK"); ("headers", empty_map ());
          ("body", Str "{}"); ("json", json_thunk (jo [("id", Str "x01")]))])

let answered (i : int) (c : value) (got : value) : unit =
  match getp c "answer", got with
  | Str want, Str text when want = text -> ()
  | Str _, _ -> Printf.printf "media-probe: case %d: the answer was %s\n" i (stringify got)
  | _ -> ()

let run (ent : entity_obj) (op : value) (input : value) (ctrl : value) : unit =
  match op with
  | Str "load" -> ignore (ent.e_load input ctrl)
  | Str "list" -> ignore (ent.e_list input ctrl)
  | Str "create" -> ignore (ent.e_create input ctrl)
  | Str "update" -> ignore (ent.e_update input ctrl)
  | Str "patch" -> ignore (ent.e_patch input ctrl)
  | _ -> ignore (ent.e_remove input ctrl)

let () =
  let ic = open_in_bin "media-cases.json" in
  let text = really_input_string ic (in_channel_length ic) in
  close_in ic;
  let cases = match Sdk_json.json_read text with List r -> !r | _ -> [] in
  let base = try Sys.getenv "MEDIA_BASE" with Not_found -> "" in
  List.iteri (fun i c ->
      let opts = jo [("base", Str (base ^ "/c" ^ string_of_int i));
                     ("system", jo [("fetch", fetch)])] in
      (match getp c "headers" with Map _ as h -> setp opts "headers" h | _ -> ());
      let client = Sdk_client.make opts in
      let input = clone (getp c "input") in
      (match getp c "bodyHex" with Str h -> setp input "$body" (Str (unhex h)) | _ -> ());
      (match getp c "bodyText" with Str t -> setp input "$body" (Str t) | _ -> ());
      let ent = match getp c "entity" with
        | Str "cat" -> Sdk_client.cat client Noval
        | Str "picture" -> Sdk_client.picture client Noval
        | Str "finding" -> Sdk_client.finding client Noval
        | Str "card" -> Sdk_client.card client Noval
        | Str "ticket" -> Sdk_client.ticket client Noval
        | Str "parcel" -> Sdk_client.parcel client Noval
        | _ -> Sdk_client.planet client Noval in
      let ctrl = match getp c "ctrl" with Map _ as m -> m | _ -> empty_map () in
      try match getp c "op" with
        | Str "direct" ->
          let res = Sdk_client.direct client input in
          if getp res "ok" <> Bool true then failwith "the direct call failed";
          answered i c (getp res "data")
        | op ->
          run ent op input ctrl;
          answered i c (getp (ent.e_data_get ()) "$body")
      with e -> Printf.printf "media-probe: case %d: %s\n" i (Printexc.to_string e))
    cases;
  Printf.printf "media-probe: ran %d cases\n" (List.length cases)
`


const MEDIA_PROBES: Record<string, string> = {
  node: NODE_PROBE,
  ocaml: OCAML_PROBE,
  zig: ZIG_PROBE,
  cpp: CPP_PROBE,
  c: C_PROBE,
  rust: RUST_PROBE,
  clojure: CLOJURE_PROBE,
  elixir: ELIXIR_PROBE,
  swift: SWIFT_PROBE,
  csharp: CSHARP_PROBE,
  scala: SCALA_PROBE,
  kotlin: KOTLIN_PROBE,
  java: JAVA_PROBE,
  go: GO_PROBE,
  py: PY_PROBE,
  rb: RB_PROBE,
  php: PHP_PROBE,
  perl: PERL_PROBE,
  lua: LUA_PROBE,
}


export {
  MEDIA_CASES,
  MEDIA_MODEL,
  MEDIA_PROBES,
  MEDIA_RAN,
  MEDIA_SERVER,
  UNSENT_CASES,
  mediaFailures,
  mediaRaises,
  mediaPrinted,
  mediaRaised,
  mediaRecord,
  printedLines,
}

export type { MediaCase, MediaRecord }
