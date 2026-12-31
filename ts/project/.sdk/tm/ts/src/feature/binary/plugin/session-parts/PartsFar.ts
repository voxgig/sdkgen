import { paramValue } from '../../../../utility/ParamUtility'
import { HEADER, HEARD, PARTS } from '../../BinarySession'


// How large the parts are of an upload whose create says nothing of it.
const PART_SIZE = 8388608


type Respond = (status: number, data?: any, res?: any) => any

type Sent = { data: Uint8Array, etag: string }

// What the way says of its call, with what the mock has of the upload. A part has no
// bytes while only its link has been asked for.
type Upload = {
  entity: string
  index: number
  count: number
  at: string
  record: any
  session: any
  parts: { record: any, data?: Uint8Array }[]
}


function uploadKey(entity: string, key: any): string {
  return JSON.stringify([entity, String(key)])
}


// None where the upload has ended, or its record is gone.
function uploadOf(mock: any, ctx: any): Upload | undefined {
  const { of } = ctx.ctrl[HEARD]
  const { session, id } = ctx.config.entity[of.entity]
  const at = uploadKey(of.entity, of.key)
  const record = Object.values<any>(mock._options.entity[of.entity] ?? {})
    .find((one) => String(of.key) === String(one[id?.field ?? 'id']))
  if (!mock._uploads.has(at)) {
    mock._uploads.set(at, [])
  }
  const parts = mock._uploads.get(at)
  return null == record || null == parts ? undefined : { ...of, at, record, session, parts }
}


function there({ parts, count }: Upload): any[] {
  return parts.slice(0, count).filter((part) => null != part?.data)
}


// The paths that an operation, or an entry of a list, takes its values from.
function pathsIn(texts: any): string[] {
  return ('string' === typeof texts ? [texts] : Object.values<string>(texts ?? {}))
    .filter((path) => !path.includes('{'))
}


// Puts a value at each of these paths where the record has none, as the API would.
function fill(ctx: any, record: any, paths: string[], value?: number): void {
  const { getpath, setpath } = ctx.utility.struct
  for (const path of paths.filter((one) => !one.startsWith(HEADER))) {
    if (null == getpath(record, path)) {
      setpath(record, path, value ?? record.id + '-' + path)
    }
  }
}


// The record of another entity that an upload's own names, else the first there is.
function beside(mock: any, entity: string, record: any): any {
  const all = mock._options.entity[entity] ?? {}
  return all[record[entity + '_id']] ?? all[Object.keys(all).sort()[0]!]
}


// Answers a call of the way's. Any other is the mock's to answer.
function answer(mock: any, ctx: any, fetchdef: any, respond: Respond): any {
  const { role } = ctx.ctrl?.[HEARD]?.of ?? {}
  if (null == role) {
    return ended(mock, ctx)
  }
  const upload = uploadOf(mock, ctx)
  return null == upload ? respond(404, undefined, { statusText: 'Not found' }) :
    'part' === role ? part(mock, ctx, upload, fetchdef, respond) :
      'complete' === role ? complete(mock, ctx, upload, respond) :
        'held' === role ? respond(200, there(upload).map(({ record }) => record)) : undefined
}


// The call with which the model gives an upload up is the caller's own.
function ended(mock: any, ctx: any): void {
  const { op, point, config } = ctx
  const { session, id } = config.entity[op.entity] ?? {}
  const { abort } = session ?? {}
  if (op.name === abort?.op && point?.select?.$action === abort.action && null == abort.entity) {
    mock._uploads.set(uploadKey(op.entity, paramValue(ctx, point, id?.name ?? 'id')), null)
  }
}


// An upload begins with its record, which has what its operations take from it.
function opened(mock: any, ctx: any, record: any): void {
  const { op, point, config } = ctx
  const { session, id } = config.entity[op.entity] ?? {}
  if (PARTS !== session?.dialect || null != point?.select?.$action) {
    return
  }
  const { part, complete, abort, held, size } = session
  mock._uploads.delete(uploadKey(op.entity, record[id?.field ?? 'id']))
  fill(ctx, record, [part, complete, abort, held].flatMap((one) => pathsIn(one?.fields)))
  fill(ctx, record, 'string' === typeof size?.part ? [size.part] : [],
    Math.min(size?.max ?? PART_SIZE, PART_SIZE))
}


async function part(mock: any, ctx: any, upload: Upload, fetchdef: any, respond: Respond): Promise<any> {
  const { record, session: { part: { entity, bytes, first = 1 }, complete }, parts, index } = upload
  const number = first + index
  const told = null == (complete ?? entity) ? ctx.utility.struct.clone(record) :
    { id: record.id + '-' + number }
  fill(ctx, told, pathsIn(complete?.item))
  parts[index] = { record: { number, ...told } }
  const headers = 'link' === bytes.kind ? await mock._linked(ctx, told) :
    await keep(mock, upload, await mock._tagged(await mock._fileSent(fetchdef, bytes.field)))
  return respond(200, told, { headers })
}


// Takes the bytes of a part at its link. Undefined where they are of no part.
async function takes(mock: any, ctx: any, sent: Sent): Promise<Record<string, string> | undefined> {
  if (null == ctx.ctrl?.[HEARD]?.of) {
    return undefined
  }
  const upload = uploadOf(mock, ctx)
  return null == upload ? {} : keep(mock, upload, sent)
}


// The last part ends an upload that no operation completes.
async function keep(mock: any, upload: Upload, { data, etag }: Sent): Promise<Record<string, string>> {
  const { at, session: { complete }, parts, index, count } = upload
  const headers = Object.fromEntries(pathsIn(complete?.item).filter((path) => path.startsWith(HEADER))
    .map((path) => [path.slice(HEADER.length).toLowerCase(), etag]))
  parts[index] = { data, record: { ...parts[index]?.record, ...headers } }
  if (null == complete && index + 1 === count && count === there(upload).length) {
    await join(mock, upload)
    mock._uploads.delete(at)
  }
  return headers
}


async function complete(mock: any, ctx: any, upload: Upload, respond: Respond): Promise<any> {
  const { at, record, session: { complete: { entity } }, count } = upload
  const has = there(upload).length
  const made = null == entity ? record : beside(mock, entity, record)
  if (has < count || null == made) {
    return respond(400, undefined, { statusText: has < count ?
      'The upload has ' + has + ' of its ' + count + ' parts' :
      'The mock has no ' + entity + ' for the upload to go to' })
  }
  await join(mock, upload)
  mock._uploads.set(at, null)
  return respond(200, ctx.utility.struct.clone(made))
}


async function join(mock: any, upload: Upload): Promise<void> {
  const { entity, record, session: { slot } } = upload
  const to = slot?.entity ?? entity
  const made = to === entity ? record : beside(mock, to, record)
  if (null != slot && null != made) {
    const file = new Blob(there(upload).map(({ data }) => data))
    mock._bytes.set(mock._slotKey(to, made.id, slot.action ?? ''), await mock._tagged({
      data: new Uint8Array(await file.arrayBuffer()), type: 'application/octet-stream', untyped: true,
    }))
  }
}


// The API where a file goes in parts, as the mock of test mode stands for it.
const far = { answer, opened, takes }


export {
  far,
}
