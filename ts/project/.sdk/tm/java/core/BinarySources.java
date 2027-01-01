package JAVAPACKAGE.core;

import java.util.Map;

/**
 * A client's source constructors, the file at a link, and the end of an upload
 * session. bytes() is core; the others belong to a plugin of the binary
 * feature, reached through the client while it is active.
 */
public final class BinarySources {

  private final SdkClient client;

  public BinarySources(SdkClient client) {
    this.client = client;
  }

  public BinarySource bytes(Object data) {
    return bytes(data, null, null);
  }

  public BinarySource bytes(Object data, String name, String type) {
    return new BinarySource(BinarySource.toBytes(data), name, type);
  }

  public BinarySource bytes(Object data, Map<String, Object> opts) {
    Object name = opts == null ? null : opts.get("name");
    Object type = opts == null ? null : opts.get("type");
    return bytes(data, name instanceof String ? (String) name : null,
        type instanceof String ? (String) type : null);
  }

  /** An InputStream, or an Iterable or Iterator of byte[] or String, read once. */
  public BinarySourceBase stream(Object stream) {
    return stream(stream, null);
  }

  public BinarySourceBase stream(Object stream, Map<String, Object> opts) {
    return make("stream plugin", "stream", stream, opts);
  }

  /** A path the caller names in code: a String or a Path. */
  public BinarySourceBase path(Object path) {
    return path(path, null);
  }

  public BinarySourceBase path(Object path, Map<String, Object> opts) {
    return make("fs plugin", "path", path, opts);
  }

  /** The file at a URL the caller holds: a String or a URI. */
  public BinaryFar link(Object url) {
    return link(url, null);
  }

  public BinaryFar link(Object url, Map<String, Object> opts) {
    return links("link").source(root(), url, opts);
  }

  /** Ends the upload session that a slot's token names, with what it holds. */
  public void abort(Object token) {
    abort(token, null);
  }

  public void abort(Object token, Map<String, Object> ctrl) {
    links("abort").abort(root(), token, ctrl);
  }

  private BinarySourceBase make(String plugin, String kind, Object given,
      Map<String, Object> opts) {
    BinaryDelegate feature = feature();
    BinaryDelegate.SourceMaker maker = feature == null ? null : feature.source(kind);
    if (maker == null) {
      throw inactive(kind, plugin);
    }
    return maker.make(root(), given, opts);
  }

  private BinaryDelegate.Links links(String kind) {
    BinaryDelegate feature = feature();
    BinaryDelegate.Links links = feature == null ? null : feature.links();
    if (links == null) {
      throw inactive(kind, "indirect plugin");
    }
    return links;
  }

  private BinaryDelegate feature() {
    return this.client == null ? null : this.client.binaryFeature();
  }

  private Context root() {
    return this.client == null ? null : this.client.getRootCtx();
  }

  private SdkError inactive(String kind, String plugin) {
    Context root = root();
    String msg = "client.binary." + kind + "() needs the binary feature's " + plugin
        + ", which this SDK does not have active.";
    return root == null ? new SdkError("binary_feature_inactive", msg, null)
        : root.makeError("binary_feature_inactive", msg);
  }
}
