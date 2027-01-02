// ProjectName SDK - operation result.

import Foundation

public final class Result {
  public var ok: Bool = false
  public var status: Int = -1
  public var statusText: String = ""
  public var headers: VMap = VMap()
  public var body: Value = .noval
  // The body verbatim, where the transport read it as text.
  public var text: String? = nil
  public var err: Error? = nil
  public var resdata: Value = .noval
  public var resmatch: VMap? = nil

  // Feature extensions, set only while their feature is active: pagination
  // signals (paging) and the incremental item iterator (streaming).
  public var paging: VMap? = nil
  public var streaming: Bool = false
  public var stream: (() -> [Value])? = nil

  public init(_ resmap: VMap?) {
    let m: Value = resmap == nil ? .map(VMap()) : .map(resmap!)

    if let b = getprop(m, .string("ok")).asBool { ok = b }

    let st = getprop(m, .string("status"))
    if !isNil(st) { status = toInt(st) }

    if let s = getprop(m, .string("statusText")).asString { statusText = s }

    if let hm = getprop(m, .string("headers")).asMap { headers = hm }

    body = getprop(m, .string("body"))
    text = getprop(m, .string("text")).asString

    if let e = getprop(m, .string("err")).asNative as? Error { err = e }

    resdata = getprop(m, .string("resdata"))

    if let rmm = getprop(m, .string("resmatch")).asMap { resmatch = rmm }
  }

  // Takes the place of another: whoever holds this one sees what that one holds.
  func take(_ other: Result) {
    ok = other.ok
    status = other.status
    statusText = other.statusText
    headers = other.headers
    body = other.body
    text = other.text
    err = other.err
    resdata = other.resdata
    resmatch = other.resmatch
    paging = other.paging
    streaming = other.streaming
    stream = other.stream
  }

  // Field for field, with a body and a record of its own.
  init(copying result: Result) {
    ok = result.ok
    status = result.status
    statusText = result.statusText
    headers = result.headers
    body = clone(result.body)
    text = result.text
    err = result.err
    resdata = clone(result.resdata)
    resmatch = result.resmatch
    paging = result.paging
    streaming = result.streaming
    stream = result.stream
  }
}
