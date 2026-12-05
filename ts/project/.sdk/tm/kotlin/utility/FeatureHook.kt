package KOTLINPACKAGE.utility

import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Feature

// featureHook dispatches a named hook to every feature on the client, in
// order. Dispatch is reflective (like the go donor) so features may define
// hooks beyond the Feature interface; the method name is the hook name with
// a lower-cased first letter ("PreRequest" -> preRequest).
fun featureHook(ctx: Context, name: String) {
  val client = ctx.client ?: return
  val features = client.features

  for (f in ArrayList(features)) {
    callFeatureMethod(f, name, ctx)
  }
}

private fun callFeatureMethod(f: Feature, name: String, ctx: Context) {
  if (name.isEmpty()) {
    return
  }
  val mname = name[0].lowercaseChar() + name.substring(1)
  var m = findMethod(f, mname)
  if (m == null) {
    m = findMethod(f, name)
  }
  if (m == null) {
    return
  }
  try {
    m.invoke(f, ctx)
  } catch (e: InvocationTargetException) {
    val cause = e.cause
    if (cause is RuntimeException) {
      throw cause
    }
    if (cause is Error) {
      throw cause
    }
    throw RuntimeException(cause)
  } catch (e: IllegalAccessException) {
    // Non-public hook methods are simply not dispatched.
  }
}

private fun findMethod(f: Feature, mname: String): Method? {
  return try {
    f.javaClass.getMethod(mname, Context::class.java)
  } catch (e: NoSuchMethodException) {
    null
  }
}
