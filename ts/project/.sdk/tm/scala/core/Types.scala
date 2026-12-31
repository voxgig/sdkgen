package SCALAPACKAGE.core

// Shared function-value type aliases for the pipeline utility fields.
// Mirrors the @FunctionalInterface set in the java donor's Utility class,
// but expressed as idiomatic Scala function types.

import java.util.{List => JList, Map => JMap}

// A context-consuming pipeline step producing a T.
type CtxFn[T] = Context => T

// The transport function: (ctx, fullurl, fetchdef) -> response-ish value.
type FetcherFn = (Context, String, JMap[String, Object]) => Object

// clean(ctx, val) -> val
type CleanFn = (Context, Object) => Object

// cleanAdd(ctx, value): registers a secret the SDK handles, and cleanAddCall
// one that ends with its call
type CleanAddFn = (Context, Object) => Unit

// cleanSecret(ctx, key, value): whether a named value is a secret
type CleanSecretFn = (Context, Object, Object) => Boolean

// makeError(ctx, err) -> value (throws, or returns fallback)
type MakeErrorFn = (Context, RuntimeException) => Object

// feature add/init: (ctx, feature) -> unit
type FeatureFn = (Context, Feature) => Unit

// featureHook: (ctx, hookName) -> unit
type HookFn = (Context, String) => Unit

// makeContext: (ctxmap, basectx) -> Context
type MakeContextFn = (JMap[String, Object], Context) => Context

// param(ctx, paramdef) -> value
type ParamFn = (Context, ParamDef) => Object

// A form or multipart encoder of the codec registry: (ctx, data, sources) -> encoded body
type BodyEncoder = (Context, Object, JMap[String, Object]) => BodyEncoded

// An option as the generated table holds it (Schema.option): its slot, the
// path a caller sets it at, the generator's path where the model moved it, the
// earlier paths and form a caller is refused at, its flags, its default,
// whether it is retired, and why no scheme of the SDK reads it, where none does.
final case class OptionEntry(slot: Int, path: String, home: String, was: List[String],
    active: Boolean, required: Boolean, secret: Boolean, retired: String, earlier: OptionEarlier,
    default: Object, feature: String, key: String, unused: String = null, example: Object = null)

// A former form of an option, refused before validation: where, what kind, and the words.
final case class OptionEarlier(at: String, from: String, code: String, text: String)

object OptionEarlier {
  def of(raw: Object): OptionEarlier = raw match {
    case m: JMap[_, _] =>
      val e = m.asInstanceOf[JMap[String, Object]]
      def text(key: String): String = e.get(key) match { case s: String => s; case _ => "" }
      OptionEarlier(text("at"), text("from"), text("code"), text("text"))
    case _ => null
  }
}

object OptionEntry {
  def of(raw: Object): OptionEntry = raw match {
    case m: JMap[_, _] =>
      val e = m.asInstanceOf[JMap[String, Object]]
      def text(key: String): String = e.get(key) match { case s: String => s; case _ => null }
      def flag(key: String): Boolean = java.lang.Boolean.TRUE == e.get(key)
      val was = e.get("was") match {
        case l: JList[_] => l.toArray.toList.collect { case s: String => s }
        case _ => Nil
      }
      OptionEntry(e.get("slot") match { case n: java.lang.Number => n.intValue; case _ => -1 },
        text("path"), text("home"), was, flag("active"), flag("required"), flag("secret"),
        text("retired"), OptionEarlier.of(e.get("earlier")), e.get("default"), text("feature"),
        text("key"), text("unused"), e.get("example"))
    case _ => null
  }
}
