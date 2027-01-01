package SCALAPACKAGE.core

import java.util.{LinkedHashMap, Map => JMap}
import SCALAPACKAGE.utility.struct.Struct

// ProjectName SDK error. Carries the SDK error code, the operation context,
// and cleaned copies of the result and spec at failure time.
class SdkError(code0: String, msg0: String, ctx0: Context) extends RuntimeException(msg0) {

  val sdk: String = "ProjectName"
  var code: String = if (code0 == null) "" else code0
  var msg: String = msg0

  // The HTTP status when there was a response, -1 otherwise.
  var status: Int = -1

  // Reachable for a debugger, out of every serialisation: the context holds
  // the live spec and options, and an error is what gets logged.
  @transient var ctx: Context = ctx0
  @transient var result: Object = null
  @transient var spec: Object = null

  // A GraphQL server says so in its errors, under any status.
  def notFound: Boolean = 404 == this.status || "request_notfound" == this.code

  // A file transfer's limit that expired: `{ kind: connect | idle, ms }`.
  var timeout: JMap[String, Object] = null

  // A failed download's resume token, where its partial file was kept.
  var resume: Object = null

  override def getMessage: String = this.msg

  // What makeError attached is already cleaned; the context is not part of
  // the record.
  def toMap(): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    out.put("sdk", this.sdk)
    out.put("code", this.code)
    out.put("message", this.msg)
    out.put("status", java.lang.Integer.valueOf(this.status))
    out.put("result", this.result)
    out.put("spec", this.spec)
    if (this.resume != null) out.put("resume", this.resume)
    if (this.timeout != null) out.put("timeout", this.timeout)
    out
  }

  def toJson(): String = Struct.jsonify(this.toMap())

  override def toString: String = "ProjectNameError " + this.toJson()
}
