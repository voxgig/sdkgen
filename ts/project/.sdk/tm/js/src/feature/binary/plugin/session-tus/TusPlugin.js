const { headerInteger } = require('../../../../utility/MediaUtility')


// tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
// request, appends with Upload-Offset, and reads the offset back from the
// answer. No extension is asked for.
const TUS_VERSION = '1.0.0'

const APPEND_TYPE = 'application/offset+octet-stream'


// Digits only; null when the value does not fit a safe integer.
function offsetOf(headers) {
  return headerInteger(headers, 'upload-offset')
}


function sizeOf(headers) {
  return headerInteger(headers, 'upload-length')
}


const offsetHeaders = () => ({ 'tus-resumable': TUS_VERSION })


const appendHeaders = (offset, _length, _last) => ({
  'tus-resumable': TUS_VERSION,
  'upload-offset': String(offset),
  'content-type': APPEND_TYPE,
})


const binarySessionTus = {
  name: 'session-tus',
  dialect: 'tus',
  revision: 'tus 1.0.0',
  offsetHeaders,
  appendHeaders,
  offsetOf,
  sizeOf,
  link: {
    signals: false,
    offset: () => ({ method: 'HEAD', headers: offsetHeaders() }),
    append: (offset, length, _size, last) =>
      ({ method: 'PATCH', headers: appendHeaders(offset, length, last) }),
    abandon: () => ({ method: 'DELETE', headers: offsetHeaders() }),
    told: ({ headers }) => ({ offset: offsetOf(headers), size: sizeOf(headers) }),
    far: {
      asked: (method, headers) =>
        'PATCH' === method ? { phase: 'append', offset: offsetOf(headers) } :
          { phase: 'HEAD' === method ? 'offset' : 'abandon' },
      answer: ({ phase, offset, size }) => ({
        status: 'offset' === phase ? 200 : 204,
        headers: {
          ...offsetHeaders(),
          ...('abandon' === phase ? {} : { 'upload-offset': String(offset) }),
          ...('offset' !== phase || null == size ? {} : { 'upload-length': String(size) }),
        },
      }),
    },
  },
}


module.exports = {
  binarySessionTus,
}