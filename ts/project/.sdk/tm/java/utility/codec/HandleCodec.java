package JAVAPACKAGE.utility.codec;

import java.io.InputStream;
import java.util.LinkedHashMap;
import java.util.Map;

import JAVAPACKAGE.core.BinaryDelegate;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;

/** An entity's named bytes, reached through its binary(slot). */
public final class HandleCodec {

  private static final String RAW_BODY = "$body";

  private HandleCodec() {}

  /**
   * A slot the entity component derived from the model: the action whose
   * points move its bytes ("" for the entity's own), and the operations that
   * read and write them (null where the slot has none).
   */
  public record SlotDef(String action, String read, String write) {}

  /**
   * Each call is one run of the entity's own operation on the slot's point.
   * In core only whole, in-memory bodies move; with the binary feature
   * active, every call is the feature's.
   */
  public static final class BinaryHandle {

    private final SdkEntity entity;
    private final Context entctx;
    private final String slot;
    private final SlotDef def;

    public BinaryHandle(SdkEntity entity, Context entctx, Map<String, SlotDef> slots,
        String slot) {
      this.entity = entity;
      this.entctx = entctx;
      this.slot = slot == null ? "" : slot;
      this.def = slots.get(this.slot);
    }

    public String name() {
      return this.slot;
    }

    public byte[] bytes() {
      return bytes(null, null);
    }

    public byte[] bytes(Map<String, Object> opts) {
      return bytes(opts, null);
    }

    // The whole body, or one range of it, within maxBuffer.
    public byte[] bytes(Map<String, Object> opts, Map<String, Object> ctrl) {
      BinaryDelegate.Call call = call("read");
      BinaryDelegate feature = feature(null);
      if (feature != null) {
        return feature.bytes(call, opts, ctrl);
      }
      if (opts != null && opts.get("range") != null) {
        throw inactive("read a range");
      }
      Map<String, Object> transfer = transfer("read");
      call.run(call.select(), withTransfer(ctrl, transfer));
      Object bytes = transfer.get("bytes");
      return bytes instanceof byte[] ? (byte[]) bytes : new byte[0];
    }

    public SdkEntity put(Object source) {
      return put(source, null, null);
    }

    public SdkEntity put(Object source, Map<String, Object> opts) {
      return put(source, opts, null);
    }

    // Sends a source as the slot's body; resolves to the entity.
    public SdkEntity put(Object source, Map<String, Object> opts, Map<String, Object> ctrl) {
      BinaryDelegate.Call call = call("write");
      BinaryDelegate feature = feature(null);
      if (feature != null) {
        feature.put(call, source, opts, ctrl);
        return this.entity;
      }
      Map<String, Object> data = new LinkedHashMap<>(call.select());
      data.put(RAW_BODY, source);
      call.run(data, withTransfer(ctrl, transfer("write")));
      return this.entity;
    }

    public InputStream stream() {
      return stream(null, null);
    }

    // The body as it arrives, at constant memory.
    public InputStream stream(Map<String, Object> opts, Map<String, Object> ctrl) {
      BinaryDelegate.Call call = call("read");
      return feature("stream").stream(call, opts, ctrl);
    }

    public InputStream open() {
      return open(null, null);
    }

    public InputStream open(Map<String, Object> opts, Map<String, Object> ctrl) {
      BinaryDelegate.Call call = call("read");
      return feature("open").stream(call, opts, ctrl);
    }

    public SdkEntity pipe(Object sink) {
      return pipe(sink, null, null);
    }

    // The body copied into an OutputStream or a Consumer of byte[]; resolves to the entity.
    public SdkEntity pipe(Object sink, Map<String, Object> opts, Map<String, Object> ctrl) {
      BinaryDelegate.Call call = call("read");
      feature("pipe").pipe(call, sink, opts, ctrl);
      return this.entity;
    }

    public SdkEntity save(Object path) {
      return save(path, null, null);
    }

