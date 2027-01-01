package KOTLINPACKAGE.core

/**
 * What a call is to the upload in parts that makes it, which the mock of test
 * mode reads, whether its request went out, and what it was answered.
 */
class Heard {

  /** The upload's record, and which of how many parts the call is for. */
  class Of(val entity: String, val key: Any?, val role: String, val index: Int, val count: Long)

  var of: Of? = null

  var sent: Boolean = false

  var status: Int = -1

  var record: Any? = null

  var headers: Map<String, String>? = null
}
