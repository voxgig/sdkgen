package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Feature
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.utility.struct.Struct

fun featureInit(ctx: Context, f: Feature) {
  val fname = f.name
  var fopts: MutableMap<String, Any?> = linkedMapOf()

  val options = ctx.options
  if (options != null) {
    val featureOpts = Helpers.toMapAny(Struct.getprop(options, "feature"))
    if (featureOpts != null) {
      val fo = Helpers.toMapAny(Struct.getprop(featureOpts, fname))
      if (fo != null) {
        fopts = fo
      }
    }
  }

  val active = fopts["active"]
  if (active == true) {
    f.init(ctx, fopts)
  }
}
