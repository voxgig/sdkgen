package KOTLINPACKAGE.feature

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.utility.opAction
import KOTLINPACKAGE.utility.opKeys
import KOTLINPACKAGE.utility.opsHeld

// Client-side role/permission enforcement. Before an operation resolves its
// endpoint, the required permission for that entity+operation is checked
// against the permissions the client holds; a disallowed call is
// short-circuited with an `rbac_denied` error (via ctx.out["point"], which
// makePoint surfaces) and never touches the network. Required permissions
// come from `rules`, keyed by `<entity>.<op>:<action>`, `<entity>.<op>`,
// `<op>` or `*`, most specific first.
class RbacFeature : BaseFeature("rbac", "0.0.1", true) {

  private var client: SdkClient? = null
  private var options: MutableMap<String, Any?>? = null
  private var granted: MutableMap<String, Boolean> = linkedMapOf()

  // Activity tracking (mirrors the ts client._rbac record).
  private val lock = Any()
  var allowed = 0
  var denied = 0
  var last: MutableMap<String, Any?>? = null

  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)

    this.granted = linkedMapOf()
    val permissions = FeatureOptions.foptStrList(this.options, "permissions")
    if (permissions != null) {
      for (p in permissions) {
        this.granted[p] = true
      }
    }
  }

  override fun prePoint(ctx: Context) {
    if (!this.active) {
      return
    }

    val asked = required(ctx)
    if (null in asked && FeatureOptions.foptBool(this.options, "deny", false)) {
      reject(ctx, "<default-deny>")
      return
    }
    val required = asked.filterNotNull()
    if (required.isEmpty()) {
      return
    }

    val missing = if (this.granted["*"] == true) null else required.firstOrNull { this.granted[it] != true }
    if (missing == null) {
      track(ctx, required[0], true)
      return
    }

    reject(ctx, missing)
  }

  // What the rules ask of each operation, null for one that has no rule.
  private fun required(ctx: Context): List<String?> {
    val rules = FeatureOptions.foptMap(this.options, "rules")
    return opsHeld(ctx).map { held -> opKeys(ctx, held).firstNotNullOfOrNull { rules?.get(it) as? String } }
  }

  private fun reject(ctx: Context, required: String) {
    track(ctx, required, false)

    val action = opAction(ctx)
    val opname = if (action == null) ctx.op.name else ctx.op.name + ":" + action
    val err = ctx.makeError(
      "rbac_denied",
      "Permission \"" + required + "\" required for operation \"" + opname + "\"",
    )

    // Short-circuit endpoint resolution; makePoint surfaces this error
    // before any network activity.
    ctx.out["point"] = err
  }

  private fun track(ctx: Context, required: String, wasAllowed: Boolean) {
    val opname = ctx.op.name
    val rec = linkedMapOf<String, Any?>()
    rec["required"] = required
    rec["allowed"] = wasAllowed
    rec["op"] = opname
    val action = opAction(ctx)
    if (action != null) {
      rec["action"] = action
    }
    val record = Helpers.toMapAny(ctx.utility?.clean?.invoke(ctx, rec)) ?: rec

    synchronized(this.lock) {
      if (wasAllowed) {
        this.allowed++
      } else {
        this.denied++
      }
      this.last = record
    }
  }
}
