
import { getprop } from './utility/StructUtility'
import { isStream, jsonText } from './utility/MediaUtility'


type TextReader = (res: any) => Promise<string>


class Response {
  status: number
  statusText: string
  headers: any
  // Undefined where the answer offers neither text nor json.
  json?: Function
  // The body as the transport read it, once; undefined where it offers no
  // text. The first caller may read it itself, to a bound of its own.
  text: (reader?: TextReader) => Promise<string | undefined>
  err?: Error
  body?: any
  // A reader of the body, its headers readable before the first byte.
  stream?: any

  constructor(resmap: Record<string, any>) {
    this.status = getprop(resmap, 'status', -1)
    this.statusText = getprop(resmap, 'statusText', '')
    this.headers = getprop(resmap, 'headers')
    this.text = readText(resmap)
    this.json = readJson(resmap, this.text)
    // Null where the answer names no content, undefined where it names no body.
    this.body = resmap.body
    this.stream = getprop(resmap, 'stream') ?? (isStream(this.body) ? this.body : undefined)
    this.err = getprop(resmap, 'err')
  }
}


function readText(resmap: Record<string, any>): (reader?: TextReader) => Promise<string | undefined> {
  let read: Promise<string | undefined> | undefined
  return 'function' === typeof resmap.text ?
    (reader) => read = read ?? Promise.resolve(null == reader ? resmap.text() : reader(resmap)) :
    async () => undefined
}


// Parsed from the text, so the body is read once. An empty body, such as the
// one an accepted delete answers with, is no body: parsing it as JSON would
// throw after the call has succeeded.
function readJson(resmap: Record<string, any>,
  readtext: () => Promise<string | undefined>): Function | undefined {
  if ('function' === typeof resmap.text) {
    return async () => {
      const text = String(await readtext())
      if ('' === text.trim()) {
        return undefined
      }
      try {
        return JSON.parse(jsonText(text))
      }
      catch (err: any) {
        err.text = text
        throw err
      }
    }
  }
  return resmap.json ? resmap.json.bind(resmap) : undefined
}


export {
  Response,
}
