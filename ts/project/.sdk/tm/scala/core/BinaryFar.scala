package SCALAPACKAGE.core

import java.io.InputStream
import java.util.{Map => JMap}

// A file at a URL the caller holds, moved as a slot handle moves an entity's.
trait BinaryFar {

  def bytes(opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): Array[Byte]

  def put(source: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): BinaryFar

  def stream(opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): InputStream

  def open(opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): InputStream =
    stream(opts, ctrl)

  def pipe(sink: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): BinaryFar

  def save(path: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): BinaryFar

  def saveInto(dir: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): BinaryFar

  def info(): JMap[String, Object]

  def token(): JMap[String, Object]
}
