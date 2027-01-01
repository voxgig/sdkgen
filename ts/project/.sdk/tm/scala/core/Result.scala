package SCALAPACKAGE.core

import java.util.{Iterator => JIterator, LinkedHashMap, Map => JMap}
import java.util.function.Supplier
import SCALAPACKAGE.utility.struct.Struct

// The processed outcome of one operation.
class Result(resmap: JMap[String, Object]) extends Cloneable {

  var ok: Boolean = false
  var status: Int = -1
  var statusText: String = ""
  var headers: JMap[String, Object] = new LinkedHashMap[String, Object]()
  var body: Object = null
  // The body verbatim, where the transport read it as text.
  var text: String = null
  var err: RuntimeException = null
  var resdata: Object = null
  var resmatch: JMap[String, Object] = null

  // Feature extensions, set only while their feature is active: pagination
  // signals (paging) and the incremental item iterator (streaming).
  var paging: JMap[String, Object] = null
  var streaming: Boolean = false
  var stream: Supplier[JIterator[Object]] = null

  locally {
    Struct.getprop(resmap, "ok") match { case b: java.lang.Boolean => ok = b.booleanValue(); case _ => }

    val s = Struct.getprop(resmap, "status")
    if (s != null) status = Helpers.toInt(s)

    Struct.getprop(resmap, "statusText") match { case st: String => statusText = st; case _ => }
    Struct.getprop(resmap, "headers") match { case h: JMap[_, _] => headers = h.asInstanceOf[JMap[String, Object]]; case _ => }

    body = Struct.getprop(resmap, "body", null)
    text = Struct.getprop(resmap, "text", null) match { case s: String => s; case _ => null }

    Struct.getprop(resmap, "err") match { case e: RuntimeException => err = e; case _ => }

    resdata = Struct.getprop(resmap, "resdata", null)

    Struct.getprop(resmap, "resmatch") match { case rm: JMap[_, _] => resmatch = rm.asInstanceOf[JMap[String, Object]]; case _ => }
  }

  // Takes the place of another: whoever holds this one sees what that one holds.
  def take(other: Result): Unit = {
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

  // This result, with data of its own.
  def detached(): Result = {
    val out = super.clone().asInstanceOf[Result]
    out.body = Struct.clone(this.body)
    out.resdata = Struct.clone(this.resdata)
    out
  }
}
