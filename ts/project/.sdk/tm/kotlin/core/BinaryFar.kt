package KOTLINPACKAGE.core

import java.io.InputStream

/** A file at a URL the caller holds, moved as a slot handle moves an entity's. */
interface BinaryFar {

  fun bytes(opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): ByteArray

  fun put(source: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): BinaryFar

  fun stream(opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): InputStream

  fun open(opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): InputStream =
    stream(opts, ctrl)

  fun pipe(sink: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): BinaryFar

  fun save(path: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): BinaryFar

  fun saveInto(dir: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): BinaryFar

  fun info(): Map<String, Any?>?

  fun token(): Map<String, Any?>?
}
