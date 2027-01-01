package JAVAPACKAGE.core;

/** Minimal entity contract used by the result pipeline (list wrapping). */
public interface Entity {

  String getName();

  Entity make();

  Object data(Object... args);

  Object match(Object... args);

  // The record and the match as they are held, for the SDK's own use: no hook
  // runs, and nothing is copied.
  default Object heldData() {
    return null;
  }

  default Object heldMatch() {
    return null;
  }

  default void hold(Object data, Object match) {
  }
}
