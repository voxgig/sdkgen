
import { Context, Result } from '../types'


function resultHeaders(ctx: Context): Result | undefined {
  const response = ctx.response
  const result = ctx.result

  if (result) {
    if (response && response.headers && response.headers.forEach) {
      const headers: Record<string, string> = {}
      response.headers.forEach((v: string, k: string) => headers[k] = v)
      result.headers = headers
    }
    else {
      result.headers = {}
    }
  }

  return result
}


export {
  resultHeaders
}
