
const { getprop } = require('./utility/StructUtility')
const { isStream, jsonText } = require('./utility/MediaUtility')


class Response {
  constructor(resmap) {
    this.status = getprop(resmap, 'status', -1)
    this.statusText = getprop(resmap, 'statusText', '')
    this.headers = getprop(resmap, 'headers')
    this.text = readText(resmap)
    // Undefined where the answer offers neither text nor json.
    this.json = readJson(resmap, this.text)
    // Null where the answer names no content, undefined where it names no body.
    this.body = resmap.body
    // A reader of the body, its headers readable before the first byte.
    this.stream = getprop(resmap, 'stream') ?? (isStream(this.body) ? this.body : undefined)
    this.err = getprop(resmap, 'err')
  }
}


// The body as the transport read it, once; undefined where it offers no text.
// The first caller may read it itself, to a bound of its own.
function readText(resmap) {
  let read
  return 'function' === typeof resmap.text ?
    (reader) => read = read || Promise.resolve(null == reader ? resmap.text() : reader(resmap)) :
    async () => undefined
}


// Parsed from the text, so the body is read once. An empty body, such as the
// one an accepted delete answers with, is no body: parsing it as JSON would
// throw after the call has succeeded.
function readJson(resmap, readtext) {
  if ('function' === typeof resmap.text) {
    return async () => {
      const text = String(await readtext())
      if ('' === text.trim()) {
        return undefined
      }
      try {
        return JSON.parse(jsonText(text))
      }
      catch (err) {
        err.text = text
        throw err
      }
    }
  }
  return resmap.json ? resmap.json.bind(resmap) : undefined
}


module.exports = {
  Response,
}
