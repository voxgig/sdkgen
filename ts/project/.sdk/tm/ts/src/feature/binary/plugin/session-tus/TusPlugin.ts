// tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
// request, appends with Upload-Offset, and reads the offset back from the
// answer. No extension is asked for.
const TUS_VERSION = '1.0.0'

const APPEND_TYPE = 'application/offset+octet-stream'


function offsetOf(headers: Record<string, string>): number | undefined {
  const value = String(headers?.['upload-offset'] ?? '').trim()
  return /^\d{1,15}$/.test(value) ? Number(value) : undefined
}


function sizeOf(headers: Record<string, string>): number | undefined {
  const value = String(headers?.['upload-length'] ?? '').trim()
  return /^\d{1,15}$/.test(value) ? Number(value) : undefined
}


const binarySessionTus = {
  name: 'session-tus',
  dialect: 'tus',
  revision: 'tus 1.0.0',
  offsetHeaders: () => ({ 'tus-resumable': TUS_VERSION }),
  appendHeaders: (offset: number, _length: number, _last: boolean) => ({
    'tus-resumable': TUS_VERSION,
    'upload-offset': String(offset),
    'content-type': APPEND_TYPE,
  }),
  offsetOf,
  sizeOf,
}


export {
  binarySessionTus,
}
