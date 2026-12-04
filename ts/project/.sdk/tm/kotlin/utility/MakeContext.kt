package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context

fun makeContext(ctxmap: MutableMap<String, Any?>?, basectx: Context?): Context {
  return Context(ctxmap, basectx)
}
