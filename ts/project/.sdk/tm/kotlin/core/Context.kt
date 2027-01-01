package KOTLINPACKAGE.core

import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ThreadLocalRandom

import KOTLINPACKAGE.utility.Links
import KOTLINPACKAGE.utility.nameMap
import KOTLINPACKAGE.utility.plainRecord
import KOTLINPACKAGE.utility.struct.Struct

/** Per-operation context threaded through the pipeline and feature hooks. */
@Suppress("UNCHECKED_CAST")
class Context(ctxmap: MutableMap<String, Any?>?, basectx: Context?) : Cloneable {

  var id: String
  var out: MutableMap<String, Any?> = linkedMapOf()
  var ctrl: Control
  var meta: MutableMap<String, Any?>
  var client: SdkClient? = null
  var utility: Utility? = null
  lateinit var op: Operation
  var point: MutableMap<String, Any?>? = null
  var config: MutableMap<String, Any?>? = null
  var entopts: MutableMap<String, Any?>? = null
  // Read-only outside this SDK. The root context's is a copy, so a write
  // into it reaches no request.
  var options: MutableMap<String, Any?>? = null
    internal set
  // The options make-options read, each in its slot, then what it derives.
  var optable: Array<Any?>? = null
  // The clean registry, beside the options rather than in them.
  var cleancfg: Any? = null
  // The links a call held when it was copied for work that may outlive it.
  internal var links: Links? = null
  var opmap: MutableMap<String, Operation>? = null
  var response: Response? = null
  var result: Result? = null
  var spec: Spec? = null
  var data: MutableMap<String, Any?>
  var reqdata: MutableMap<String, Any?>
  var match: MutableMap<String, Any?>
  var reqmatch: MutableMap<String, Any?>
  // The values of the point's binary fields, lifted out of reqdata.
  var sources: MutableMap<String, Any?>? = null
  // A binary handle's transfer: the control's own record, counted in place.
  var transfer: MutableMap<String, Any?>? = null
  var entity: Entity? = null
  var shared: MutableMap<String, Any?>? = null

  init {
    this.id = "C" + (ThreadLocalRandom.current().nextInt(90000000) + 10000000)

    // Client
    val c = Helpers.getCtxProp(ctxmap, "client")
    if (c is SdkClient) {
      this.client = c
    }
    if (this.client == null && basectx != null) {
      this.client = basectx.client
    }

    // Utility
    val u = Helpers.getCtxProp(ctxmap, "utility")
    if (u is Utility) {
      this.utility = u
    }
    if (this.utility == null && basectx != null) {
      this.utility = basectx.utility
    }

    // A control or meta is made only where the base's is not taken: an
    // entity's context, made for every listed record, takes both.
    val cv = Helpers.getCtxProp(ctxmap, "ctrl")
    if (cv != null) {
      if (cv is MutableMap<*, *>) {
        this.ctrl = Control()
        val cm = cv as MutableMap<String, Any?>
        val t = cm["throw"]
        if (t is Boolean) {
          this.ctrl.throwing = t
        }
        val e = cm["explain"]
        if (e is MutableMap<*, *>) {
          this.ctrl.explain = e as MutableMap<String, Any?>
        }
        val a = cm["actor"]
        if (a is String) {
          this.ctrl.actor = a
        }
        (cm["accept"] as? String)?.let { this.ctrl.accept = it }
        this.ctrl.headers = nameMap(cm["headers"])
        val p = cm["paging"]
        if (p is MutableMap<*, *>) {
          this.ctrl.paging = p as MutableMap<String, Any?>
        }
        val tr = cm["transfer"]
        if (tr is MutableMap<*, *>) {
          this.ctrl.transfer = tr as MutableMap<String, Any?>
        }
        val pg = cm["progress"]
        if (pg is Function1<*, *>) {
          this.ctrl.progress = pg as (Map<String, Any?>) -> Unit
        }
        val s = cm["signal"]
        if (s is java.util.concurrent.Future<*>) {
          this.ctrl.signal = s
        }
        val h = cm["heard"]
        if (h is Heard) {
          this.ctrl.heard = h
        }
      } else if (cv is Control) {
        this.ctrl = cv
      } else {
        this.ctrl = Control()
      }
    } else if (basectx != null && Helpers.getCtxProp(ctxmap, "opname") == null) {
      this.ctrl = basectx.ctrl
    } else {
      this.ctrl = Control()
    }

    this.transfer = this.ctrl.transfer

    // Meta
    val m = Helpers.getCtxProp(ctxmap, "meta")
    if (m is MutableMap<*, *>) {
      this.meta = m as MutableMap<String, Any?>
    } else if (basectx != null) {
      this.meta = basectx.meta
    } else {
      this.meta = linkedMapOf()
    }

    // Config
    val cfg = Helpers.getCtxProp(ctxmap, "config")
    if (cfg is MutableMap<*, *>) {
      this.config = cfg as MutableMap<String, Any?>
    }
    if (this.config == null && basectx != null) {
      this.config = basectx.config
    }

    // Entopts
    val eo = Helpers.getCtxProp(ctxmap, "entopts")
    if (eo is MutableMap<*, *>) {
      this.entopts = eo as MutableMap<String, Any?>
    }
    if (this.entopts == null && basectx != null) {
      this.entopts = basectx.entopts
    }

    // Options
    val o = Helpers.getCtxProp(ctxmap, "options")
    if (o is MutableMap<*, *>) {
      this.options = o as MutableMap<String, Any?>
    }
    if (this.options == null && basectx != null) {
      this.options = basectx.options
    }
    this.optable = Helpers.getCtxProp(ctxmap, "optable") as? Array<Any?> ?: basectx?.optable
    this.cleancfg = Helpers.getCtxProp(ctxmap, "cleancfg") ?: basectx?.cleancfg

    // Entity
    val e = Helpers.getCtxProp(ctxmap, "entity")
    if (e is Entity) {
      this.entity = e
    }
    if (this.entity == null && basectx != null) {
      this.entity = basectx.entity
    }

    // Shared
    val s = Helpers.getCtxProp(ctxmap, "shared")
    if (s is MutableMap<*, *>) {
      this.shared = s as MutableMap<String, Any?>
    }
    if (this.shared == null && basectx != null) {
      this.shared = basectx.shared
    }

    // Opmap
    val om = Helpers.getCtxProp(ctxmap, "opmap")
    if (om is MutableMap<*, *>) {
      this.opmap = om as MutableMap<String, Operation>
    }
    if (this.opmap == null && basectx != null) {
      this.opmap = basectx.opmap
    }
    if (this.opmap == null) {
      this.opmap = ConcurrentHashMap()
    }

    // Data
    this.data = Helpers.toMapAny(Helpers.getCtxProp(ctxmap, "data")) ?: linkedMapOf()
    this.reqdata = Helpers.toMapAny(plainRecord(Helpers.getCtxProp(ctxmap, "reqdata"))) ?: linkedMapOf()
    this.match = Helpers.toMapAny(Helpers.getCtxProp(ctxmap, "match")) ?: linkedMapOf()
    this.reqmatch = Helpers.toMapAny(plainRecord(Helpers.getCtxProp(ctxmap, "reqmatch"))) ?: linkedMapOf()

    // Point
    val t = Helpers.getCtxProp(ctxmap, "point")
    if (t is MutableMap<*, *>) {
      this.point = t as MutableMap<String, Any?>
    }
    if (this.point == null && basectx != null) {
      this.point = basectx.point
    }

    // Spec
    val sp = Helpers.getCtxProp(ctxmap, "spec")
    if (sp is Spec) {
      this.spec = sp
    }
    if (this.spec == null && basectx != null) {
      this.spec = basectx.spec
    }

    // Result
    val r = Helpers.getCtxProp(ctxmap, "result")
    if (r is Result) {
      this.result = r
    }
    if (this.result == null && basectx != null) {
      this.result = basectx.result
    }

    // Response
    val resp = Helpers.getCtxProp(ctxmap, "response")
    if (resp is Response) {
      this.response = resp
    }
    if (this.response == null && basectx != null) {
      this.response = basectx.response
    }

    // Resolve operation
    val opname = Helpers.getCtxProp(ctxmap, "opname")
    this.op = resolveOp(if (opname is String) opname else "")
  }

