const { headerValue } = require('../../../../utility/MediaUtility')


// Google's resumable upload: ranges put to the URL that opening one answers. Its
// status says whether the file is there, and a header how much of it is until then.
const REVISION = 'google resumable upload'

const PARTIAL = 308

// Each append but the last is a multiple of this.
const GRAIN = 262144

const RANGE = /^\s*bytes=0-(\d+)\s*$/i


// How many bytes are held: none where the answer names no range.
function offsetOf(headers) {
  const range = headerValue(headers, 'range')
  const held = '' === range ? 0 : Number(RANGE.exec(range)?.[1] ?? NaN) + 1
  return Number.isSafeInteger(held) ? held : null
}


// A page's fetch hides a 308, which it takes for a redirect.
function barred() {
  const scope = globalThis
  return undefined === scope.document && undefined === scope.importScripts ? undefined :
    'runs on a server: a browser hides the answer (308) that says how far the upload has got'
}


const binarySessionGoogle = {
  name: 'session-google',
  dialect: 'google',
  revision: REVISION,
  link: {
    signals: true,
    grain: GRAIN,
    sized: true,
    partial: [PARTIAL],
    barred,
    offset: (size) => ({
      method: 'PUT',
      headers: { 'content-length': '0', 'content-range': 'bytes */' + size },
    }),
    append: (offset, length, size) => ({
      method: 'PUT',
      headers: {
        'content-range': 'bytes ' + (0 === length ? '*' : offset + '-' + (offset + length - 1)) +
          '/' + size,
      },
    }),
    abandon: () => ({ method: 'DELETE', headers: { 'content-length': '0' } }),
    told: ({ phase, status, headers, size }) =>
      PARTIAL === status ? { offset: offsetOf(headers), complete: false } :
        200 === status || 201 === status ?
          { offset: 'offset' === phase ? size : undefined, complete: true } : {},
    far: {
      asked: (method, headers) => {
        const range = headerValue(headers, 'content-range')
        const from = parseInt(range.slice(6))
        return 'DELETE' === method ? { phase: 'abandon' } :
          Number.isNaN(from) && !range.endsWith('/0') ? { phase: 'offset' } :
            { phase: 'append', offset: from || 0 }
      },
      answer: ({ phase, offset, complete, record }) =>
        'abandon' === phase ? { status: 499 } :
          complete ? { status: 200, json: record } :
            { status: PARTIAL, headers: 0 === offset ? {} : { range: 'bytes=0-' + (offset - 1) } },
    },
  },
}


module.exports = {
  binarySessionGoogle,
}
