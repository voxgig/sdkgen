package JAVAPACKAGE.feature;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.function.Consumer;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.SdkClient;

// Request/response capture for debugging: a bounded ring buffer (`max`) of
// per-operation traces, cleaned whole, with header names in `redact` masked
// on top. With `trace` on, each entry also holds the context, the spec and
// the fetch definition, by step. `onEntry` receives each finished entry.
@SuppressWarnings({"unchecked"})
public class DebugFeature extends BaseFeature {

  private SdkClient client;
  private Map<String, Object> options;

  // Activity tracking (mirrors the ts client._debug record).
  private final Object lock = new Object();
  public List<Map<String, Object>> entries = new ArrayList<>();

  private static final String DEBUG_ENTRY_KEY = "debug_entry";

  public DebugFeature() {
    super("debug", "0.0.1", true);
  }

  @Override
  public void init(Context ctx, Map<String, Object> options) {
    this.client = ctx.client;
    this.options = options;
    this.active = FeatureOptions.foptBool(options, "active", false);
  }

  // A trace opens the entry with the call, so a call that stops before its
  // request is recorded too.
  @Override
  public void prePoint(Context ctx) {
    if (!this.active || !tracing()) {
      return;
    }
    Map<String, Object> trace = Helpers.toMapAny(open(ctx).get("trace"));
    if (trace != null) {
      trace.put("context", context(ctx));
    }
  }

  @Override
  public void preRequest(Context ctx) {
    if (!this.active) {
      return;
    }

    Map<String, Object> entry = open(ctx);
    if (ctx.spec != null) {
      entry.put("method", ctx.spec.method);
      if (!"".equals(ctx.spec.url)) {
        entry.put("url", ctx.spec.url);
      }
      else {
        entry.put("url", ctx.spec.path);
      }
      Map<String, Object> headers = redact(ctx, ctx.spec.headers);
      entry.put("headers", headers);

      // Copied now: a later hook adds to the live spec.
      Map<String, Object> trace = Helpers.toMapAny(entry.get("trace"));
      if (trace != null) {
        Map<String, Object> spec = new LinkedHashMap<>();
        spec.put("method", ctx.spec.method);
        if (!"".equals(ctx.spec.url)) {
          spec.put("url", ctx.spec.url);
        }
        spec.put("path", ctx.spec.path);
        spec.put("params", copy(ctx.spec.params));
        spec.put("query", copy(ctx.spec.query));
        spec.put("headers", headers);
        if (ctx.spec.body != null) {
          spec.put("body", ctx.spec.body);
        }
        trace.put("spec", spec);
      }
    }
  }

  @Override
  public void preResponse(Context ctx) {
    if (!this.active) {
      return;
    }

    Map<String, Object> entry = Helpers.toMapAny(ctx.out.get(DEBUG_ENTRY_KEY));
    if (entry == null) {
      return;
    }
    if (ctx.response != null) {
      entry.put("status", ctx.response.status);
      Object url = entry.get("url");
      if ((url == null || "".equals(url)) && ctx.spec != null) {
        entry.put("url", ctx.spec.url);
      }
    }

    // The body is serialised here, where clean cannot mask a field by its
    // name, so only its size is kept; trace.spec.body holds the payload.
    Map<String, Object> trace = Helpers.toMapAny(entry.get("trace"));
    Map<String, Object> fetchdef = Helpers.toMapAny(ctx.out.get("fetchdef"));
    if (trace != null && fetchdef != null) {
      Map<String, Object> fd = new LinkedHashMap<>();
      fd.put("url", fetchdef.get("url"));
      fd.put("method", fetchdef.get("method"));
      fd.put("headers", redact(ctx, Helpers.toMapAny(fetchdef.get("headers"))));
      Object body = fetchdef.get("body");
      if (body instanceof String) {
        fd.put("bodySize", ((String) body).length());
      }
      else if (body instanceof byte[]) {
        fd.put("bodySize", ((byte[]) body).length);
      }
      trace.put("fetchdef", fd);
    }
  }

  @Override
  public void preDone(Context ctx) {
    finish(ctx, true);
  }

  @Override
  public void preUnexpected(Context ctx) {
    Map<String, Object> entry = Helpers.toMapAny(ctx.out.get(DEBUG_ENTRY_KEY));
    if (entry != null && ctx.ctrl != null && ctx.ctrl.err != null) {
      entry.put("error", ctx.ctrl.err.getMessage());
    }
    finish(ctx, false);
  }

