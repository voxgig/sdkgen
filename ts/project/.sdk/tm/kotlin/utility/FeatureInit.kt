package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Feature

fun featureInit(ctx: Context, f: Feature) {
  val fopts = Option.featureOptions(ctx, f.name)
  if (true == fopts["active"]) {
    f.init(ctx, fopts)
  }
}
