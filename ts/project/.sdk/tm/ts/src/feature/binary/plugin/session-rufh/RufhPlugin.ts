import { headerInteger, headerValue } from '../../../../utility/MediaUtility'


// "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16
// (interop version 11): appends carry Upload-Offset and Upload-Complete, the
// last one true, and a server's Upload-Limit max-append-size bounds each.
const REVISION = 'draft-ietf-httpbis-resumable-upload-16'

const INTEROP_VERSION = '11'

const APPEND_TYPE = 'application/partial-upload'


// A header's value without the parameters a structured field may carry.
function bareItem(headers: Record<string, string>, name: string): string {
  return headerValue(headers, name).split(';')[0].trim()
}


// Digits only; null when the value does not fit a safe integer.
function integerOf(headers: Record<string, string>, name: string): number | null | undefined {
  return headerInteger({ [name]: bareItem(headers, name) }, name)
}


// Upload-Complete is a structured boolean; anything else says nothing.
function completeOf(headers: Record<string, string>): boolean | undefined {
  const text = bareItem(headers, 'upload-complete')
  return '?1' === text ? true : '?0' === text ? false : undefined
}


// Upload-Limit is a structured dictionary; only max-append-size bounds an append.
function limitOf(headers: Record<string, string>): number | undefined {
  for (const item of String(headers?.['upload-limit'] ?? '').split(',')) {
    const m = /^\s*max-append-size\s*=\s*(\d+)\s*(?:;.*)?$/.exec(item)
    if (null != m && Number.isSafeInteger(Number(m[1])) && 0 < Number(m[1])) {
      return Number(m[1])
    }
  }
  return undefined
}


const offsetOf = (headers: Record<string, string>) => integerOf(headers, 'upload-offset')

const sizeOf = (headers: Record<string, string>) => integerOf(headers, 'upload-length')

const offsetHeaders = () => ({ 'upload-draft-interop-version': INTEROP_VERSION })


const appendHeaders = (offset: number, _length: number, last: boolean) => ({
  'upload-draft-interop-version': INTEROP_VERSION,
  'upload-offset': String(offset),
  'upload-complete': last ? '?1' : '?0',
  'content-type': APPEND_TYPE,
})


const binarySessionRufh = {
  name: 'session-rufh',
  dialect: 'ietf',
  revision: REVISION,
  offsetHeaders,
  appendHeaders,
  offsetOf,
  sizeOf,
  limitOf,
  completeOf,
  link: {
    signals: true,
    offset: () => ({ method: 'HEAD', headers: offsetHeaders() }),
    append: (offset: number, length: number, _size: number, last: boolean) =>
      ({ method: 'PATCH', headers: appendHeaders(offset, length, last) }),
    abandon: () => ({ method: 'DELETE', headers: offsetHeaders() }),
    told: ({ headers }: any) => ({
      offset: offsetOf(headers), size: sizeOf(headers), limit: limitOf(headers),
      complete: completeOf(headers),
    }),
    far: {
      asked: (method: string, headers: Record<string, string>) =>
        'PATCH' === method ? { phase: 'append', offset: offsetOf(headers) } :
          { phase: 'HEAD' === method ? 'offset' : 'abandon' },
      answer: ({ phase, offset, size, complete }: any) => ({
        status: 'append' === phase && complete ? 200 : 204,
        headers: {
          ...offsetHeaders(),
          ...('abandon' === phase ? {} : {
            'upload-offset': String(offset), 'upload-complete': complete ? '?1' : '?0',
          }),
          ...('offset' !== phase || null == size ? {} : { 'upload-length': String(size) }),
        },
      }),
    },
  },
}


export {
  binarySessionRufh,
}
