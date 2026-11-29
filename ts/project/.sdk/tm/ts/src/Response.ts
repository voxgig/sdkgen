
import { getprop } from './utility/StructUtility'


class Response {
  status: number
  statusText: string
  headers: any
  json: Function
  // The body as the transport read it, once; undefined where it offers no text.
  text: () => Promise<string | undefined>
  err?: Error
  body?: any

  constructor(resmap: Record<string, any>) {
    this.status = getprop(resmap, 'status', -1)
    this.statusText = getprop(resmap, 'statusText', '')
    this.headers = getprop(resmap, 'headers')
    this.text = readText(resmap)
    this.json = readJson(resmap, this.text)
    this.body = getprop(resmap, 'body')
    this.err = getprop(resmap, 'err')
  }
}


function readText(resmap: Record<string, any>): () => Promise<string | undefined> {
  let read: Promise<string | undefined> | undefined
  return 'function' === typeof resmap.text ?
    () => read = read ?? Promise.resolve(resmap.text()) :
    async () => undefined
}


// Parsed from the text, so the body is read once. An empty body, such as the
// one an accepted delete answers with, is no body: parsing it as JSON would
// throw after the call has succeeded.
function readJson(resmap: Record<string, any>, readtext: () => Promise<string | undefined>): Function {
  if ('function' === typeof resmap.text) {
    return async () => {
      const text = String(await readtext())
      if ('' === text.trim()) {
        return undefined
      }
      try {
        return JSON.parse(text)
      }
      catch (err: any) {
        err.text = text
        throw err
      }
    }
  }
  return resmap.json ? resmap.json.bind(resmap) : async () => undefined
}


export {
  Response,
}
