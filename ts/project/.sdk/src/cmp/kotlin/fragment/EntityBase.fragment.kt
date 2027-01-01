package KOTLINPACKAGE.entity

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.Utility
import KOTLINPACKAGE.utility.struct.Struct

/**
 * Shared entity runtime for the ProjectName SDK: accreting data/match state,
 * the entity context, and the operation pipeline (runOp) with its feature
 * hooks. Generated entity classes extend this.
 */
@Suppress("UNCHECKED_CAST")
abstract class EntityBase(nm: String, clientIn: SdkClient, entoptsIn: MutableMap<String, Any?>?) : SdkEntity {

  override var name: String = ""
  protected var client: SdkClient
  protected var utility: Utility
  protected var entopts: MutableMap<String, Any?>
  protected var data: Any? = linkedMapOf<String, Any?>()
  protected var match: MutableMap<String, Any?> = linkedMapOf()
  protected var entctx: Context

  // `active` is the one entity option; any other member of the accessor's
  // argument starts the match, so `client.Moon(mutableMapOf("planet_id" to ...))`
  // names the parent.
  init {
    val entopts = linkedMapOf<String, Any?>()
    val start = linkedMapOf<String, Any?>()
    for ((k, v) in entoptsIn ?: linkedMapOf()) {
      if ("active" == k) entopts[k] = v else start[k] = v
    }
    this.match = Helpers.toMapAny(Struct.clone(start)) ?: start
    if (!entopts.containsKey("active")) {
      entopts["active"] = true
    } else if (entopts["active"] == false) {
      // keep false
    } else {
      entopts["active"] = true
    }

    this.name = nm
    this.client = clientIn
    // The client's own utility, as every context of the client holds it.
    this.utility = clientIn.getRootCtx().utility!!
    this.entopts = entopts

    val ctxmap = linkedMapOf<String, Any?>()
    ctxmap["entity"] = this
    ctxmap["entopts"] = entopts
    this.entctx = this.utility.makeContext(ctxmap, clientIn.getRootCtx())

    this.utility.featureHook(this.entctx, "PostConstructEntity")
  }

  override fun data(vararg args: Any?): Any? {
    if (args.isNotEmpty() && args[0] != null) {
      val held = KOTLINPACKAGE.utility.Sources.sourceIn(args[0])
      if (held != null) {
        throw this.entctx.makeError("binary_source_refused", "A binary source was passed to " +
          "data() in \"" + held + "\": a record never holds one. Send it with the " +
          "operation that declares the field, or with entity.binary(slot).put().")
      }
      val cloned = Struct.clone(args[0])
      this.data = Helpers.toMapAny(cloned) ?: cloned
      this.utility.featureHook(this.entctx, "SetData")
    }

    this.utility.featureHook(this.entctx, "GetData")
    return Struct.clone(this.data)
  }

  override fun heldData(): Any? = this.data

  override fun heldMatch(): Any? = this.match

  override fun hold(data: Any?, match: Any?) {
    this.data = data
    this.match = match as? MutableMap<String, Any?> ?: linkedMapOf()
  }

  override fun match(vararg args: Any?): Any? {
    if (args.isNotEmpty() && args[0] != null) {
      val m = Helpers.toMapAny(Struct.clone(args[0]))
      this.match = m ?: linkedMapOf()
      this.utility.featureHook(this.entctx, "SetMatch")
    }

    this.utility.featureHook(this.entctx, "GetMatch")
    return Struct.clone(this.match)
  }

  // runOp drives one operation through the pipeline: for each stage the
  // feature hook fires, then the stage runs; a failing stage routes through
  // makeError (which throws, or returns fallback data when ctrl.throw false).
  // Every operation resolves to the entity; a remove additionally marks it
  // deleted. The instance KEEPS the data it held — a caller can still read
  // what was deleted — but it is no longer a live record.
  private var deletedFlag: Boolean = false

  fun markDeleted() {
    this.deletedFlag = true
  }

  fun deleted(): Boolean = this.deletedFlag


  protected fun runOp(ctx: Context, postDone: () -> Unit): Any? {
    val utility = this.utility
    var predone = false

    try {
// #PrePoint-Hook

      val point = utility.makePoint(ctx)
      ctx.out["point"] = point

// #PreSpec-Hook

      val spec = utility.makeSpec(ctx)
      ctx.out["spec"] = spec

// #PreRequest-Hook

      val request = utility.makeRequest(ctx)
      ctx.out["request"] = request

// #PreResponse-Hook

      val response = utility.makeResponse(ctx)
      ctx.out["response"] = response

// #PreResult-Hook

      val result = utility.makeResult(ctx)
      ctx.out["result"] = result

      predone = true
// #PreDone-Hook

      postDone()

      val out = utility.done(ctx)

      // An operation resolves to the ENTITY, not the raw data. Entities are
      // stateful: postDone has just absorbed resdata/resmatch into this
      // instance, and the caller reaches the record through data(). Two
      // structural exceptions: `list` resolves to the ARRAY of entity
      // instances makeResult built, and a failed op with throwing disabled
      // hands back the error payload unchanged. A remove additionally marks
      // the entity deleted; it KEEPS its data, so a caller can still read
      // what was removed.
      val opname = ctx.op?.name

      if (ctx.result != null && ctx.result!!.ok && "list" != opname) {
        if ("remove" == opname) {
          this.markDeleted()
        }
        return this
      }

      return out
    } catch (err: RuntimeException) {
      return unexpected(ctx, err)
    } finally {
      // A refusal, a failed step or a throw left before PreDone.
      if (!predone) {
        lateDone(ctx)
      }
    }
  }

