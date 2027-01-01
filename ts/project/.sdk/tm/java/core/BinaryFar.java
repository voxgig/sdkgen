package JAVAPACKAGE.core;

import java.io.InputStream;
import java.util.Map;

/** A file at a URL the caller holds, moved as a slot handle moves an entity's. */
public interface BinaryFar {

  default byte[] bytes() {
    return bytes(null, null);
  }

  default byte[] bytes(Map<String, Object> opts) {
    return bytes(opts, null);
  }

  byte[] bytes(Map<String, Object> opts, Map<String, Object> ctrl);

  default BinaryFar put(Object source) {
    return put(source, null, null);
  }

  default BinaryFar put(Object source, Map<String, Object> opts) {
    return put(source, opts, null);
  }

  BinaryFar put(Object source, Map<String, Object> opts, Map<String, Object> ctrl);

  default InputStream stream() {
    return stream(null, null);
  }

  InputStream stream(Map<String, Object> opts, Map<String, Object> ctrl);

  default InputStream open() {
    return open(null, null);
  }

  default InputStream open(Map<String, Object> opts, Map<String, Object> ctrl) {
    return stream(opts, ctrl);
  }

  default BinaryFar pipe(Object sink) {
    return pipe(sink, null, null);
  }

  BinaryFar pipe(Object sink, Map<String, Object> opts, Map<String, Object> ctrl);

  default BinaryFar save(Object path) {
    return save(path, null, null);
  }

  default BinaryFar save(Object path, Map<String, Object> opts) {
    return save(path, opts, null);
  }

  BinaryFar save(Object path, Map<String, Object> opts, Map<String, Object> ctrl);

  default BinaryFar saveInto(Object dir) {
    return saveInto(dir, null, null);
  }

  default BinaryFar saveInto(Object dir, Map<String, Object> opts) {
    return saveInto(dir, opts, null);
  }

  BinaryFar saveInto(Object dir, Map<String, Object> opts, Map<String, Object> ctrl);

  Map<String, Object> info();

  Map<String, Object> token();
}