  private boolean tracing() {
    return FeatureOptions.foptBool(this.options, "trace", false);
  }

  private Map<String, Object> open(Context ctx) {
    Map<String, Object> entry = Helpers.toMapAny(ctx.out.get(DEBUG_ENTRY_KEY));
    if (entry != null) {
      return entry;
    }

    String entity = "_";
    String opname = "_";
    if (ctx.op != null) {
      entity = ctx.op.entity;
      opname = ctx.op.name;
    }

    entry = new LinkedHashMap<>();
    entry.put("op", entity + "." + opname);
    entry.put("correlationId", ctx.id);
    entry.put("start", FeatureOptions.foptNow(this.options).getAsLong());
    if (tracing()) {
      entry.put("trace", new LinkedHashMap<String, Object>());
    }
    ctx.out.put(DEBUG_ENTRY_KEY, entry);
    return entry;
  }

  // Names, never values: bounded whatever the call carries.
  private static Map<String, Object> context(Context ctx) {
    Map<String, Object> out = new LinkedHashMap<>();
    if (ctx.op != null) {
      out.put("op", ctx.op.name);
      out.put("entity", ctx.op.entity);
    }
    out.put("match", keys(ctx.match));
    out.put("data", keys(ctx.data));
    out.put("reqmatch", keys(ctx.reqmatch));
    out.put("reqdata", keys(ctx.reqdata));
    return out;
  }

  private static List<Object> keys(Map<String, Object> map) {
    List<String> names = new ArrayList<>();
    if (map != null) {
      names.addAll(map.keySet());
    }
    Collections.sort(names);
    return new ArrayList<Object>(names);
  }

  private static Map<String, Object> copy(Map<String, Object> map) {
    return map == null ? new LinkedHashMap<>() : new LinkedHashMap<>(map);
  }

  private void finish(Context ctx, boolean ok) {
    // Finish once per operation: the marker in ctx.out is consumed here.
    Map<String, Object> entry = Helpers.toMapAny(ctx.out.get(DEBUG_ENTRY_KEY));
    if (entry == null) {
      return;
    }
    ctx.out.remove(DEBUG_ENTRY_KEY);

    entry.put("ok", ok && (ctx.result == null || ctx.result.ok));
    long start = Helpers.toLong(entry.get("start"), 0);
    long dur = FeatureOptions.foptNow(this.options).getAsLong() - start;
    if (dur < 0) {
      dur = 0;
    }
    entry.put("durationMs", dur);
    if (entry.get("status") == null && ctx.result != null) {
      entry.put("status", ctx.result.status);
    }

    // The whole entry leaves through the buffer and the callback: the url
    // and the error message can carry a query credential the header mask
    // above never saw.
    entry = clean(ctx, entry);

    synchronized (this.lock) {
      this.entries.add(entry);
      int max = Math.max(0, FeatureOptions.foptInt(this.options, "max", 100));
      while (this.entries.size() > max) {
        this.entries.remove(0);
      }
    }

    if (this.options.get("onEntry") instanceof Consumer) {
      // A failing callback never changes the operation's outcome.
      try {
        ((Consumer<Map<String, Object>>) this.options.get("onEntry")).accept(entry);
      } catch (RuntimeException e) {
      }
    }
  }

  // The core clean rules apply (clean.keys, every registered value); the
  // feature's own `redact` list ADDS header names on top of them.
  private Map<String, Object> redact(Context ctx, Map<String, Object> headers) {
    Map<String, Object> out = new LinkedHashMap<>();
    if (headers == null) {
      return out;
    }
    List<String> patterns = FeatureOptions.foptStrList(this.options, "redact");
    if (patterns == null) {
      patterns = List.of();
    }
    for (Map.Entry<String, Object> h : headers.entrySet()) {
      boolean masked = false;
      for (String p : patterns) {
        if (h.getKey().toLowerCase(Locale.ROOT).equals(p.toLowerCase(Locale.ROOT))) {
          masked = true;
          break;
        }
      }
      if (masked) {
        out.put(h.getKey(), "[redacted]");
      }
      else {
        out.put(h.getKey(), h.getValue());
      }
    }
    return clean(ctx, out);
  }

  private static Map<String, Object> clean(Context ctx, Map<String, Object> record) {
    if (ctx.utility == null || ctx.utility.clean == null) {
      return record;
    }
    Map<String, Object> out = Helpers.toMapAny(ctx.utility.clean.apply(ctx, record));
    return out == null ? record : out;
  }
}
