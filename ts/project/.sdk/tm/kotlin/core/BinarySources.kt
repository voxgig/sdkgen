package KOTLINPACKAGE.core

/**
 * A client's source constructors, the file at a link, and the end of an upload
 * session. bytes() is core; the others belong to a plugin of the binary
 * feature, reached through the client while it is active.
 */
class BinarySources(private val client: SdkClient?) {

  fun bytes(data: Any?, name: String? = null, type: String? = null): BinarySource =
    BinarySource(BinarySource.toBytes(data), name, type)

  fun bytes(data: Any?, opts: Map<String, Any?>?): BinarySource =
    bytes(data, opts?.get("name") as? String, opts?.get("type") as? String)

  /** An InputStream, or an Iterable, Iterator or Sequence of ByteArray or String, read once. */
  fun stream(stream: Any?, opts: Map<String, Any?>? = null): BinarySourceBase =
    made("stream", "stream plugin") { it.source("stream") }(root(), stream, opts)

  /** A path the caller names in code: a String or a Path. */
  fun path(path: Any?, opts: Map<String, Any?>? = null): BinarySourceBase =
    made("path", "fs plugin") { it.source("path") }(root(), path, opts)

  /** The file at a URL the caller holds: a String or a URI. */
  fun link(url: Any?, opts: Map<String, Any?>? = null): BinaryFar =
    made("link", "indirect plugin") { it.links() }.source(root(), url, opts)

  /** Ends the upload session that a slot's token names, with what it holds. */
  fun abort(token: Any?, ctrl: Map<String, Any?>? = null) =
    made("abort", "indirect plugin") { it.links() }.abort(root(), token, ctrl)

  private fun root(): Context = this.client!!.getRootCtx()

  private fun <T : Any> made(kind: String, plugin: String, from: (BinaryDelegate) -> T?): T {
    this.client?.binaryFeature?.let(from)?.let { return it }
    val msg = "client.binary.$kind() needs the binary feature's $plugin, which this SDK " +
      "does not have active."
    throw this.client?.getRootCtx()?.makeError("binary_feature_inactive", msg)
      ?: SdkError("binary_feature_inactive", msg, null)
  }
}
