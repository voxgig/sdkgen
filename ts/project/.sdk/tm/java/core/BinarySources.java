package JAVAPACKAGE.core;

import java.util.Map;

/**
 * A client's source constructors. bytes() is core; stream() and path()
 * belong to a plugin of the binary feature, reached through the client while
 * it is active.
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

  private BinarySourceBase make(String plugin, String kind, Object given,
      Map<String, Object> opts) {
    BinaryDelegate feature = this.client == null ? null : this.client.binaryFeature();
    BinaryDelegate.SourceMaker maker = feature == null ? null : feature.source(kind);
    Context root = this.client == null ? null : this.client.getRootCtx();
    if (maker == null) {
      String msg = "client.binary." + kind + "() needs the binary feature's " + plugin
          + ", which this SDK does not have active.";
      throw root == null ? new SdkError("binary_feature_inactive", msg, null)
          : root.makeError("binary_feature_inactive", msg);
    }
    return maker.make(root, given, opts);
  }
}
