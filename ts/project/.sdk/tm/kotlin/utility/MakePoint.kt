package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.ParamDef
import KOTLINPACKAGE.utility.struct.Struct

// How many path segments a point has.
private fun partsLen(point: Map<String, Any?>?): Int {
  val parts = Struct.getprop(point, "parts")
  return if (parts is List<*>) parts.size else 0
}

// Does this point's path end in a parameter? A record route ends in the
// record's identifier (/boards/{id}); a cross-reference that also returns the
// entity ends in the relationship's name (/posts/{id}/author). That, then
// fewest segments, is what tells the entity's own route from a
// cross-reference. The same rule runs at generation time, in
// helpers/opShape.ts — both sides must move together.
private fun terminalParam(point: Map<String, Any?>?): Boolean {
  val parts = Struct.getprop(point, "parts")
  if (parts !is List<*> || parts.isEmpty()) {
    return false
  }
  val last = parts[parts.size - 1]
  return last is String && last.startsWith("{")
}

private val PATH_PARAM = Regex("\\{([^{}/]+)\\}")

private fun ownPoint(points: List<MutableMap<String, Any?>>): MutableMap<String, Any?> {
  var best = points[0]
  for (cand in points) {
    val candTerm = terminalParam(cand)
    val bestTerm = terminalParam(best)
    if (candTerm != bestTerm) {
      if (candTerm) {
        best = cand
      }
    } else if (partsLen(cand) < partsLen(best)) {
      best = cand
    }
  }
  return best
}

// The path parameters of a point that neither the call nor the entity gives
// a value for, looked up as param looks them up.
private fun unfilledParams(ctx: Context, point: Map<String, Any?>?): List<String> {
  val parts = Struct.getprop(point, "parts") as? List<*> ?: return emptyList()
  val missing = mutableListOf<String>()
  for (part in parts) {
    for (found in PATH_PARAM.findAll(part as? String ?: "")) {
      if (paramValue(ctx, point, found.groupValues[1]) == null) {
        missing.add(found.groupValues[1])
      }
    }
  }
  return missing
}

// Whether the call or its entity holds a select.exist key of a point: one of
// the point's path parameters wherever param finds it, any other key in the
// call's argument, the entity's selector or what a handle's call takes.
private fun present(
  ctx: Context,
  reqselector: Map<String, Any?>?,
  selector: Map<String, Any?>?,
  point: Map<String, Any?>?,
  key: String,
): Boolean {
  if (ParamDef.list(point).any { key == it.name }) {
    return paramValue(ctx, point, key) != null
  }
  return Struct.getprop(reqselector, key, null) != null ||
    Struct.getprop(selector, key, null) != null ||
    listOf("query", "header", "cookie").any { kind ->
      declaredArgs(point, kind).any {
        key == Struct.getprop(it, "name", null) && handleArg(ctx, point, kind, it) != null
      }
    }
}

// Whether the call gives what another point asks for beyond all this one does.
private fun outdone(ctx: Context, reqselector: Map<String, Any?>?, point: Map<String, Any?>?): Boolean {
  val others = Struct.getprop(Struct.getprop(point, "select", null), "unless", null)
  return others is List<*> && others.any { names ->
    (names as List<*>).all { present(ctx, reqselector, null, point, it as String) }
  }
}

// How many of a point's path parameters the call's own argument names, under
// the parameter's name or the point's alias for it.
private fun named(reqselector: Map<String, Any?>?, point: Map<String, Any?>?): Int =
  ParamDef.list(point).count { pd ->
    val name = pd.name ?: return@count false
    val akey = paramAlias(point, name)
    Struct.getprop(reqselector, name, null) != null ||
      ("" != akey && Struct.getprop(reqselector, akey, null) != null)
  }

@Suppress("UNCHECKED_CAST")
// Once the point is known, a body of bytes it answers is refused and the
// sources its binary fields carry are lifted out of the data.
fun makePoint(ctx: Context): Map<String, Any?> {
  val point = selectPoint(ctx)
  Sources.bytesRefused(ctx)
  Sources.liftSources(ctx)
  return point
}

