const {
  BinarySource, BinarySourceBase, BodyPlan, bodyItems, isBlob, isBytes, itemText, toBytes,
} = require('../BinaryUtility')
const { isStream } = require('../MediaUtility')

/** @typedef {InstanceType<typeof import('../../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../BinaryUtility').BinarySourceBase>} Source */
/** @typedef {InstanceType<typeof import('../BinaryUtility').BodyPlan>} Plan */
/** @typedef {{ name: string, filename?: string, type?: string, content: Uint8Array | Blob | Source }} Part */


const MULTIPART_MEDIA = 'multipart/form-data'

const OCTET_MEDIA = 'application/octet-stream'

const CRLF = '\r\n'


/**
 * @param {Context} _ctx
 * @returns {string}
 */
function multipartBoundary(_ctx) {
  const bytes = new Uint8Array(16)
  globalThis.crypto.getRandomValues(bytes)
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('')
}


// Inside a quoted header parameter nothing may end the quote or the line.
/**
 * @param {string} text
 * @returns {string}
 */
function quoted(text) {
  return text.replace(/[\\"\r\n]/g, (c) =>
    '\\' === c ? '%5C' : '"' === c ? '%22' : '\r' === c ? '%0D' : '%0A')
}


// A local path never leaves: only its last segment, and nothing for an empty one.
/**
 * @param {any} name
 * @returns {string | undefined}
 */
function baseName(name) {
  if ('string' !== typeof name) {
    return undefined
  }
  const base = name.split(/[\\/]/).pop() || ''
  return '' === base ? undefined : base
}


/**
 * @param {Context} ctx
 * @param {string} name
 * @param {any} field
 * @param {any} value
 * @returns {Part | Error}
 */
function filePart(ctx, name, field, value) {
  let content = value
  let filename = undefined
  let type = undefined

  if (value instanceof BinarySourceBase) {
    content = value instanceof BinarySource ? value.data : value
    filename = baseName(value.name)
    type = value.type
  }
  else if (isBlob(value)) {
    filename = baseName(value.name)
    type = value.type || undefined
  }

  if (isStream(content)) {
    return ctx.error('binary_feature_inactive', 'The multipart field "' + name +
      '" holds a stream, which needs the binary feature: pass bytes, a Blob or a source.')
  }

  return {
    name,
    filename,
    type: type ?? field.media ?? OCTET_MEDIA,
    content: isBlob(content) || content instanceof BinarySourceBase ? content :
      isBytes(content) ? toBytes(content) :
      toBytes(itemText(content)),
  }
}


/**
 * @param {string} name
 * @param {any} field
 * @param {any} value
 * @returns {Part}
 */
function textPart(name, field, value) {
  return {
    name,
    type: field.media,
    content: isBytes(value) ? toBytes(value) : toBytes(itemText(value)),
  }
}


/**
 * @param {Context} ctx
 * @param {any} data
 * @param {Record<string, any>} lifted
 * @returns {{ type: string, body: Uint8Array | Blob | Plan } | Error}
 */
function encodeMultipart(ctx, data, lifted) {
  const body = ctx.point?.body
  const boundary = ctx.utility.multipartBoundary(ctx)
  /** @type {(Uint8Array | Blob | Source)[]} */
  const chunks = []

  for (const item of bodyItems(body, data, lifted)) {
    const part = item.binary ? filePart(ctx, item.name, item.field, item.value) :
      textPart(item.name, item.field, item.value)
    if (part instanceof Error) {
      return part
    }

    if ('string' === typeof part.type && /[\r\n]/.test(part.type)) {
      return ctx.error('binary_source_refused', 'The media type of the multipart field "' +
        item.name + '" contains a line break.')
    }

    chunks.push(toBytes('--' + boundary + CRLF +
      'Content-Disposition: form-data; name="' + quoted(part.name) + '"' +
      (null == part.filename ? '' : '; filename="' + quoted(part.filename) + '"') + CRLF +
      (null == part.type ? '' : 'Content-Type: ' + part.type + CRLF) + CRLF))
    chunks.push(part.content)
    chunks.push(toBytes(CRLF))
  }

  chunks.push(toBytes('--' + boundary + '--' + CRLF))

  const declared = 'string' === typeof body?.media ? body.media.split(';')[0].trim() : ''
  const type = ('' === declared ? MULTIPART_MEDIA : declared) + '; boundary=' + boundary

  if (chunks.some((chunk) => chunk instanceof BinarySourceBase)) {
    return { type, body: new BodyPlan(chunks.map((chunk) =>
      isBlob(chunk) ? new BinarySource(/** @type {Blob} */ (chunk)) :
        /** @type {Uint8Array | Source} */ (chunk)), type) }
  }

  if (chunks.some(isBlob)) {
    return { type, body: new Blob(/** @type {BlobPart[]} */ (chunks), { type }) }
  }

  const out = new Uint8Array(chunks.reduce((n, c) => n + /** @type {Uint8Array} */ (c).byteLength, 0))
  let at = 0
  for (const chunk of /** @type {Uint8Array[]} */ (chunks)) {
    out.set(chunk, at)
    at += chunk.byteLength
  }
  return { type, body: out }
}


module.exports = {
  baseName,
  encodeMultipart,
  multipartBoundary,
  quoted,
}
