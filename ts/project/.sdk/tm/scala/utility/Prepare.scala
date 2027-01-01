package SCALAPACKAGE.utility

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

object PreparePath {
  def preparePath(ctx: Context): String = {
    var parts: JList[Object] = null
    Struct.getprop(ctx.point, "parts") match { case l: JList[_] => parts = l.asInstanceOf[JList[Object]]; case _ => }
    if (parts == null) parts = new ArrayList[Object]()
    Struct.join(parts, "/", true)
  }
}

object PrepareMethod {
  // The API definition is authoritative: a POST-only or PATCH-based API
  // exposes `update` as POST or PATCH, not the PUT the op name implies.
  // Only fall back to the op-name convention when the point has no method.
  def prepareMethod(ctx: Context): String = Struct.getprop(ctx.point, "method") match {
    case s: String if s.nonEmpty => s.toUpperCase(java.util.Locale.ROOT)
    case _ => ctx.op.name match {
      case "create" => "POST"
      case "update" => "PUT"
      case "load" => "GET"
      case "list" => "GET"
      case "remove" => "DELETE"
      case "patch" => "PATCH"
      // No GET catch-all: an unrecognised op must fall through to the
      // allow.method gate, not be silently issued as a GET.
      case _ => ""
    }
  }
}

object PrepareParams {
  def prepareParams(ctx: Context): JMap[String, Object] = {
    val utility = ctx.utility

    val out = new LinkedHashMap[String, Object]()
    for (pd <- ParamDef.list(ctx.point)) {
      val v = utility.param(ctx, pd)
      if (v != null && pd.name != null && pd.name != "") out.put(pd.name, v)
    }
    out
  }
}

object PrepareQuery {
  def prepareQuery(ctx: Context): JMap[String, Object] = {
    val point = ctx.point
    var reqmatch = ctx.reqmatch
    if (reqmatch == null) reqmatch = new LinkedHashMap[String, Object]()

    val params: JList[Object] = new ArrayList[Object]()
    if (point != null) {
      Struct.getprop(point, "params") match { case l: JList[_] => params.addAll(l.asInstanceOf[JList[Object]]); case _ => }
      // A path parameter travels in the path. The generated config lists them
      // as args.params, which prepareParams reads; params is the older list.
      Struct.getpath(point, java.util.List.of("args", "params")) match {
        case l: JList[_] =>
          val pit = l.iterator()
          while (pit.hasNext) {
            Struct.getprop(pit.next(), "name") match { case s: String => params.add(s); case _ => }
          }
        case _ =>
      }
      // A header or cookie name leaves the query for the headers, and a field the point's body
      // declares leaves it for the body, unless a query parameter shares it: then both are sent.
      val declared = new ArrayList[Object]()
      Struct.getpath(point, java.util.List.of("args", "query")) match {
        case l: JList[_] => val dit = l.iterator(); while (dit.hasNext) declared.add(Struct.getprop(dit.next(), "name"))
        case _ =>
      }
      val located = Seq(Struct.getpath(point, java.util.List.of("args", "header")),
        Struct.getpath(point, java.util.List.of("args", "cookie"))).flatMap {
        case l: JList[_] => l.toArray.toSeq.map(ad => Struct.getprop(ad, "name"))
        case _ => Seq.empty
      }
      val fields = Struct.getprop(point, "fields") match { case l: JList[_] => l.toArray.toSeq; case _ => Seq.empty }
      (located ++ fields).foreach { case s: String if !declared.contains(s) => params.add(s); case _ => }
    }

    // A query parameter travels under the name the definition gives it, its
    // orig, which the model may have renamed for the caller.
    val wire = new LinkedHashMap[String, String]()
    if (point != null) {
      Struct.getpath(point, java.util.List.of("args", "query")) match {
        case l: JList[_] =>
          val qit = l.iterator()
          while (qit.hasNext) {
            val qd = qit.next()
            (Struct.getprop(qd, "name"), Struct.getprop(qd, "orig")) match {
              case (n: String, o: String) if o.nonEmpty => wire.put(n, o)
              case _ =>
            }
          }
        case _ =>
      }
    }

    val out = new LinkedHashMap[String, Object]()
    val it = Struct.items(reqmatch).iterator()
    while (it.hasNext) {
      val item = it.next()
      val key = item.get(0) match { case s: String => s; case _ => "" }
      val v = item.get(1)
      if (v != null && "$action" != key && !containsStr(params, key)) out.put(wire.getOrDefault(key, key), v)
    }

    // A create or update passes its query arguments in its data, and the
    // client's params option gives one the call does not.
    for ((name, orig, passed, _) <- Param.callArgs(ctx, "query") if !containsStr(params, name)) {
      val v = if (passed == null && out.get(orig) == null) Param.paramDefault(ctx, name, orig) else passed
      if (v != null) out.put(orig, v)
    }
    out
  }

