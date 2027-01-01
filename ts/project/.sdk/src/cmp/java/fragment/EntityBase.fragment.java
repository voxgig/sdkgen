package JAVAPACKAGE.entity;

import java.util.ArrayList;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.NoSuchElementException;
import java.util.Spliterator;
import java.util.Spliterators;
import java.util.function.BooleanSupplier;
import java.util.stream.Stream;
import java.util.stream.StreamSupport;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.struct.Struct;

/**
 * Shared entity runtime for the ProjectName SDK: accreting data/match
 * state, the entity context, and the operation pipeline (runOp) with its
 * feature hooks. Generated entity classes extend this.
 */
@SuppressWarnings({"unchecked"})
public abstract class EntityBase implements SdkEntity {

  protected String name = "";
  protected SdkClient client;
  protected Utility utility;
  protected Map<String, Object> entopts;
  protected Object data = new LinkedHashMap<String, Object>();
  protected Map<String, Object> match = new LinkedHashMap<>();
  protected Context entctx;

  // Every operation resolves to the entity; a remove additionally marks it
  // deleted. The instance KEEPS the data it held — a caller can still read
  // what was deleted — but it is no longer a live record.
  private boolean deleted = false;

  public void markDeleted() {
    this.deleted = true;
  }

  public boolean deleted() {
    return this.deleted;
  }


  // `active` is the one entity option; any other member of the accessor's
  // argument starts the match, so `client.Moon(Map.of("planet_id", ...))` names the parent.
  protected EntityBase(String name, SdkClient client, Map<String, Object> entarg) {
    Map<String, Object> entopts = new LinkedHashMap<>();
    Map<String, Object> start = new LinkedHashMap<>();
    if (entarg != null) {
      for (Map.Entry<String, Object> e : entarg.entrySet()) {
        if ("active".equals(e.getKey())) {
          entopts.put(e.getKey(), e.getValue());
        }
        else {
          start.put(e.getKey(), e.getValue());
        }
      }
    }
    Map<String, Object> cloned = Helpers.toMapAny(Struct.clone(start));
    this.match = cloned == null ? start : cloned;
    if (!entopts.containsKey("active")) {
      entopts.put("active", true);
    }
    else if (Boolean.FALSE.equals(entopts.get("active"))) {
      // keep false
    }
    else {
      entopts.put("active", true);
    }

    this.name = name;
    this.client = client;
    // The client's own utility, as every context of the client holds it.
    this.utility = client.getRootCtx().utility;
    this.entopts = entopts;

    Map<String, Object> ctxmap = new LinkedHashMap<>();
    ctxmap.put("entity", this);
    ctxmap.put("entopts", entopts);
    this.entctx = this.utility.makeContext.apply(ctxmap, client.getRootCtx());

    this.utility.featureHook.apply(this.entctx, "PostConstructEntity");
  }

  @Override
  public String getName() {
    return this.name;
  }

  @Override
  public Object data(Object... args) {
    if (args.length > 0 && args[0] != null) {
      String held = JAVAPACKAGE.utility.Binary.sourceIn(args[0]);
      if (held != null) {
        throw this.entctx.makeError("binary_source_refused", "A binary source was passed to "
            + "data() in \"" + held + "\": a record never holds one. Send it with the "
            + "operation that declares the field, or with entity.binary(slot).put().");
      }
      Object cloned = Struct.clone(args[0]);
      Map<String, Object> d = Helpers.toMapAny(cloned);
      this.data = d == null ? cloned : d;
      this.utility.featureHook.apply(this.entctx, "SetData");
    }

    this.utility.featureHook.apply(this.entctx, "GetData");
    return Struct.clone(this.data);
  }

  @Override
  public Object heldData() {
    return this.data;
  }

  @Override
  public Object heldMatch() {
    return this.match;
  }

  @Override
  public void hold(Object data, Object match) {
    this.data = data;
    this.match = match instanceof Map ? (Map<String, Object>) match : new LinkedHashMap<>();
  }

  @Override
  public Object match(Object... args) {
    if (args.length > 0 && args[0] != null) {
      Map<String, Object> m = Helpers.toMapAny(Struct.clone(args[0]));
      this.match = m == null ? new LinkedHashMap<>() : m;
      this.utility.featureHook.apply(this.entctx, "SetMatch");
    }

    this.utility.featureHook.apply(this.entctx, "GetMatch");
    return Struct.clone(this.match);
  }

  // runOp drives one operation through the pipeline: for each stage the
  // feature hook fires, then the stage runs; a failing stage routes
  // through makeError (which throws, or returns fallback data when
  // ctrl.throw is false).
  protected Object runOp(Context ctx, Runnable postDone) {
    Utility utility = this.utility;
    boolean predone = false;

    try {
// #PrePoint-Hook

      Object point = utility.makePoint.apply(ctx);
      ctx.out.put("point", point);

// #PreSpec-Hook

      Object spec = utility.makeSpec.apply(ctx);
      ctx.out.put("spec", spec);

// #PreRequest-Hook

      Object request = utility.makeRequest.apply(ctx);
      ctx.out.put("request", request);

// #PreResponse-Hook

      Object response = utility.makeResponse.apply(ctx);
      ctx.out.put("response", response);

// #PreResult-Hook

      Object result = utility.makeResult.apply(ctx);
      ctx.out.put("result", result);

      predone = true;
// #PreDone-Hook

      postDone.run();

      Object out = utility.done.apply(ctx);

      // An operation resolves to the ENTITY, not the raw data. Entities are
      // stateful: postDone has just absorbed resdata/resmatch into this
      // instance, and the caller reaches the record through data(). Two
      // structural exceptions: `list` resolves to the ARRAY of entity
      // instances makeResult built, and a failed op with throwing disabled
      // hands back the error payload unchanged. A remove additionally marks
      // the entity deleted; it KEEPS its data, so a caller can still read
      // what was removed.
      String opname = ctx.op == null ? null : ctx.op.name;

      if (ctx.result != null && ctx.result.ok && !"list".equals(opname)) {
        if ("remove".equals(opname)) {
          this.markDeleted();
        }
        return this;
      }

      return out;
    }
    catch (RuntimeException err) {
      return unexpected(ctx, err);
    }
    finally {
      // A refusal, a failed step or a throw left before PreDone.
      if (!predone) {
        lateDone(ctx);
      }
    }
  }

