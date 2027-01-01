package JAVAPACKAGE.core;

import java.util.Map;

/**
 * What a call is to the upload in parts that makes it, which the mock of test
 * mode reads, whether its request went out, and what it was answered.
 */
public final class Heard {

  /** The upload's record, and which of how many parts the call is for. */
  public record Of(String entity, Object key, String role, int index, long count) {
    // The key is a secret of the client's.
    @Override
    public String toString() {
      return "Of[" + this.entity + ", " + this.role + "]";
    }
  }

  public Of of;
  public boolean sent;
  public int status = -1;
  public Object record;
  public Map<String, String> headers;
}
