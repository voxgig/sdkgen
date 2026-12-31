package SCALAPACKAGE.utility

import java.util.IdentityHashMap

/** Where a value that a program gives holds itself. */
object Ring {

  /** The dotted place where a value first meets one that holds it. Null where none does. */
  def at(value: Object): String = find(value, new IdentityHashMap[Object, Object]()).orNull

  // The values a walk has met: true while it is within one, false from then on.
  private def find(value: Object, met: IdentityHashMap[Object, Object]): Option[String] =
    if ((value eq Plain.Loop) || java.lang.Boolean.TRUE == met.get(value)) Some("")
    else if (met.containsKey(value)) None
    else Plain.namedItems(value) match {
      case null => None
      case items =>
        met.put(value, java.lang.Boolean.TRUE)
        val found = items.iterator.map { case (name, item) =>
          find(item, met).map(at => if (at.isEmpty) name else name + "." + at)
        }.find(_.isDefined).flatten
        if (found.isEmpty) met.put(value, java.lang.Boolean.FALSE)
        found
    }
}