private fun selectPoint(ctx: Context): Map<String, Any?> {
  val outPoint = ctx.out["point"]
  if (outPoint != null) {
    // A PrePoint feature hook (e.g. rbac) may short-circuit the
    // operation by storing an error here; surface it before any
    // endpoint resolution or network activity.
    if (outPoint is RuntimeException) {
      throw outPoint
    }
    if (outPoint is MutableMap<*, *>) {
      ctx.point = outPoint as MutableMap<String, Any?>
      return ctx.point!!
    }
  }

  val op = ctx.op

  val allowop = Option.option(ctx, Option.DERIVED.allowop)
  if (opKeys(ctx).none { Option.allows(allowop, it) }) {
    val allowOp = Option.listText(Option.option(ctx, Option.OPTION["allow.op"]))
    val action = opAction(ctx)
    throw ctx.makeError(
      "point_op_allow",
      "Operation \"" + op.name + (if (action == null) "" else ":" + action) +
        "\" not allowed by SDK option " + Option.path("allow.op") + " value: \"" + allowOp + "\"",
    )
  }

  if (op.points.isEmpty()) {
    throw ctx.makeError(
      "point_no_points",
      "Operation \"" + op.name + "\" has no endpoint definitions.",
    )
  }

  val reqselector: MutableMap<String, Any?>?
  val selector: MutableMap<String, Any?>?

  if ("data" == op.input) {
    reqselector = ctx.reqdata
    selector = ctx.data
  } else {
    reqselector = ctx.reqmatch
    selector = ctx.match
  }

  // A lone point still needs the call's action to agree with its own; the
  // selection below refuses a mismatch either way.
  if (op.points.size == 1 &&
    Struct.getprop(reqselector, "\$action", null) ==
    Struct.getprop(Helpers.toMapAny(Struct.getprop(op.points[0], "select")), "\$action", null)
  ) {
    ctx.point = op.points[0]
  } else {
    // Of the points the call satisfies, the one whose path it names most
    // closely; the first of equals.
    var point: MutableMap<String, Any?>? = null
    var best = -1
    for (i in op.points.indices) {
      val cand = op.points[i]
      val selectDef = Helpers.toMapAny(Struct.getprop(cand, "select"))
      var found = true

      if (selectDef != null) {
        val exist = Struct.getprop(selectDef, "exist")
        if (exist is List<*>) {
          for (ek in exist) {
            val existkey = if (ek is String) ek else ""
            if (!present(ctx, reqselector, selector, cand, existkey)) {
              found = false
              break
            }
          }
        }
      }

      if (found) {
        val reqAction = Struct.getprop(reqselector, "\$action", null)
        val selectAction = Struct.getprop(selectDef, "\$action", null)
        if (reqAction != selectAction) {
          found = false
        }
      }

      if (found && !outdone(ctx, reqselector, cand)) {
        val score = named(reqselector, cand)
        if (best < score) {
          point = cand
          best = score
        }
      }
    }
    val matched = -1 < best

    // select.exist can list more than the params needed to pick a point, so
    // nothing matches — fall back to the entity's own route rather than
    // whichever point came last.
    if (!matched) {
      // A request naming an action reaches here only because that action's
      // own point failed its exist test, so it is unbuildable whatever we
      // pick. Refuse it BEFORE choosing a fallback: the guard below compares
      // the chosen point's $action and would wave the request through
      // whenever the fallback lands on the action point itself.
      val unmatchedAction = Struct.getprop(reqselector, "\$action", null)
      val acting = if (unmatchedAction == null) emptyList() else op.points.filter {
        unmatchedAction == Struct.getprop(Helpers.toMapAny(Struct.getprop(it, "select")), "\$action", null)
      }
      if (acting.isNotEmpty()) {
        val missing = mutableListOf<String>()
        for (cand in acting) {
          val exist = Struct.getprop(Helpers.toMapAny(Struct.getprop(cand, "select")), "exist")
          for (ek in (exist as? List<*>) ?: emptyList<Any?>()) {
            val key = ek.toString()
            if (!present(ctx, reqselector, selector, cand, key) && key !in missing) {
              missing.add(key)
            }
          }
        }
        throw ctx.makeError(
          "point_no_match",
          "Operation \"" + op.name + "\" action \"" + Struct.stringify(unmatchedAction) +
            "\" has no endpoint whose required fields are all given (missing: " +
            missing.joinToString(", ") + ").",
        )
      }
      if (unmatchedAction != null) {
        throw ctx.makeError(
          "point_action_invalid",
          "Operation \"" + op.name +
            "\" action \"" + Struct.stringify(unmatchedAction) + "\" is not valid.",
        )
      }

      // A call without an action falls back to a point without one, as
      // generation does, and only to a route the call can fill.
      val plain = op.points.filter {
        Struct.getprop(Helpers.toMapAny(Struct.getprop(it, "select")), "\$action", null) == null
      }
      if (plain.isEmpty()) {
        throw ctx.makeError(
          "point_action_required",
          "Operation \"" + op.name +
            "\" has only action endpoints; pass \$action to choose one.",
        )
      }

      val fillable = plain.filter { unfilledParams(ctx, it).isEmpty() }

      if (fillable.isEmpty()) {
        throw ctx.makeError(
          "point_no_match",
          "Operation \"" + op.name +
            "\" has no endpoint whose path parameters are all given (missing: " +
            unfilledParams(ctx, ownPoint(plain)).joinToString(", ") + ").",
        )
      }

      point = ownPoint(fillable)
    }

    val reqAction = Struct.getprop(reqselector, "\$action", null)
    if (reqAction != null && point != null) {
      val pointSelect = Helpers.toMapAny(Struct.getprop(point, "select"))
      val pointAction = Struct.getprop(pointSelect, "\$action", null)
      if (reqAction != pointAction) {
        throw ctx.makeError(
          "point_action_invalid",
          "Operation \"" + op.name +
            "\" action \"" + Struct.stringify(reqAction) + "\" is not valid.",
        )
      }
    }

    ctx.point = point
  }

  return ctx.point!!
}
