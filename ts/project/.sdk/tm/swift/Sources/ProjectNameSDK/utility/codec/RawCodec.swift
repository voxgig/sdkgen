// ProjectName SDK codec: raw - a response body that is not JSON, read to a bound.

import Foundation

private func rawTooLarge(_ ctx: Context, _ code: String, _ max: Int64, _ declared: Int64?)
  -> ProjectNameError
{
  let what = declared.map { "of \($0) bytes exceeds" } ?? "is longer than"
  return ctx.makeError(code, "response: body \(what) " + optionPath("limit.buffer") + " (\(max) bytes)")
}

// The whole body, refused past the bound: by its declared length before a
// byte is read, else by the count as it arrives. A file's is also held to the
// length it declares, and a read that fails is a truncated transfer.
func readBounded(_ ctx: Context, _ response: Response?, _ max: Int64, _ code: String, _ file: Bool = false)
  throws -> Data
{
  var declared: Int64? = nil
  switch headerInteger(response?.headers ?? .noval, "content-length") {
  case .value(let n):
    declared = n
  case .unfit:
    response?.cancel?()
    throw file ? ctx.makeError("binary_too_large", "response: body declares a length that does not " +
      "fit a safe integer") : rawTooLarge(ctx, code, max, nil)
  case .undeclared:
    break
  }
  if let declared = declared, max < declared {
    response?.cancel?()
    throw rawTooLarge(ctx, code, max, declared)
  }
  let length = file ? declared : nil

  if let reader = response?.stream {
    var all = Data()
    do {
      while true {
        let chunk: Data?
        do {
          chunk = try reader()
        } catch {
          throw file ? bodyFailure(ctx, error, Int64(all.count), length) : error
        }
        guard let got = chunk else {
          break
        }
        all.append(got)
        if let failed = lengthFailure(ctx, Int64(all.count), length, false) {
          throw failed
        }
        if max < Int64(all.count) {
          throw rawTooLarge(ctx, code, max, nil)
        }
      }
    } catch {
      response?.cancel?()
      throw error
    }
    if let failed = lengthFailure(ctx, Int64(all.count), length, true) {
      throw failed
    }
    return all
  }

  let body = response?.body ?? .noval
  let bytes: Data
  switch body {
  case .noval, .null:
    bytes = Data()
  case .string(let text):
    bytes = Data(text.utf8)
  default:
    bytes = bytesOf(body) ?? Data(itemText(body).utf8)
  }

  if max < Int64(bytes.count) {
    throw rawTooLarge(ctx, code, max, nil)
  }
  if let failed = lengthFailure(ctx, Int64(bytes.count), length, true) {
    throw failed
  }
  return bytes
}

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

  let bytes = try readBounded(ctx, ctx.response, max, "response_too_large")
  var text = String(decoding: bytes, as: UTF8.self)
  if text.hasPrefix("\u{FEFF}") {
    text.removeFirst()
  }
  let body = VMap()
  body.entries[rawBodyKey] = .string(text)
  result.body = .map(body)
  result.text = text
}