  private fun resolveOp(opname: String): Operation {
    // Cache key is `<entity>:<opname>` so two entities with the same op
    // (e.g. both have a "list") get distinct cached Operations.
    var entname = ""
    if (this.entity != null) {
      entname = this.entity!!.name
    }
    val cacheKey = "$entname:$opname"

    val cached = this.opmap!![cacheKey]
    if (cached != null) {
      return cached
    }

    if ("" == opname) {
      return Operation(linkedMapOf())
    }

    val opcfg = Struct.getpath(this.config, listOf("entity", entname, "op", opname))

    var input = "match"
    if ("update" == opname || "create" == opname || "patch" == opname) {
      input = "data"
    }

    var points: MutableList<Any?>? = null
    if (opcfg is MutableMap<*, *>) {
      val t = Struct.getprop(opcfg, "points")
      if (t is MutableList<*>) {
        points = t as MutableList<Any?>
      }
    }
    if (points == null) {
      points = mutableListOf()
    }

    val opdef = linkedMapOf<String, Any?>()
    opdef["entity"] = entname
    opdef["name"] = opname
    opdef["input"] = input
    opdef["points"] = points

    val op = Operation(opdef)

    // Requests on other threads share this cache; every one of them gets
    // the Operation stored first.
    return this.opmap!!.putIfAbsent(cacheKey, op) ?: op
  }

  // Field for field: what a field holds is shared.
  public override fun clone(): Context = super.clone() as Context

  fun makeError(code: String, msg: String): SdkError {
    return SdkError(code, msg, this)
  }

  // The serialised context leaves the pipeline (a logger, an error dump), so
  // it is cleaned; the live fields stay raw for the pipeline's own use.
  fun toMap(): Any? {
    val record = linkedMapOf<String, Any?>()
    record["id"] = this.id
    record["op"] = this.op
    record["spec"] = this.spec
    record["entity"] = this.entity
    record["result"] = this.result
    record["response"] = this.response
    record["meta"] = this.meta
    val u = this.utility ?: return record
    return u.clean(this, record)
  }

  override fun toString(): String {
    return "Context " + Struct.jsonify(this.toMap())
  }
}
