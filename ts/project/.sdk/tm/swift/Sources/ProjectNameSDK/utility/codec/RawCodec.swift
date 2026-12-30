// ProjectName SDK codec: raw - a response body that is not JSON, read to a bound.

import Foundation

// A raw success body: text into the record under `$body`, and as the result's
// text; bytes only into a binary handle's read, never into the record.
func readRawUtil(_ ctx: Context) throws {
  guard let result = ctx.result else { return }
  let transfer = ctx.ctrl.transfer
  let max = maxBuffer(ctx)

  if gpath(ctx.point, "response", "binary").asBool == true {
    result.body = .noval
    if let receive = transfer?.entries["receive"]?.asNative as? ((Context, Response) throws -> Void),
      let response = ctx.response
    {
      try receive(ctx, response)
    } else if let transfer = transfer, transfer.entries["direction"]?.asString == "read",
      let response = ctx.response
    {
      // The feature's rules for a file, by the feature's own functions.
      do {
        try fileStatus(ctx, response, false)
        _ = try answeredFile(ctx, response.headers, true)
      } catch {
        response.cancel?()
        throw error
      }
      let bytes = try readBounded(ctx, response, max, "binary_too_large", true)
      transfer.entries["bytes"] = .nat(bytes)
    } else {
      ctx.response?.cancel?()
    }
    return
  }

  let text = try readText(ctx, ctx.response)
  result.body = textRecord(text)
  result.text = text
}