  // PreDone on an exit that left before it. What the hook throws leaves
  // cleaned, in place of the error already on its way out.
  private void lateDone(Context ctx) {
    try {
      this.utility.featureHook.apply(ctx, "PreDone");
    }
    catch (RuntimeException err) {
      if (!Boolean.FALSE.equals(ctx.ctrl.throwing)) {
        throw cleanError(ctx, err);
      }
    }
  }

  // The catch path. An error already finalised by makeError (e.g. via done)
  // must not be wrapped a second time.
  private Object unexpected(Context ctx, RuntimeException err) {
    if (err == ctx.ctrl.err) {
      throw err;
    }
    try {
      return this.utility.makeError.apply(ctx, err);
    }
    catch (RuntimeException thrown) {
      throw thrown == ctx.ctrl.err ? thrown : cleanError(ctx, thrown);
    }
  }

  // makeError fires PreUnexpected; an error a hook throws there escapes it,
  // even under throw false, so it is cleaned here.
  private RuntimeException cleanError(Context ctx, RuntimeException err) {
    Object cleaned = this.utility.clean.apply(ctx, err);
    return cleaned instanceof RuntimeException ? (RuntimeException) cleaned : err;
  }

  /**
   * Streaming operations. Runs `action` through the full pipeline and
   * returns a Stream over result items, so the streaming feature's
   * incremental output, when that feature is active, is reachable from a
   * generated entity (a normal op call materialises the whole result).
   * `callopts` parameterises the call:
   *   - inbound (download): iterate the yielded items/chunks (from the
   *     streaming feature when active, else the materialised items);
   *   - callopts["ctrl"] threads pipeline control and callopts["signal"] (a
   *     BooleanSupplier that returns true when aborted) is honoured between
   *     yields.
   */
  public Stream<Object> stream(
      String action, Map<String, Object> args, Map<String, Object> callopts) {
    Utility utility = this.utility;

    if (callopts == null) {
      callopts = new LinkedHashMap<>();
    }

    Object signalObj = callopts.get("signal");
    final BooleanSupplier signal =
        signalObj instanceof BooleanSupplier ? (BooleanSupplier) signalObj : null;

    // A copy: the caller's ctrl gains no key, and explain stays its own record.
    Map<String, Object> ctrl = new LinkedHashMap<>();
    Map<String, Object> callerCtrl = Helpers.toMapAny(callopts.get("ctrl"));
    if (callerCtrl != null) {
      ctrl.putAll(callerCtrl);
    }
    ctrl.put("stream", callopts);

    Map<String, Object> ctxmap = new LinkedHashMap<>();
    ctxmap.put("opname", action);
    ctxmap.put("ctrl", ctrl);
    ctxmap.put("match", this.match);
    ctxmap.put("data", this.data);
    if (args != null) {
      ctxmap.putAll(args);
    }

    Context ctx = this.utility.makeContext.apply(ctxmap, this.entctx);

    // Run the same pipeline the op methods run.
    Object materialised = runOp(ctx, () -> {});

    // Inbound: prefer the streaming feature's incremental iterator; else fall
    // back to the materialised items so `stream` always yields.
    Iterator<Object> source = null;
    if (ctx.result != null && ctx.result.stream != null) {
      try {
        source = ctx.result.stream.get();
      }
      catch (RuntimeException err) {
        unexpected(ctx, err);
      }
    }
    else {
      List<Object> items;
      if (materialised instanceof List) {
        items = (List<Object>) materialised;
      }
      else if (materialised == null) {
        items = new ArrayList<>();
      }
      else {
        items = new ArrayList<>();
        items.add(materialised);
      }
      source = items.iterator();
    }

    // The caller iterates after runOp has returned, so a failing source takes
    // the catch path here. Both source calls sit in hasNext: under throw
    // false the stream then ends rather than failing in next.
    final Iterator<Object> src = source;
    Iterator<Object> guarded = new Iterator<Object>() {
      private boolean ended = src == null;
      private boolean ready = false;
      private Object item;

      @Override
      public boolean hasNext() {
        if (ended || (signal != null && signal.getAsBoolean())) {
          return false;
        }
        if (!ready) {
          try {
            ready = src.hasNext();
            ended = !ready;
            item = ready ? src.next() : null;
          }
          catch (RuntimeException err) {
            ended = true;
            ready = false;
            unexpected(ctx, err);
          }
        }
        return ready;
      }

      @Override
      public Object next() {
        if (!hasNext()) {
          throw new NoSuchElementException();
        }
        ready = false;
        return item;
      }
    };

    return StreamSupport.stream(
        Spliterators.spliteratorUnknownSize(guarded, Spliterator.ORDERED), false);
  }
}