  private def containsStr(list: JList[Object], s: String): Boolean = {
    val it = list.iterator()
    while (it.hasNext) {
      it.next() match { case v: String if v == s => return true; case _ => }
    }
    false
  }
}

object PrepareHeaders {
  def prepareHeaders(ctx: Context): JMap[String, Object] = {
    val own = Helpers.toMapAny(Struct.clone(OptionUtility.option(ctx, OptionUtility.OPTION.get("headers")))) match {
      case null => new LinkedHashMap[String, Object]()
      case m => m
    }

    // A call's own headers replace the client's of the same name, whatever its case.
    val call = ownHeaders(ctx)
    if (call != null) {
      Clean.cleanAddSensitive(ctx, java.util.Collections.singletonMap("headers", call))
      call.forEach((name, value) => {
        dropHeaders(own, List(String.valueOf(name)))
        if (value != null) own.put(name, value)
      })
    }

    val out: JMap[String, Object] = Media.headers(ctx.point, own)

    // A header argument replaces a default of the same name, whatever its case.
    for ((_, wire, v, _) <- carriedArgs(ctx, "header")) {
      dropHeaders(out, List(wire))
      out.put(lower(wire), Plain.headerText(wire, v))
    }

    // A cookie argument travels in the cookie header, form serialized and
    // percent-encoded, replacing a same-named cookie the caller's headers send.
    val args = carriedArgs(ctx, "cookie")
    val names = args.flatMap { case (_, wire, v, _) =>
      v match {
        case m: JMap[_, _] => Struct.keysof(m).toArray(Array.empty[String]).toSeq.map(k => Struct.escurl(k))
        case _ => Seq(wire)
      }
    }
    // One cookie header goes out, however often the caller spells its name.
    if (names.nonEmpty || 1 < out.keySet().toArray(Array.empty[String]).count(k => "cookie".equalsIgnoreCase(k))) {
      val pairs = args.map { case (_, wire, v, _) => cookiePair(wire, v) }.filter(_.nonEmpty)
      setCookies(out, sentCookies(out, names) ++ pairs)
    }

    out
  }

  def ownHeaders(ctx: Context): JMap[String, Object] =
    if (ctx.ctrl == null) null else Plain.headerMap(ctx.ctrl.headers)

  // The arguments a call gives in its headers or cookies. One that the
  // entity's match holds gives way to the call's own headers.
  def carriedArgs(ctx: Context, kind: String): Seq[(String, String, Object, Boolean)] = {
    val headers = copied(ownHeaders(ctx))
    val own = headers.keySet().toArray(Array.empty[String]).toSeq.map(name => placed("header", name)) ++
      sentCookies(headers, Nil).map(cookie => placed("cookie", parted(cookie)._1))
    Param.callArgs(ctx, kind).filter { case (_, wire, v, held) =>
      v != null && !(held && own.contains(placed(kind, wire)))
    }
  }

  // The caller's cookie pieces with the named cookies removed: a cookie is one
  // ;-delimited piece, whatever its value holds.
  private def cookieKeep(header: String, names: Seq[String]): List[String] = {
    val kept = scala.collection.mutable.ArrayBuffer[String]()
    header.split(";").foreach { piece =>
      val cookie = piece.trim
      if (cookie.nonEmpty && !names.contains(cookie.split("=", 2)(0).trim)) kept += cookie
    }
    kept.toList
  }

  // The cookies these headers send, however the header is spelled, less the named ones.
  def sentCookies(headers: JMap[String, Object], names: Seq[String]): List[String] = {
    val cookies = scala.collection.mutable.ArrayBuffer[String]()
    headers.forEach((name, value) => value match {
      case text: String if "cookie".equalsIgnoreCase(name) => cookies ++= cookieKeep(text, names)
      case _ =>
    })
    cookies.toList
  }

  def setCookies(headers: JMap[String, Object], cookies: Seq[String]): Unit = {
    dropHeaders(headers, List("cookie"))
    if (cookies.nonEmpty) headers.put("cookie", cookies.mkString("; "))
  }

  private def lower(name: String): String = name.toLowerCase(java.util.Locale.ROOT)

