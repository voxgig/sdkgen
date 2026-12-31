package KOTLINPACKAGE.utility

import java.util.IdentityHashMap

/** The dotted place where a value first meets one that holds it. Null where none does. */
fun ringAt(value: Any?): String? = ringIn(value, IdentityHashMap())

// The values a walk has met: true while it is within one, false from then on.
private fun ringIn(value: Any?, met: IdentityHashMap<Any, Boolean>): String? {
  if (value == null || false == met[value]) {
    return null
  }
  if (value === Loop || met.containsKey(value)) {
    return ""
  }
  val items = when (value) {
    is Map<*, *> -> value.entries.map { "${it.key}" to it.value }
    is List<*> -> value.mapIndexed { at, item -> "$at" to item }
    else -> return null
  }
  met[value] = true
  for ((name, item) in items) {
    val at = ringIn(item, met) ?: continue
    return if (at.isEmpty()) name else "$name.$at"
  }
  met[value] = false
  return null
}
