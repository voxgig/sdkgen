package JAVAPACKAGE.core;

import java.util.LinkedHashMap;
import java.util.Map;

import JAVAPACKAGE.utility.OpKey;

/**
 * The active binary feature, as a client holds it: every handle call is
 * delegated to it, and the client's source constructors beyond bytes ask it.
 */
public interface BinaryDelegate {

  /** A file at a link as the feature knows it. Its URL is a secret. */
  interface Far extends BinaryFar {
    String url();
  }

  /**
   * One handle call: the entity or the file at a link, its slot, the operation
   * and its selector. `filed` is set where a link moves the bytes, and names
   * the call that would move them directly; `parts` marks one of an upload in
   * parts.
   */
  record Call(SdkEntity entity, Far far, Context entctx, String slot, String op,
      Map<String, Object> select, String direction, OpKey.Filed filed, boolean parts) {

    public Call(SdkEntity entity, Context entctx, String slot, String op,
        Map<String, Object> select, String direction) {
      this(entity, null, entctx, slot, op, select, direction, null, false);
    }

    /** Whose bytes the call moves, and what is kept of them is kept for. */
    public Object owner() {
      return this.far == null ? this.entity : this.far;
    }

    public String name() {
      return this.far == null ? this.entity.getName() : "link";
    }

    public Object match() {
      return this.far == null ? this.entity.match() : new LinkedHashMap<String, Object>();
    }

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
      case "list": return entity.list(arg, ctrl);
      case "create": return entity.create(arg, ctrl);
      case "update": return entity.update(arg, ctrl);
      case "remove": return entity.remove(arg, ctrl);
      default: return entity.patch(arg, ctrl);
    }
  }

  @FunctionalInterface
  interface SourceMaker {
    BinarySourceBase make(Context ctx, Object given, Map<String, Object> opts);
  }

  /** The constructor of an active plugin's source kind, or null. */
  SourceMaker source(String kind);

  /** Files at a caller's own links, and the end of an upload session. */
  interface Links {
    BinaryFar source(Context ctx, Object url, Map<String, Object> opts);

    void abort(Context ctx, Object token, Map<String, Object> ctrl);
  }

  /** The active plugin that moves files by links, or null. */
  Links links();

  /** What plays a session dialect's far end in the mock, or null where none speaks it at a link. */
  BinaryMock.SessionFar spoken(Object dialect);

  /** What plays the far end of uploads in parts there, or null. */
  BinaryMock.PartsFar parts();

  byte[] bytes(Call call, Map<String, Object> opts, Map<String, Object> ctrl);

  java.io.InputStream stream(Call call, Map<String, Object> opts, Map<String, Object> ctrl);

  Object pipe(Call call, Object sink, Map<String, Object> opts, Map<String, Object> ctrl);

  Object save(Call call, Object path, Map<String, Object> opts, Map<String, Object> ctrl);

  Object saveInto(Call call, Object dir, Map<String, Object> opts, Map<String, Object> ctrl);

  Object put(Call call, Object source, Map<String, Object> opts, Map<String, Object> ctrl);

  /** Where a slot's bytes move, as its link states it; none of them moves. */
  Map<String, Object> link(Call call, Map<String, Object> opts, Map<String, Object> ctrl);

  Map<String, Object> info(Object entity, String slot);

  /** What resumes the slot's last partial download or session upload, or null. */
  Map<String, Object> token(Object entity, String slot);

  /** An entity whose model declares an upload session. */
  interface SessionEntity {
    /** A new instance of another entity whose operation the upload runs, or null. */
    default SdkEntity sessionEntity(String name) {
      return null;
    }
  }

  /** An upload session entity's send(), token() and resume(). */
  interface Session {
    Object send(Object source, Map<String, Object> opts, Map<String, Object> ctrl);

    Map<String, Object> token();

    SdkEntity resume(Object token);
  }

  /** The driver of one upload session entity instance. */
  Session session(SdkEntity entity, Context entctx, Map<String, Object> def);
}