  // Removes every header of these names, whatever its case.
  def dropHeaders(headers: JMap[String, Object], names: Seq[String]): Unit = {
    val drop = names.map(name => lower(name))
    headers.keySet().removeIf(k => k != null && drop.contains(lower(k)))
  }

  // The control of a direct call, with the headers it passes beside it over the control's own.
  def directCtrl(fetchargs: JMap[String, Object]): JMap[String, Object] = {
    val ctrl = copied(Struct.getprop(fetchargs, "ctrl"))
    val own = Helpers.toMapAny(Struct.getprop(fetchargs, "headers"))
    if (own != null) {
      val headers = copied(Plain.headerMap(ctrl.get("headers")))
      dropHeaders(headers, own.keySet().toArray(Array.empty[String]).toSeq)
      headers.putAll(own)
      ctrl.put("headers", headers)
    }
    ctrl
  }

  private def copied(value: Object): JMap[String, Object] = {
    val map = Helpers.toMapAny(value)
    if (map == null) new LinkedHashMap[String, Object]() else new LinkedHashMap[String, Object](map)
  }

  // A name after the place it is sent in. A header's has no case; a cookie's
  // and a query parameter's have one.
  def placed(where: String, name: String): String = where + ":" + (if ("header" == where) lower(name) else name)

  private def parted(pair: String): (String, String) = {
    val at = pair.split("=", 2)
    (at(0).trim, if (1 < at.length) at(1).trim else "")
  }

  private def unescaped(text: String): String =
    try java.net.URLDecoder.decode(text.replace("+", "%2B"), java.nio.charset.StandardCharsets.UTF_8)
    catch { case _: IllegalArgumentException => text }

  // The names, decoded, and the values of the query a path holds.
  private def pathQuery(path: Object): List[(String, String)] = path match {
    case text: String => MakeUrl.partUrl(text)._2.stripPrefix("?").split("&").toList.filter(_.nonEmpty)
      .map(pair => parted(pair)).map { case (name, value) => (unescaped(name), value) }
    case _ => Nil
  }

  private def namesIn(headers: JMap[String, Object], query: JMap[String, Object], path: Object): List[String] = {
    val names = scala.collection.mutable.ArrayBuffer[String]()
    headers.forEach((name, value) => if (value != null) names += placed("header", name))
    query.forEach((name, value) => if (value != null) names += placed("query", name))
    names ++= sentCookies(headers, Nil).map(cookie => placed("cookie", parted(cookie)._1))
    names ++= pathQuery(path).map { case (name, _) => placed("query", name) }
    names.toList
  }

  // The names a call passes itself: in its headers, its declared header and cookie
  // arguments, the query of a direct call or of the path, and the headers that its
  // link states. A query argument gives way to the client's credential: the types
  // name it, so a call may pass a placeholder there.
  def ownNames(ctx: Context): List[String] = {
    val direct = if (ctx.out == null) null else ctx.out.get("direct")
    val path = Struct.getprop(direct, "path", null) match {
      case null => Struct.getprop(ctx.point, "orig", null)
      case passed => passed
    }
    val stated = namesIn(copied(Plain.headerMap(Struct.getprop(direct, "headers", null))), copied(null), null)
    namesIn(copied(ownHeaders(ctx)), copied(Struct.getprop(direct, "query", null)),
      path) ++ stated ++ List("header", "cookie").flatMap(where =>
      carriedArgs(ctx, where).toList.flatMap { case (_, wire, v, _) =>
        if ("cookie" == where) cookieKeep(cookiePair(wire, v), Nil).map(cookie => parted(cookie)._1) else List(wire)
      }.map(name => placed(where, name)))
  }

  // The names what the request carries is sent under.
  def sentNames(ctx: Context): List[String] = namesIn(ctx.spec.headers, ctx.spec.query, ctx.spec.path)

  def schemeNames(ctx: Context, schemes: List[JMap[String, Object]], lone: Boolean): List[String] = {
    val asked = if (lone) OptionUtility.option(ctx, OptionUtility.OPTION.get("auth.name")) else null
    schemes.flatMap { scheme =>
      val auth = scheme.get("auth")
      val signs = "hmac" == scheme.get("kind")
      val where = Struct.getprop(auth, "in", null) match { case s: String if !signs => s; case _ => "header" }
      val names: List[Object] = if (signs) List(Struct.getprop(scheme.get("hmac"), "header", null))
        else List(Struct.getprop(auth, "name", null), asked)
      names.collect { case name: String if name.nonEmpty => placed(where, name) }
    }
  }