  // PreDone on an exit that left before it. What the hook throws leaves
  // cleaned, in place of the error already on its way out.
  private fun lateDone(ctx: Context) {
    try {
      this.utility.featureHook(ctx, "PreDone")
    } catch (err: RuntimeException) {
      if (ctx.ctrl.throwing != false) {
        throw cleanError(ctx, err)
      }
    }
  }

  // The catch path. An error already finalised by makeError (e.g. via done)
  // must not be wrapped a second time.
  private fun unexpected(ctx: Context, err: RuntimeException): Any? {
    if (err === ctx.ctrl.err) {
      throw err
    }
    try {
      return this.utility.makeError(ctx, err)
    } catch (thrown: RuntimeException) {
      throw if (thrown === ctx.ctrl.err) thrown else cleanError(ctx, thrown)
    }
  }

  // A source is called directly, not through featureHook, so its plain
  // Exception is wrapped here as featureHook wraps a hook's.
  private fun unexpectedSource(ctx: Context, err: Exception): Any? =
    unexpected(ctx, err as? RuntimeException ?: RuntimeException(err))

  // makeError fires PreUnexpected; an error a hook throws there escapes it,
  // even under throw false, so it is cleaned here.
  private fun cleanError(ctx: Context, err: RuntimeException): RuntimeException =
    this.utility.clean(ctx, err) as? RuntimeException ?: err

  /**
   * Streaming operations. Runs `action` through the full pipeline and returns
   * a Sequence over result items, so the streaming feature's incremental
   * output, when that feature is active, is reachable from a generated entity
   * (a normal op call materialises the whole result). `callopts` parameterises
   * the call:
   *   - inbound (download): iterate the yielded items/chunks (from the
   *     streaming feature when active, else the materialised items);
   *   - callopts["ctrl"] threads pipeline control and callopts["signal"] (a
   *     () -> Boolean that returns true when aborted) is honoured between
   *     yields.
   */
  override fun stream(
    action: String,
    args: MutableMap<String, Any?>?,
    callopts: MutableMap<String, Any?>?,
  ): Sequence<Any?> {
    val opts = callopts ?: linkedMapOf()

    val signal = opts["signal"]

    // A copy: the caller's ctrl gains no key, and explain stays its own record.
    val ctrl: MutableMap<String, Any?> = LinkedHashMap(Helpers.toMapAny(opts["ctrl"]) ?: linkedMapOf())
    ctrl["stream"] = opts

    val ctxmap = linkedMapOf<String, Any?>()
    ctxmap["opname"] = action
    ctxmap["ctrl"] = ctrl
    ctxmap["match"] = this.match
    ctxmap["data"] = this.data
    if (args != null) {
      ctxmap.putAll(args)
    }

    val ctx = this.utility.makeContext(ctxmap, this.entctx)

    // Run the same pipeline the op methods run.
    val materialised = runOp(ctx) {}

    // Inbound: prefer the streaming feature's incremental iterator; else fall
    // back to the materialised items so `stream` always yields.
    val streamed: Iterator<Any?>? = try {
      ctx.result?.stream?.get()
    } catch (err: Exception) {
      unexpectedSource(ctx, err)
      emptyList<Any?>().iterator()
    }
    val source: Iterator<Any?> = streamed
      ?: run {
        val items: List<Any?> = when (materialised) {
          is List<*> -> materialised
          null -> emptyList()
          else -> listOf(materialised)
        }
        items.iterator()
      }

    val aborted: () -> Boolean = when (signal) {
      is Function0<*> -> {
        { (signal as Function0<Any?>).invoke() == true }
      }
      else -> {
        { false }
      }
    }

    // The caller iterates after runOp has returned, so a failing source takes
    // the catch path here; under throw false the stream then ends.
    val end = Any()
    return sequence {
      while (true) {
        val item = try {
          if (source.hasNext() && !aborted()) source.next() else end
        } catch (err: Exception) {
          unexpectedSource(ctx, err)
          end
        }
        if (item === end) {
          break
        }
        yield(item)
      }
    }
  }
}
