package JAVAPACKAGE.core;

import java.util.Map;

/** Per-call control state: throw behaviour, explain capture, actor, paging. */
public class Control implements Cloneable {

  // Tri-state: null (default: throw), TRUE, or FALSE (return fallback data).
  public Boolean throwing;

  public RuntimeException err;

  public Map<String, Object> explain;

  public String actor = "";

  public Map<String, Object> paging;

  // Set by an entity's binary handle: the slot, the direction its bytes move
  // (`read` or `write`), and after a read the bytes themselves.
  public Map<String, Object> transfer;

  // Set by an upload in parts on the calls that it makes, and told their answers.
  public Heard heard;

  // Called as a binary transfer moves, at most every 100 ms and once at the end.
  public java.util.function.Consumer<Map<String, Object>> progress;

  // Cancels the request: done, by cancel or completion, cancels the call,
  // and a binary transfer between its chunks.
  public java.util.concurrent.Future<?> signal;

  public boolean cancelled() {
    return signal != null && signal.isDone();
  }
  // One of the point's declared response types, sent as Accept.
  public String accept;

  // Headers for this call alone, over the client's headers option.
  public Map<String, Object> headers;

  // Field for field: what a field holds is shared.
  @Override
  public Control clone() {
    try {
      return (Control) super.clone();
    }
    catch (CloneNotSupportedException e) {
      throw new AssertionError(e);
    }
  }
}
