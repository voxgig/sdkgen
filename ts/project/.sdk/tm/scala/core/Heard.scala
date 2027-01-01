package SCALAPACKAGE.core

import java.util.{Map => JMap}

// What a call is to the upload in parts that makes it, which the mock of test
// mode reads, whether its request went out, and what it was answered.
final class Heard {

  var of: Heard.Of = null

  var sent: Boolean = false

  var status: Int = -1

  var record: Object = null

  var headers: JMap[String, String] = null
}

object Heard {
  // The upload's record, and which of how many parts the call is for.
  final class Of(val entity: String, val key: Object, val role: String, val index: Int, val count: Long)
}