  // The names these sets and the client's own send a credential under.
  def credentialNames(ctx: Context, sets: List[Object]): List[String] = {
    val set = OptionUtility.setSchemes(OptionUtility.declaredSet(ctx))
    schemeNames(ctx, set, 1 == set.size) ++
      sets.flatMap(each => schemeNames(ctx, OptionUtility.setSchemes(each), false))
  }

  // Beside a credential of the client's, what the caller set under a scheme's
  // name stays only where the call passes it or its scheme lacks a credential.
  // Takes the rest out of the headers, and returns the query parameters that go.
  def dropCaller(ctx: Context, headers: JMap[String, Object], own: List[String],
      lacking: List[JMap[String, Object]]): List[String] = {
    val lone = 1 == OptionUtility.setSchemes(OptionUtility.declaredSet(ctx)).size
    val kept = own ++ schemeNames(ctx, lacking, lone)
    val gone = credentialNames(ctx, configSets(ctx).take(1)).filter(name => !kept.contains(name))
    def goneFrom(where: String): List[String] =
      gone.filter(name => name.startsWith(where + ":")).map(name => name.stripPrefix(where + ":"))
    dropHeaders(headers, goneFrom("header"))
    val cookies = sentCookies(headers, goneFrom("cookie"))
    if (cookies.size < sentCookies(headers, Nil).size) setCookies(headers, cookies)
    goneFrom("query")
  }

  private def registerNamed(ctx: Context, names: List[String], where: String, name: String, values: Object*): Unit =
    if (names.contains(placed(where, name)) && ctx.utility != null && ctx.utility.cleanAdd != null) {
      for (value <- values if value != null) ctx.utility.cleanAdd(ctx, Plain.wireText(value))
    }

  // A value the caller sends under a scheme's name is a credential: a redirect
  // to another origin and a cleaned copy drop only what the registry knows. A
  // parameter the call does not pass itself may yet give way to what the secrets
  // feature resolves, so that feature registers those it leaves.
  def registerCaller(ctx: Context, own: List[String]): Unit = {
    val spec = ctx.spec
    val names = credentialNames(ctx, configSets(ctx))
    spec.headers.forEach((name, value) => registerNamed(ctx, names, "header", name, value))
    for ((name, value) <- sentCookies(spec.headers, Nil).map(cookie => parted(cookie))) {
      registerNamed(ctx, names, "cookie", name, value, unescaped(value))
    }
    val resolves = java.lang.Boolean.TRUE == OptionUtility.featureOption(ctx, "secrets", "active")
    spec.query.forEach((name, value) =>
      if (!resolves || own.contains(placed("query", name))) registerNamed(ctx, names, "query", name, value))
    registerQuery(ctx, spec.path, spec.params)
  }

  // Registers what the query of a URL or a path carries under a scheme's name.
  def registerQuery(ctx: Context, url: String, params: JMap[String, Object] = null): Unit = {
    val names = credentialNames(ctx, configSets(ctx))
    for ((name, value) <- pathQuery(url)) {
      if (value.startsWith("{") && value.endsWith("}")) {
        registerNamed(ctx, names, "query", name, Struct.getprop(params, value.substring(1, value.length - 1), null))
      }
      else registerNamed(ctx, names, "query", name, value, unescaped(value))
    }
  }

  def configSets(ctx: Context): List[Object] =
    (if (ctx == null || ctx.config == null) null else ctx.config.get("sets")) match {
      case sets: JList[_] => sets.toArray.toList
      case _ => Nil
    }

  // The form style of a cookie parameter: a list repeats the name, a map sends
  // its own keys, and every value is percent-encoded.
  private def cookiePair(wire: String, v: Object): String = {
    def esc(x: Object): String = Struct.escurl(Plain.wireText(x))
    val pairs = scala.collection.mutable.ArrayBuffer[String]()
    v match {
      case l: JList[_] =>
        val it = l.iterator()
        while (it.hasNext) pairs += wire + "=" + esc(it.next().asInstanceOf[Object])
      case m: JMap[_, _] =>
        val keys = Struct.keysof(m).iterator()
        while (keys.hasNext) {
          val k = keys.next()
          pairs += Struct.escurl(k) + "=" + esc(Struct.getprop(m, k))
        }
      case _ => pairs += wire + "=" + esc(v)
    }
    pairs.mkString("; ")
  }
}

