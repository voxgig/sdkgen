package KOTLINPACKAGE.core

import java.util.function.Supplier

import KOTLINPACKAGE.utility.struct.Struct

/** The processed outcome of one operation. */
@Suppress("UNCHECKED_CAST")
class Result(resmap: Map<String, Any?>?) : Cloneable {

  var ok: Boolean = false
  var status: Int = -1
  var statusText: String = ""
  var headers: MutableMap<String, Any?> = linkedMapOf()
  var body: Any? = null
  // The body verbatim, where the transport read it as text.
  var text: String? = null
  var err: RuntimeException? = null
  var resdata: Any? = null
  var resmatch: MutableMap<String, Any?>? = null

  // Feature extensions, set only while their feature is active: pagination
  // signals (paging) and the incremental item iterator (streaming).
  var paging: MutableMap<String, Any?>? = null
  var streaming: Boolean = false
  var stream: Supplier<Iterator<Any?>>? = null

  /** This result, with data of its own. */
  fun detached(): Result {
    val out = super.clone() as Result
    out.body = Struct.clone(this.body)
    out.resdata = Struct.clone(this.resdata)
    return out
  }

  init {
    val o = Struct.getprop(resmap, "ok")
    if (o is Boolean) {
      this.ok = o
    }

    val s = Struct.getprop(resmap, "status")
    if (s is Number) {
      this.status = Helpers.toInt(s)
    }

    val st = Struct.getprop(resmap, "statusText")
    if (st is String) {
      this.statusText = st
    }

    val h = Struct.getprop(resmap, "headers")
    if (h is MutableMap<*, *>) {
      this.headers = h as MutableMap<String, Any?>
    }

    this.body = Struct.getprop(resmap, "body", null)
    this.text = Struct.getprop(resmap, "text", null) as? String

    val e = Struct.getprop(resmap, "err")
    if (e is RuntimeException) {
      this.err = e
    }

    this.resdata = Struct.getprop(resmap, "resdata", null)

    val rm = Struct.getprop(resmap, "resmatch")
    if (rm is MutableMap<*, *>) {
      this.resmatch = rm as MutableMap<String, Any?>
    }
  }
}
