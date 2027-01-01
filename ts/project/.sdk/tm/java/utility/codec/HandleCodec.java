package JAVAPACKAGE.utility.codec;

import java.io.InputStream;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import JAVAPACKAGE.core.BinaryDelegate;
import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.Binary;
import JAVAPACKAGE.utility.OpKey;

/** An entity's named bytes, reached through its binary(slot). */
public final class HandleCodec {

  private static final String RAW_BODY = "$body";

  private HandleCodec() {}

  /**
   * The operation that hands out a link to a slot's bytes. `session` names the
   * kinds of upload session that the link to a write can open, null for none.
   */
  public record LinkDef(String op, String action, List<String> session) {}

  /**
   * A slot the entity component derived from the model: the action whose
   * points move its bytes ("" for the entity's own), the operations that read
   * and write them (null where the slot has none), the most bytes that write
   * takes, and, by direction, the links to them.
   */
  public record SlotDef(String action, String read, String write, Long max,
      Map<String, LinkDef> link) {

    public SlotDef(String action, String read, String write) {
      this(action, read, write, null, Map.of());
    }

    String op(String way) {
      return "read".equals(way) ? this.read : this.write;
    }
  }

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

    // Sends a source as the slot's body, or the rest of it to the upload session
    // of the token given as `resume`; resolves to the entity.
    public SdkEntity put(Object source, Map<String, Object> opts, Map<String, Object> ctrl) {
      BinaryDelegate.Call call = opts == null || opts.get("resume") == null
          ? call("write", source, opts) : resumed();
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

    public Map<String, Object> link(String way) {
      return link(way, null, null);
    }

    public Map<String, Object> link(String way, Map<String, Object> opts) {
      return link(way, opts, null);
    }

    // Where the slot's bytes move, for a caller that moves them itself: a
    // capability, so a secret. The entity's record is left as it is.
    public Map<String, Object> link(String way, Map<String, Object> opts,
        Map<String, Object> ctrl) {
      BinaryDelegate.Call call = linked(way);
      return feature(null).link(call, opts, ctrl);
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
      known();
      BinaryDelegate feature = feature(null);
      return feature == null ? null : feature.info(this.entity, this.slot);
    }

    // What resumes this slot's last partial download or session upload: a secret.
    public Map<String, Object> token() {
      known();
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
      return call(way, null, null);
    }

    private BinaryDelegate.Call call(String way, Object source, Map<String, Object> opts) {
      SlotDef def = known();
      if (def.link().get(way) != null && (def.op(way) == null || over(def, source, opts))) {
        return linked(way);
      }
      if (def.op(way) == null) {
        throw refused(way, ".");
      }
      return of(way, def.op(way), def.action(), null);
    }

    private BinaryDelegate.Call resumed() {
      SlotDef def = known();
      LinkDef link = def.link().get("write");
      if ((link == null || link.session() == null) && (def.write() != null || link != null)) {
        throw error("binary_resume_invalid", "The binary slot \"" + this.slot + "\" of entity \""
            + this.entity.getName() + "\" is not written in an upload session, so no token "
            + "resumes a write of it.");
      }
      return linked("write");
    }

    // More than the direct write takes, which goes by the link where this SDK can.
    private boolean over(SlotDef def, Object source, Map<String, Object> opts) {
      if (def.max() == null) {
        return false;
      }
      BinarySourceBase given = Binary.asSource(source);
      LinkDef link = def.link().get("write");
      Object size = given != null && 0 <= given.size() ? (Object) given.size()
          : link == null || link.session() == null || opts == null ? null : opts.get("size");
      return size instanceof Number && def.max() < ((Number) size).doubleValue() && links();
    }

    private boolean links() {
      BinaryDelegate feature = feature(null);
      return feature != null && feature.links() != null;
    }

    // The call that gets the slot's link, filed as the one it stands for.
    private BinaryDelegate.Call linked(String way) {
      SlotDef def = known();
      LinkDef link = way == null ? null : def.link().get(way);
      if (link == null) {
        throw refused(way, " by a link.");
      }
      if (!links()) {
        throw unlinked(way);
      }
      String writes = List.of("create", "update", "patch").contains(link.op()) ? link.op()
          : "update";
      return of(way, link.op(), link.action(), new OpKey.Filed(
          def.op(way) != null ? def.op(way) : "read".equals(way) ? "load" : writes, this.slot));
    }

    private BinaryDelegate.Call of(String way, String op, String action, OpKey.Filed filed) {
      Map<String, Object> select = new LinkedHashMap<>();
      if (action != null && !action.isEmpty()) {
        select.put("$action", action);
      }
      return new BinaryDelegate.Call(this.entity, null, this.entctx, this.slot, op, select, way,
          filed, false);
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

    private SlotDef known() {
      if (this.def == null) {
        throw error("binary_slot_unknown", "Entity \"" + this.entity.getName()
            + "\" has no binary slot \"" + this.slot + "\".");
      }
      return this.def;
    }

    private SdkError refused(String way, String why) {
      return error("binary_slot_direction", "The binary slot \"" + this.slot
          + "\" of entity \"" + this.entity.getName() + "\" cannot be "
          + ("read".equals(way) ? "read" : "written") + why);
    }

    private SdkError unlinked(String way) {
      return error("binary_feature_inactive", "The binary slot \"" + this.slot
          + "\" of entity \"" + this.entity.getName() + "\" is "
          + ("read".equals(way) ? "read" : "written") + " by a link: that needs the binary "
          + "feature's indirect plugin, which this SDK does not have active.");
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
