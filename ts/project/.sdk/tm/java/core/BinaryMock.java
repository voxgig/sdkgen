package JAVAPACKAGE.core;

import java.util.List;
import java.util.Map;

/**
 * The mock of test mode as the binary feature's plugins see it, and the far
 * ends that they play in it. The mock itself knows no dialect.
 */
public interface BinaryMock {

  /** The far end of an upload session at a link. */
  interface SessionFar {
    /** Whether the dialect says completion itself. */
    boolean signals();

    Asked farAsked(String method, Map<String, String> headers);

    Answer farAnswer(Held held);
  }

  /** What a request asks: a phase is `offset`, `append` or `abandon`. */
  record Asked(String phase, long offset) {}

  /**
   * A session as it stands when its far end answers. `record` is what one that
   * is complete answers with.
   */
  record Held(String phase, long offset, Long size, boolean complete, String expires,
      Object record) {}

  record Answer(int status, Map<String, Object> headers, Object json) {}

  /** The far end of uploads in parts. */
  interface PartsFar {
    /** Null where the call is none of an upload's. */
    Told answer(BinaryMock mock, Context ctx, Map<String, Object> fetchdef, byte[] body);

    /** A create made a record. */
    void opened(BinaryMock mock, Context ctx, Map<String, Object> record);

    /** The headers that answer the bytes of a part at its link: null where they are of none. */
    Map<String, Object> takes(BinaryMock mock, Context ctx, Sent sent);
  }

  /** An answer. Null in it asks for the request's body first. */
  record Told(Map<String, Object> answer) {}

  record Sent(byte[] data, String type, String etag) {}

  /** The records of an entity by id, which a far end may change. */
  Map<String, Object> records(String entity);

  /** The parts of each upload, by a key of the far end's own: null once it has ended. */
  Map<String, List<Map<String, Object>>> parts();

  Map<String, Object> respond(Context ctx, int status, Object data, Map<String, Object> extra);

  /** Puts the links that a point hands out into a record, and gives those of its headers. */
  Map<String, Object> linked(Context ctx, Object answer);

  /** The file that a write carries, or null where its form has none of that field. */
  Sent sent(Map<String, Object> fetchdef, byte[] body, String field);

  /** Makes bytes the file of a slot. */
  void store(String entity, Object id, String slot, byte[] data);
}
