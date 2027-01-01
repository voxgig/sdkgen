package JAVAPACKAGE.core;

import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.function.Supplier;

import JAVAPACKAGE.utility.struct.Struct;

/** The processed outcome of one operation. */
@SuppressWarnings({"unchecked"})
public class Result implements Cloneable {

  public boolean ok = false;
  public int status = -1;
  public String statusText = "";
  public Map<String, Object> headers = new LinkedHashMap<>();
  public Object body;
  // The body verbatim, where the transport read it as text.
  public String text;
  public RuntimeException err;
  public Object resdata;
  public Map<String, Object> resmatch;

  // Feature extensions, set only while their feature is active: pagination
  // signals (paging) and the incremental item iterator (streaming).
  public Map<String, Object> paging;
  public boolean streaming = false;
  public Supplier<Iterator<Object>> stream;

  /** This result, with data of its own. */
  public Result detached() {
    try {
      Result out = (Result) super.clone();
      out.body = Struct.clone(this.body);
      out.resdata = Struct.clone(this.resdata);
      return out;
    }
    catch (CloneNotSupportedException e) {
      throw new AssertionError(e);
    }
  }

  /** Takes the place of another: whoever holds this one sees what that one holds. */
  public void take(Result other) {
    this.ok = other.ok;
    this.status = other.status;
    this.statusText = other.statusText;
    this.headers = other.headers;
    this.body = other.body;
    this.text = other.text;
    this.err = other.err;
    this.resdata = other.resdata;
    this.resmatch = other.resmatch;
    this.paging = other.paging;
    this.streaming = other.streaming;
    this.stream = other.stream;
  }

  public Result(Map<String, Object> resmap) {
    Object o = Struct.getprop(resmap, "ok");
    if (o instanceof Boolean) {
      this.ok = (Boolean) o;
    }

    Object s = Struct.getprop(resmap, "status");
    if (s != null) {
      this.status = Helpers.toInt(s);
    }

    Object st = Struct.getprop(resmap, "statusText");
    if (st instanceof String) {
      this.statusText = (String) st;
    }

    Object h = Struct.getprop(resmap, "headers");
    if (h instanceof Map) {
      this.headers = (Map<String, Object>) h;
    }

    this.body = Struct.getprop(resmap, "body", null);
    Object text = Struct.getprop(resmap, "text", null);
    this.text = text instanceof String ? (String) text : null;

    Object e = Struct.getprop(resmap, "err");
    if (e instanceof RuntimeException) {
      this.err = (RuntimeException) e;
    }

    this.resdata = Struct.getprop(resmap, "resdata", null);

    Object rm = Struct.getprop(resmap, "resmatch");
    if (rm instanceof Map) {
      this.resmatch = (Map<String, Object>) rm;
    }
  }
}
