package KOTLINPACKAGE.core

/**
 * A client's source constructors. bytes() is core; stream() and path()
 * belong to a plugin of the binary feature, reached through the client while
 * it is active.
 */
class BinarySources(private val client: SdkClient?) {

  fun bytes(data: Any?, name: String? = null, type: String? = null): BinarySource =
    BinarySource(BinarySource.toBytes(data), name, type)

  fun bytes(data: Any?, opts: Map<String, Any?>?): BinarySource =
    bytes(data, opts?.get("name") as? String, opts?.get("type") as? String)

  /** An InputStream, or an Iterable, Iterator or Sequence of ByteArray or String, read once. */
  fun stream(stream: Any?, opts: Map<String, Any?>? = null): BinarySourceBase =
    make("stream plugin", "stream", stream, opts)

  /** A path the caller names in code: a String or a Path. */
  fun path(path: Any?, opts: Map<String, Any?>? = null): BinarySourceBase =
    make("fs plugin", "path", path, opts)

  private fun make(plugin: String, kind: String, given: Any?, opts: Map<String, Any?>?):
    BinarySourceBase {
    val root = this.client?.getRootCtx()
    val maker = this.client?.binaryFeature?.source(kind)
    if (maker == null || root == null) {
      val msg = "client.binary.$kind() needs the binary feature's $plugin, which this SDK " +
        "does not have active."
      throw root?.makeError("binary_feature_inactive", msg)
        ?: SdkError("binary_feature_inactive", msg, null)
    }
    return maker(root, given, opts)
  }
}
