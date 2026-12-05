package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Feature
import KOTLINPACKAGE.core.FeaturePlacement

// featureAdd appends a feature to the client's feature list. A feature that
// implements FeaturePlacement (every BaseFeature does, via the addOpts
// field) can instead position itself relative to an already-added feature
// via "__before__", "__after__" or "__replace__". The first match wins;
// when no ordering option matches, the feature is appended.
fun featureAdd(ctx: Context, f: Feature) {
  val client = ctx.client!!
  val features = client.features

  var fopts: MutableMap<String, Any?>? = null
  if (f is FeaturePlacement) {
    fopts = f.addOptions()
  }

  if (fopts != null) {
    val before = if (fopts["__before__"] is String) fopts["__before__"] as String else ""
    val after = if (fopts["__after__"] is String) fopts["__after__"] as String else ""
    val replace = if (fopts["__replace__"] is String) fopts["__replace__"] as String else ""

    if ("" != before || "" != after || "" != replace) {
      for (i in features.indices) {
        val name = features[i].name
        if (before == name) {
          features.add(i, f)
          return
        }
        if (after == name) {
          features.add(i + 1, f)
          return
        }
        if (replace == name) {
          features[i] = f
          return
        }
      }
    }
  }

  features.add(f)
}
