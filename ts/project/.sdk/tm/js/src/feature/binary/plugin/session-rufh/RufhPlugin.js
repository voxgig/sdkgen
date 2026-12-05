const { headerInteger, headerValue } = require('../../../../utility/MediaUtility')


// "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-15
// (interop version 10): appends carry Upload-Offset and Upload-Complete, the
// last one true, and a server's Upload-Limit max-append-size bounds each.
const REVISION = 'draft-ietf-httpbis-resumable-upload-15'

const INTEROP_VERSION = '10'

const APPEND_TYPE = 'application/partial-upload'


// Digits only; null when the value does not fit a safe integer.
function offsetOf(headers) {
  return headerInteger(headers, 'upload-offset')
}


function sizeOf(headers) {
  return headerInteger(headers, 'upload-length')
}


// Upload-Complete is a structured boolean; anything else says nothing.
function completeOf(headers) {
  const text = headerValue(headers, 'upload-complete').trim()
  return '?1' === text ? true : '?0' === text ? false : undefined
}


// Upload-Limit is a structured dictionary; only max-append-size bounds an append.
function limitOf(headers) {
  for (const item of String(headers?.['upload-limit'] ?? '').split(',')) {
    const m = /^\s*max-append-size\s*=\s*(\d+)\s*$/.exec(item)
    if (null != m && Number.isSafeInteger(Number(m[1])) && 0 < Number(m[1])) {
      return Number(m[1])
    }
  }
  return undefined
}


const binarySessionRufh = {
  name: 'session-rufh',
  dialect: 'ietf',
  revision: REVISION,
  offsetHeaders: () => ({ 'upload-draft-interop-version': INTEROP_VERSION }),
  appendHeaders: (offset, _length, last) => ({
    'upload-draft-interop-version': INTEROP_VERSION,
    'upload-offset': String(offset),
    'upload-complete': last ? '?1' : '?0',
    'content-type': APPEND_TYPE,
  }),
  offsetOf,
  sizeOf,
  limitOf,
  completeOf,
}


module.exports = {
  binarySessionRufh,
}