package SCALAPACKAGE.utility

import java.util.{LinkedHashMap, Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

object TransformRequest {
  def transformRequest(ctx: Context): Object = {
    if (ctx.spec != null) ctx.spec.step = "reqform"

    // A hook may have set it.
    ctx.reqdata = Helpers.toMapAny(Plain.plain(ctx.reqdata))
    val reqdata = omit(ctx.reqdata, routedArgNames(ctx))

    val transform = Helpers.toMapAny(Struct.getprop(ctx.point, "transform"))
    if (transform == null) return stripAction(reqdata)

    val reqform = Struct.getprop(transform, "req", null)
    if (reqform == null) return stripAction(reqdata)

    val data = new LinkedHashMap[String, Object]()
    TransformResponse.formPath(reqform) match {
      case Some(path) =>
        // A copy, since a step or a hook may write into the body.
        data.put("reqdata", reqdata)
        return stripAction(Struct.clone(Struct.getpath(data, path)))
      case None =>
    }

    val fields = bodyFields(reqform)

    data.put("reqdata", canonical(reqdata, fields))

    stripAction(passThrough(ctx, reqdata, Struct.transform(data, reqform), fields))
  }

  // `$action` selects the point (see MakePoint); it is never an API field, so
  // the body is a copy without it. The caller's map is left untouched.
  private def stripAction(reqdata: Object): Object = omit(reqdata, Seq("$action"))

  // A header, cookie or query argument travels where PrepareHeaders or
  // PrepareQuery sends it, and a `path` one in the URL, so the body is built
  // from the request data without it, unless the point marks it as a field the
  // body keeps.
  private def routedArgNames(ctx: Context): Seq[String] =
    Seq("header", "cookie", "query", "path").flatMap(kind => Param.callArgs(ctx, kind)).map(_._1)
      .filterNot(name => fieldArg(ctx, name))

  private def fieldArg(ctx: Context, name: String): Boolean =
    ctx.point != null && Seq("header", "cookie", "query").exists { kind =>
      Struct.getpath(ctx.point, java.util.List.of("args", kind)) match {
        case l: java.util.List[_] =>
          l.toArray.exists(ad => name == Struct.getprop(ad, "name") && java.lang.Boolean.TRUE == Struct.getprop(ad, "field"))
        case _ => false
      }
    }

  private def omit(reqdata: Object, names: Seq[String]): Object = {
    reqdata match {
      case src: JMap[_, _] if names.exists(n => src.containsKey(n)) =>
        val body = new LinkedHashMap[String, Object]()
        val it = src.asInstanceOf[JMap[String, Object]].entrySet().iterator()
        while (it.hasNext) {
          val e = it.next()
          if (!names.contains(e.getKey)) body.put(e.getKey, e.getValue)
        }
        body
      case _ => reqdata
    }
  }

  private val FieldRef = "^`reqdata\\.([A-Za-z_][A-Za-z0-9_]*)`$".r

  // The (original, canonical) name pairs of a request transform that maps each
  // top-level body field to one request data field; null for any other shape.
  private def bodyFields(reqform: Object): Seq[(String, String)] = reqform match {
    case form: JMap[_, _] if !form.isEmpty =>
      val fields = form.entrySet().toArray.toSeq.map { e =>
        val entry = e.asInstanceOf[JMap.Entry[_, _]]
        entry.getValue match {
          case ref: String => ref match {
            case FieldRef(canon) => Some((String.valueOf(entry.getKey), canon))
            case _ => None
          }
          case _ => None
        }
      }
      if (fields.forall(_.isDefined)) fields.flatten else null
    case _ => null
  }

  // The request data with each field given only under its original name copied
  // to its canonical name, which the transform reads.
  private def canonical(data: Object, fields: Seq[(String, String)]): Object = data match {
    case src: JMap[_, _] if fields != null =>
      val map = src.asInstanceOf[JMap[String, Object]]
      var out: LinkedHashMap[String, Object] = null
      for ((orig, canon) <- fields) {
        if (orig != canon && map.get(canon) == null && map.get(orig) != null) {
          if (out == null) out = new LinkedHashMap[String, Object](map)
          out.put(canon, map.get(orig))
        }
      }
      if (out == null) data else out
    case _ => data
  }

  // The request data read the way the transform reads it, as a copy holding
  // each field of a flat transform under its canonical name only.
  def canonicalRequest(point: Object, data: JMap[String, Object]): JMap[String, Object] = {
    val transform = if (point == null) null else Helpers.toMapAny(Struct.getprop(point, "transform"))
    val fields = if (transform == null) null else bodyFields(Struct.getprop(transform, "req", null))
    if (fields == null || data == null) return data
    val out = new LinkedHashMap[String, Object](canonical(data, fields).asInstanceOf[JMap[String, Object]])
    val canons = fields.map(_._2).toSet
    for ((orig, _) <- fields if !canons.contains(orig)) out.remove(orig)
    out
  }

  // A field the point neither sends nor routes keeps the name the caller gave.
  private def passThrough(ctx: Context, data: Object, body: Object, fields: Seq[(String, String)]): Object = {
    val kind = if (ctx.point == null) null else Struct.getpath(ctx.point, java.util.List.of("body", "kind"))
    (data, body) match {
      case (src: JMap[_, _], out: JMap[_, _]) if fields != null && kind != "form" && kind != "multipart" =>
        val known = pointNames(ctx.point) ++ fields.flatMap { case (o, c) => Seq(o, c) }
        val dst = out.asInstanceOf[JMap[String, Object]]
        val it = src.asInstanceOf[JMap[String, Object]].entrySet().iterator()
        while (it.hasNext) {
          val e = it.next()
          if (!dst.containsKey(e.getKey) && !known.contains(e.getKey) && !e.getKey.startsWith("$")) {
            dst.put(e.getKey, e.getValue)
          }
        }
        dst
      case _ => body
    }
  }

  // Every name, in either spelling, of a point's arguments and its id alias.
  private def pointNames(point: Object): Set[String] = {
    if (point == null) return Set.empty
    val args = Seq("params", "header", "cookie", "query").flatMap { kind =>
      Struct.getpath(point, java.util.List.of("args", kind)) match {
        case l: java.util.List[_] => l.toArray.toSeq.flatMap(ad =>
          Seq(Struct.getprop(ad, "name"), Struct.getprop(ad, "orig")).collect { case s: String => s })
        case _ => Seq.empty
      }
    }
    val alias = Struct.getprop(point, "alias") match {
      case m: JMap[_, _] => m.entrySet().toArray.toSeq.flatMap { e =>
        val entry = e.asInstanceOf[JMap.Entry[_, _]]
        Seq(String.valueOf(entry.getKey)) ++ (entry.getValue match { case s: String => Seq(s); case _ => Seq.empty })
      }
      case _ => Seq.empty
    }
    (args ++ alias).toSet
  }
}

object TransformResponse {
  private val FormPath = "`([^`$.]+(?:\\.[^`$.]+)*)`".r

  // The path of a transform that is one plain path: it reads a value and
  // shapes none, so its reader takes the value as it stands.
  private[utility] def formPath(form: Object): Option[String] = form match {
    case text: String => FormPath.unapplySeq(text).map(_.head)
    case _ => None
  }

  def transformResponse(ctx: Context): Object = {
    val result = ctx.result

    if (ctx.spec != null) ctx.spec.step = "resform"

    if (result == null || !result.ok) return null

    if (ResultBody.isEventRecord(ctx)) {
      result.resdata = result.body
      return result.resdata
    }

    val transform = Helpers.toMapAny(Struct.getprop(ctx.point, "transform"))
    if (transform == null) return null

    val resform = Struct.getprop(transform, "res", null)
    if (resform == null) return null

    val data = new LinkedHashMap[String, Object]()
    data.put("ok", java.lang.Boolean.valueOf(result.ok))
    data.put("status", java.lang.Integer.valueOf(result.status))
    data.put("statusText", result.statusText)
    data.put("headers", result.headers)
    data.put("body", result.body)
    data.put("err", result.err)
    data.put("resdata", result.resdata)
    data.put("resmatch", result.resmatch)

    val read = formPath(resform) match {
      case Some(path) => Struct.getpath(data, path)
      case None => Struct.transform(data, resform)
    }
    // A reference that resolves to nothing gives struct's UNDEF, which is
    // not null: an update would take it for data.
    val resdata = if (read eq Struct.UNDEF) null else read
    result.resdata = resdata
    resdata
  }
}
