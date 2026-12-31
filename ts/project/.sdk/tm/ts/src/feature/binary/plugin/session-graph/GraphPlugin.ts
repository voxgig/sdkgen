// Microsoft Graph's upload session: ranges put to the URL that
// createUploadSession answers, which says in JSON what it still expects.
const REVISION = 'microsoft graph 1.0'

// Each append but the last is a multiple of this, and each is under 60 MiB.
const GRAIN = 327680
const MOST = 191 * GRAIN

const RANGE = /^\s*(\d+)\s*-\s*\d*\s*$/


// The lowest start of the ranges a session expects: its list need not name
// each of them. Null where the answer holds no list that can be read.
function offsetOf(record: any, size: number): number | null {
  const ranges = record?.nextExpectedRanges
  if (!Array.isArray(ranges)) {
    return null
  }
  const starts = ranges.map((range) => Number(RANGE.exec(String(range))?.[1] ?? NaN))
  return !starts.every(Number.isSafeInteger) ? null :
    0 === starts.length ? size : Math.min(...starts)
}


const binarySessionGraph = {
  name: 'session-graph',
  dialect: 'graph',
  revision: REVISION,
  link: {
    signals: true,
    grain: GRAIN,
    most: MOST,
    empty: false,
    sized: true,
    bodied: true,
    offset: () => ({ method: 'GET', headers: {} }),
    append: (offset: number, length: number, size: number) => ({
      method: 'PUT',
      headers: { 'content-range': 'bytes ' + offset + '-' + (offset + length - 1) + '/' + size },
    }),
    abandon: () => ({ method: 'DELETE', headers: {} }),
    // An offset read never completes an upload: the URL is gone once one is.
    told: ({ phase, status, record, size }: any) =>
      'append' === phase && (200 === status || 201 === status) ? { complete: true } :
        200 <= status && status < 300 ? {
          offset: offsetOf(record, size), complete: false, expires: record?.expirationDateTime,
        } : {},
  },
}


export {
  binarySessionGraph,
}
