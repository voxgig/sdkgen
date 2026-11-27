// "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-15
// (interop version 10): appends carry Upload-Offset and Upload-Complete, the
// last one true, and a server's Upload-Limit max-append-size bounds each.
const REVISION = 'draft-ietf-httpbis-resumable-upload-15'

const INTEROP_VERSION = '10'

const APPEND_TYPE = 'application/partial-upload'


function integer(value: any): number | undefined {
  const text = String(value ?? '').trim()
  return /^\d{1,15}$/.test(text) ? Number(text) : undefined
}


function offsetOf(headers: Record<string, string>): number | undefined {
  return integer(headers?.['upload-offset'])
}


function sizeOf(headers: Record<string, string>): number | undefined {
  return integer(headers?.['upload-length'])
}


// Upload-Limit is a structured dictionary; only max-append-size bounds an append.
function limitOf(headers: Record<string, string>): number | undefined {
  for (const item of String(headers?.['upload-limit'] ?? '').split(',')) {
    const m = /^\s*max-append-size\s*=\s*(\d{1,15})\s*$/.exec(item)
    if (null != m && 0 < Number(m[1])) {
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
  appendHeaders: (offset: number, _length: number, last: boolean) => ({
    'upload-draft-interop-version': INTEROP_VERSION,
    'upload-offset': String(offset),
    'upload-complete': last ? '?1' : '?0',
    'content-type': APPEND_TYPE,
  }),
  offsetOf,
  sizeOf,
  limitOf,
}


export {
  binarySessionRufh,
}