object PrepareBody {
  def prepareBody(ctx: Context): Object = {
    val kind = Struct.getprop(Struct.getprop(ctx.point, "body"), "kind")
    val body: Object = if ("data" == ctx.op.input) {
      Binary.liftSources(ctx)
      if (Media.isRawRequest(ctx.point)) {
        ctx.sources.get(Media.RawBody) match {
          case source: BinarySource => source.data
          case source: BinarySourceBase => new BodyPlan(Seq(source), source.mediaType)
          case raw => Media.rawBody(ctx, raw, ctx.ctrl.signal)
        }
      }
      else {
        val data = ctx.utility.transformRequest(ctx)
        kind match {
          case kind: String if "form" == kind || "multipart" == kind =>
            encodeBody(ctx, kind, data)
          case _ => data
        }
      }
    }
    else Struct.getprop(ctx.point, "fields") match {
      case fields: JList[_] if !fields.isEmpty => matchBody(ctx, fields)
      case _ => null
    }
    if ("none" == kind) undeclaredBody(body) else body
  }

  // The definition declares no body, so one goes out only where the call gives
  // more than the operation's arguments.
  private def undeclaredBody(body: Object): Object = if (Struct.isempty(body)) null else body

  // The encoded body, with its content type replacing any the headers carry:
  // a multipart boundary is the encoder's alone to choose.
  private def encodeBody(ctx: Context, kind: String, data: Object): Object = {
    val encode = if (ctx.utility.codec == null) null else ctx.utility.codec.get(kind)
    val encoded = encode match {
      case f: Function3[_, _, _, _] =>
        val (fields, files) =
          try (Plain.formFields(data, false), Plain.formFields(ctx.sources, true))
          catch { case err: IllegalArgumentException => throw ctx.makeError("request_body_encode", err.getMessage) }
        f.asInstanceOf[BodyEncoder](ctx, fields, files)
      case _ =>
        throw ctx.makeError("body_codec_missing", "This SDK was generated without a " + kind + " encoder.")
    }

    val headers = if (ctx.spec == null) null else ctx.spec.headers
    if (headers != null) {
      headers.keySet().removeIf(k => k != null && "content-type" == k.toLowerCase(java.util.Locale.ROOT))
      headers.put("content-type", encoded.mediaType)
    }

    encoded.body
  }

  // A list, load or remove routed to a method with a body sends the match
  // fields that body declares, never a path parameter, and never a header,
  // cookie or query argument the body does not also declare as a field.
  private def matchBody(ctx: Context, fields: JList[_]): JMap[String, Object] = {
    val routed = new ArrayList[Object]()
    Struct.getprop(ctx.point, "params") match { case l: JList[_] => routed.addAll(l.asInstanceOf[JList[Object]]); case _ => }
    Struct.getpath(ctx.point, java.util.List.of("args", "params")) match {
      case l: JList[_] =>
        val pit = l.iterator()
        while (pit.hasNext) routed.add(Struct.getprop(pit.next(), "name"))
      case _ =>
    }
    for (kind <- Seq("header", "cookie", "query")) {
      Struct.getpath(ctx.point, java.util.List.of("args", kind)) match {
        case l: JList[_] =>
          val ait = l.iterator()
          while (ait.hasNext) {
            val ad = ait.next()
            if (java.lang.Boolean.TRUE != Struct.getprop(ad, "field")) routed.add(Struct.getprop(ad, "name"))
          }
        case _ =>
      }
    }

    val body = new LinkedHashMap[String, Object]()
    val fit = fields.iterator()
    while (fit.hasNext) {
      fit.next() match {
        case name: String =>
          val v = Struct.getprop(ctx.reqmatch, name, null)
          if (v != null && "$action" != name && !routed.contains(name)) body.put(name, v)
        case _ =>
      }
    }
    body
  }
}

// NO `object PrepareAuth` HERE, and its absence is the point.
//
// WHERE the credential goes is a fact about the API - header, query or
// cookie, under the name the spec gives - and apidef resolves all of it
// into main.kit.info.security. This file can hold only ONE answer, so the
// object that used to sit here hardcoded `val HEADER_AUTH = "authorization"`
// and an apiKey-in-query API (joplin's `?token=`) got a header it ignores.
//
// So prepareAuth is GENERATED, into utility/PrepareAuth.scala beside this
// file, by src/cmp/scala/PrepareAuth_scala.ts - which emits the one branch
// this API actually uses. It stays `object PrepareAuth` in this same
// package, so utility/Register.scala's `u.prepareAuth = (ctx) =>
// PrepareAuth.prepareAuth(ctx)` binds it with no change: scala resolves the
// object by package, not by file name.
//
// The six objects above are placement-independent and stay templated.