    public SdkEntity save(Object path, Map<String, Object> opts) {
      return save(path, opts, null);
    }

    // The body written to the caller's path (a String or a Path); resolves to the entity.
    public SdkEntity save(Object path, Map<String, Object> opts, Map<String, Object> ctrl) {
      BinaryDelegate.Call call = call("read");
      feature("save").save(call, path, opts, ctrl);
      return this.entity;
    }

    public SdkEntity saveInto(Object dir) {
      return saveInto(dir, null, null);
    }

    public SdkEntity saveInto(Object dir, Map<String, Object> opts) {
      return saveInto(dir, opts, null);
    }

    // Under the server's name, once made safe; resolves to the entity.
    public SdkEntity saveInto(Object dir, Map<String, Object> opts, Map<String, Object> ctrl) {
      BinaryDelegate.Call call = call("read");
      feature("saveInto").saveInto(call, dir, opts, ctrl);
      return this.entity;
    }

    // What the server said of the last completed transfer of this slot.
    public Map<String, Object> info() {
      if (this.def == null) {
        throw error("binary_slot_unknown", "Entity \"" + this.entity.getName()
            + "\" has no binary slot \"" + this.slot + "\".");
      }
      BinaryDelegate feature = feature(null);
      return feature == null ? null : feature.info(this.entity, this.slot);
    }

    // The resume token of this slot's last download kept partial, if any.
    public Map<String, Object> token() {
      if (this.def == null) {
        throw error("binary_slot_unknown", "Entity \"" + this.entity.getName()
            + "\" has no binary slot \"" + this.slot + "\".");
      }
      BinaryDelegate feature = feature(null);
      return feature == null ? null : feature.token(this.entity, this.slot);
    }

    private BinaryDelegate feature(String what) {
      BinaryDelegate feature = this.entctx == null || this.entctx.client == null ? null
          : this.entctx.client.binaryFeature();
      if (feature == null && what != null) {
        throw inactive(what);
      }
      return feature;
    }

    private BinaryDelegate.Call call(String way) {
      SlotDef found = direction(way);
      Map<String, Object> select = new LinkedHashMap<>();
      if (!"".equals(found.action())) {
        select.put("$action", found.action());
      }
      return new BinaryDelegate.Call(this.entity, this.entctx, this.slot,
          "read".equals(way) ? found.read() : found.write(), select, way);
    }

    private Map<String, Object> transfer(String way) {
      Map<String, Object> transfer = new LinkedHashMap<>();
      transfer.put("slot", this.slot);
      transfer.put("direction", way);
      return transfer;
    }

    private static Map<String, Object> withTransfer(Map<String, Object> ctrl,
        Map<String, Object> transfer) {
      Map<String, Object> out = new LinkedHashMap<>();
      if (ctrl != null) {
        out.putAll(ctrl);
      }
      out.put("transfer", transfer);
      return out;
    }

    private SlotDef direction(String way) {
      if (this.def == null) {
        throw error("binary_slot_unknown", "Entity \"" + this.entity.getName()
            + "\" has no binary slot \"" + this.slot + "\".");
      }
      if (("read".equals(way) ? this.def.read() : this.def.write()) == null) {
        throw error("binary_slot_direction", "The binary slot \"" + this.slot
            + "\" of entity \"" + this.entity.getName() + "\" cannot be "
            + ("read".equals(way) ? "read" : "written") + ".");
      }
      return this.def;
    }

    private SdkError inactive(String what) {
      return error("binary_feature_inactive", "The binary slot \"" + this.slot
          + "\" of entity \"" + this.entity.getName() + "\" cannot " + what
          + " without the binary feature; in core it answers bytes() and put().");
    }

    private SdkError error(String code, String msg) {
      return this.entctx == null ? new SdkError(code, msg, null)
          : this.entctx.makeError(code, msg);
    }
  }
}
