package JAVAPACKAGE.core;

import java.util.Map;

/**
 * The active binary feature, as a client holds it: every handle call is
 * delegated to it, and the client's source constructors beyond bytes ask it.
 */
public interface BinaryDelegate {

  /** One handle call: the entity, its slot, the operation and its selector. */
  record Call(SdkEntity entity, Context entctx, String slot, String op,
      Map<String, Object> select, String direction) {

    /** One run of the entity's own operation for this call. */
    public Object run(Map<String, Object> arg, Map<String, Object> ctrl) {
      return BinaryDelegate.run(this.entity, this.op, arg, ctrl);
    }
  }

  /** One run of an entity's operation by its name. */
  static Object run(SdkEntity entity, String op, Map<String, Object> arg,
      Map<String, Object> ctrl) {
    switch (op) {
      case "load": return entity.load(arg, ctrl);
      case "create": return entity.create(arg, ctrl);
      case "update": return entity.update(arg, ctrl);
      default: return entity.patch(arg, ctrl);
    }
  }

  @FunctionalInterface
  interface SourceMaker {
    BinarySourceBase make(Context ctx, Object given, Map<String, Object> opts);
  }

  /** The constructor of an active plugin's source kind, or null. */
  SourceMaker source(String kind);

  byte[] bytes(Call call, Map<String, Object> opts, Map<String, Object> ctrl);

  java.io.InputStream stream(Call call, Map<String, Object> opts, Map<String, Object> ctrl);

  Object pipe(Call call, Object sink, Map<String, Object> opts, Map<String, Object> ctrl);

  Object save(Call call, Object path, Map<String, Object> opts, Map<String, Object> ctrl);

  Object saveInto(Call call, Object dir, Map<String, Object> opts, Map<String, Object> ctrl);

  Object put(Call call, Object source, Map<String, Object> opts, Map<String, Object> ctrl);

  Map<String, Object> info(Object entity, String slot);

  /** The resume token of the slot's last kept partial, or null. */
  Map<String, Object> token(Object entity, String slot);

  /** An entity whose model declares an upload session. */
  interface SessionEntity {}

  /** An upload session entity's send(), token() and resume(). */
  interface Session {
    Object send(Object source, Map<String, Object> opts, Map<String, Object> ctrl);

    Map<String, Object> token();

    SdkEntity resume(Object token);
  }

  /** The driver of one upload session entity instance. */
  Session session(SdkEntity entity, Context entctx, Map<String, Object> def);
}
