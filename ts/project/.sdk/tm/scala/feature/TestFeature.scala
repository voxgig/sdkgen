package SCALAPACKAGE.feature

import java.nio.charset.StandardCharsets
import java.util.{LinkedHashMap, List => JList, Map => JMap}
import java.util.concurrent.ThreadLocalRandom
import java.util.function.Supplier
import SCALAPACKAGE.core.{Context, FetcherFn, Helpers, Operation, SdkClient}
import SCALAPACKAGE.utility.Param
import SCALAPACKAGE.utility.struct.Struct

// In-memory mock transport for offline testing. Serves entity fixtures
// (options.entity) through the normal pipeline, and optionally simulates
// network conditions via the `net` block.
class TestFeature extends BaseFeature("test", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null
  private var netcalls: Int = 0

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options

    val entity = Helpers.toMapAny(Struct.getprop(options, "entity"))

    this.client.mode = "test"

    // Ensure entity ids are correct.
    Struct.walk(entity, (key: String, valx: Object, parent: Object, path: java.util.List[String]) => {
      if (path != null && path.size() == 2 && valx.isInstanceOf[JMap[_, _]] && key != null) {
        valx.asInstanceOf[JMap[String, Object]].put("id", key)
        val idField = declaredIdField(ctx.config, path.get(0))
        if (idField != null) valx.asInstanceOf[JMap[String, Object]].put(idField, key)
      }
      valx
    })

    val entities: JMap[String, Object] = if (entity == null) new LinkedHashMap[String, Object]() else entity

    val testFetcher: FetcherFn = (fctx, fullurl, fetchdef) => serve(fctx, entities)

    val net = Helpers.toMapAny(Struct.getprop(options, "net"))
    if (net == null) ctx.utility.fetcher = testFetcher
    else ctx.utility.fetcher = makeNetsim(net, testFetcher)
  }

  // The entity's declared identity field (`entity.id.field`), where it names
  // one other than the `id` every record already carries.
  private def declaredIdField(config: Object, entityName: String): String =
    Struct.getpath(config, java.util.List.of("entity", if (entityName == null) "" else entityName, "id", "field")) match {
      case s: String if s != "" && s != "id" => s
      case _ => null
    }

  // THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
  // `transform.res: `body.item`` describes an API that answers {"item": {...}}
  // and the response transform unwraps that key on the way back. Returning the
  // bare payload means the transform unwraps a property that is not there and
  // the caller gets nothing. Mirrors the go/ts/lua/php mocks.
  // The record the mock keeps: the request data without `$body`, which only the
  // wire carries.
  private def record(reqdata: JMap[String, Object]): JMap[String, Object] = {
    if (reqdata == null) return null
    val out = new LinkedHashMap[String, Object](reqdata)
    out.remove("$body")
    out
  }

  // The key a list's response transform
  // ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
  private def itemEnvelopeKey(restf: Object): String = restf match {
    case spec: JList[_] if 3 == spec.size && "`$EACH`" == spec.get(0) && "body" == spec.get(1) =>
      spec.get(2) match {
        case m: JMap[_, _] => m.get("`$MERGE`") match {
          case merge: String => "^`\\.([^.`$]+)`$".r.findFirstMatchIn(merge).map(_.group(1)).orNull
          case _ => null
        }
        case _ => null
      }
    case _ => null
  }

  private def envelope(ctx: Context, data: Object): Object = {
    if (data == null || ctx == null || ctx.point == null) return data
    val tm = Struct.getprop(ctx.point, "transform")
    val key = itemEnvelopeKey(Struct.getprop(tm, "res"))
    if (null != key && data.isInstanceOf[JList[_]]) {
      val items = new java.util.ArrayList[Object]()
      data.asInstanceOf[JList[Object]].forEach { item =>
        val wrapped = new LinkedHashMap[String, Object]()
        wrapped.put(key, item)
        items.add(wrapped)
      }
      return items
    }
    Struct.getprop(tm, "res") match {
      case spec: String =>
        // Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
        // GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
        if (!spec.startsWith("`body.") || !spec.endsWith("`") || spec.length < 8) return data
        val inner = spec.substring(6, spec.length - 1)
        if (inner.isEmpty) return data
        var out: Object = data
        for (seg <- inner.split("\\.", -1).reverse) {
          val wrapped = new java.util.LinkedHashMap[String, Object]()
          wrapped.put(seg, out)
          out = wrapped
        }
        out
      case _ => data
    }
  }

  private def respond(ctx: Context, status: Int, data: Object, extra: JMap[String, Object]): JMap[String, Object] = {
    val payload = envelope(ctx, data)
    val js: Supplier[Object] = () => payload
    val out = new LinkedHashMap[String, Object]()
    out.put("status", java.lang.Integer.valueOf(status))
    out.put("statusText", "OK")
    out.put("json", js)
    // Bytes, not text: the mock offers no text.
    out.put("body", "not-used".getBytes(StandardCharsets.UTF_8))
    if (extra != null) out.putAll(extra)
    out
  }

  private def extra(key: String, v: Object): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    out.put(key, v)
    out
  }

  private def held(src: JMap[String, Object], key: String): Boolean = {
    val v = if (src == null) null else Struct.getprop(src, key, null)
    v != null && !("__UNDEFINED__" == v)
  }

  private def serve(ctx: Context, entity: JMap[String, Object]): Object = {
    val op = ctx.op
    var entmap = Helpers.toMapAny(Struct.getprop(entity, op.entity))
    if (entmap == null) entmap = new LinkedHashMap[String, Object]()

    if ("load" == op.name) {
      val args = buildArgs(ctx, op, ctx.reqmatch)
      val found = Struct.select(entmap, args)
      val ent = Struct.getelem(found, java.lang.Integer.valueOf(0), null)
      if (ent == null) return respond(ctx, 404, null, extra("statusText", "Not found"))
      Struct.delprop(ent, "$KEY")
      val out = Struct.clone(ent)
      respond(ctx, 200, out, null)
    } else if ("list" == op.name) {
      val args = buildArgs(ctx, op, ctx.reqmatch)
      val found = Struct.select(entmap, args)
      if (found == null) return respond(ctx, 404, null, extra("statusText", "Not found"))
      val it = found.iterator()
      while (it.hasNext) Struct.delprop(it.next(), "$KEY")
      val out = Struct.clone(found)
      respond(ctx, 200, out, null)
    } else if ("update" == op.name || "patch" == op.name) {
      val args = buildArgs(ctx, op, record(ctx.reqdata))
      val found = Struct.select(entmap, args)
      val ent = Struct.getelem(found, java.lang.Integer.valueOf(0), null)
      // update miss: 404, never another record
      if (ent == null) return respond(ctx, 404, null, extra("statusText", "Not found"))
      ent match { case _: JMap[_, _] if ctx.reqdata != null => Struct.merge(Struct.jt(ent, record(ctx.reqdata))); case _ => }
      Struct.delprop(ent, "$KEY")
      val out = Struct.clone(ent)
      respond(ctx, 200, out, null)
    } else if ("remove" == op.name) {
      val args = buildArgs(ctx, op, ctx.reqmatch)
      val found = Struct.select(entmap, args)
      val ent = Struct.getelem(found, java.lang.Integer.valueOf(0), null)
      ent match {
        case m: JMap[_, _] =>
          val id = Struct.getprop(m, "id", null)
          Struct.delprop(entmap, id)
        case _ =>
      }
      respond(ctx, 200, null, null)
    } else if ("create" == op.name) {
      buildArgs(ctx, op, ctx.reqdata)
      var id = Param.paramValue(ctx, ctx.point, "id")
      if (id == null) {
        val r = ThreadLocalRandom.current()
        id = String.format("%04x%04x%04x%04x",
          java.lang.Integer.valueOf(r.nextInt(0x10000)), java.lang.Integer.valueOf(r.nextInt(0x10000)),
          java.lang.Integer.valueOf(r.nextInt(0x10000)), java.lang.Integer.valueOf(r.nextInt(0x10000)))
      }

      val ent = Struct.clone(record(ctx.reqdata))
      ent match {
        case entm0: JMap[_, _] =>
          val entm = entm0.asInstanceOf[JMap[String, Object]]
          entm.put("id", id)
          val idField = declaredIdField(ctx.config, op.entity)
          if (idField != null && entm.get(idField) == null) entm.put(idField, id)
          id match { case s: String => entmap.put(s, entm); case _ => }
          Struct.delprop(entm, "$KEY")
          val out = Struct.clone(entm)
          respond(ctx, 200, out, null)
        case _ => respond(ctx, 200, ent, null)
      }
    } else {
      respond(ctx, 404, null, extra("statusText", "Unknown operation"))
    }
  }

  private def makeNetsim(net: JMap[String, Object], inner: FetcherFn): FetcherFn = {
    this.netcalls = 0
    (ctx, url, fetchdef) => {
      this.netcalls += 1
      val call = this.netcalls

      if (FeatureOptions.foptBool(net, "offline", false)) {
        netSleep(ctx, fetchdef, net, pickLatency(net))
        throw ctx.makeError("netsim_offline", "Simulated network offline (URL was: \"" + url + "\")")
      }
      if (call <= FeatureOptions.foptInt(net, "errorTimes", 0)) {
        netSleep(ctx, fetchdef, net, pickLatency(net))
        throw ctx.makeError("netsim_conn", "Simulated connection error (call " + call + ")")
      }
      if (call <= FeatureOptions.foptInt(net, "failTimes", 0)) {
        netSleep(ctx, fetchdef, net, pickLatency(net))
        val status = FeatureOptions.foptInt(net, "failStatus", 503)
        val js: Supplier[Object] = () => null
        val out = new LinkedHashMap[String, Object]()
        out.put("status", java.lang.Integer.valueOf(status))
        out.put("statusText", "Simulated Failure")
        out.put("body", "not-used".getBytes(StandardCharsets.UTF_8))
        out.put("json", js)
        out.put("headers", new LinkedHashMap[String, Object]())
        out
      } else {
        netSleep(ctx, fetchdef, net, pickLatency(net))
        inner(ctx, url, fetchdef)
      }
    }
  }

  private def pickLatency(net: JMap[String, Object]): Int = {
    net.get("latency") match {
      case null => 0
      case lm0: JMap[_, _] =>
        val lm = lm0.asInstanceOf[JMap[String, Object]]
        val min = FeatureOptions.foptInt(lm, "min", 0)
        val max = FeatureOptions.foptInt(lm, "max", min)
        if (max <= min) min else min + ((max - min) >> 1)
      case _ =>
        val fixed = FeatureOptions.foptInt(net, "latency", 0)
        if (fixed < 0) 0 else fixed
    }
  }

  private def netSleep(ctx: Context, fetchdef: JMap[String, Object], net: JMap[String, Object], ms: Int): Unit = {
    if (FeatureOptions.fwait(net, fetchdef, ms)) {
      throw ctx.makeError("request_aborted", "request aborted")
    }
  }

  private def buildArgs(ctx: Context, op: Operation, args: JMap[String, Object]): Object = {
    val opname = op.name

    // Pick the entity's own endpoint from config, not a cross-reference from
    // another resource that also returns it — the same rule makePoint falls
    // back to, so the seed-data query is built from the endpoint the request
    // will actually be sent to: a terminal `{id}` marks a record route, and
    // failing that the shallower path wins.
    val points = Struct.getpath(ctx.config,
      java.util.List.of("entity", if (ctx.entity == null) "" else ctx.entity.getName(), "op", opname, "points"))
    var point = Struct.getelem(points, java.lang.Integer.valueOf(0))
    points match {
      case plist: java.util.List[_] =>
        def pointPartsLen(p: Object): Int =
          Struct.getprop(p, "parts") match {
            case parts: java.util.List[_] => parts.size()
            case _ => 0
          }
        def pointTerminalParam(p: Object): Boolean =
          Struct.getprop(p, "parts") match {
            case parts: java.util.List[_] if parts.size() > 0 =>
              parts.get(parts.size() - 1) match {
                case s: String => s.startsWith("{")
                case _ => false
              }
            case _ => false
          }
        var k = 0
        while (k < plist.size()) {
          val cand = plist.get(k).asInstanceOf[Object]
          val candTerm = pointTerminalParam(cand)
          val bestTerm = pointTerminalParam(point)
          if (candTerm != bestTerm) {
            if (candTerm) point = cand
          } else if (pointPartsLen(cand) < pointPartsLen(point)) {
            point = cand
          }
          k += 1
        }
      case _ =>
    }

    // Path AND query: a path-only read misses a query-addressed record
    // (e.g. GET /result?trace_id=), which has no path param at all.
    val reqdArgs = Struct.jt()
    for (kind <- List("params", "query")) {
      val argsPath = Struct.getpath(point, java.util.List.of("args", kind))
      reqdArgs.addAll(Struct.select(argsPath, Struct.jm("reqd", java.lang.Boolean.TRUE)))
    }
    val reqd = Struct.transform(reqdArgs, Struct.jt("`$EACH`", "", "`$KEY.name`"))

    val qand = Struct.jt()
    val q = Struct.jm("`$AND`", qand)

    val entityName = if (ctx.entity == null) "" else ctx.entity.getName()
    val idfrom = Struct.getpath(ctx.config, java.util.List.of("entity", entityName, "id", "from"))

    val names = new java.util.ArrayList[String]()
    if (args != null) names.addAll(Struct.keysof(args))

    // With no id in the call, the entity's held id (or composite parts) stands in.
    if (args == null || args.get("id") == null) {
      val parts: JList[Object] = Struct.getpath(ctx.config, java.util.List.of("entity", entityName, "id", "parts")) match {
        case l: JList[?] => l.asInstanceOf[JList[Object]]
        case _ => if ("list" == opname) java.util.List.of() else java.util.List.of("id")
      }
      val pit = parts.iterator()
      while (pit.hasNext) {
        val pname = String.valueOf(pit.next())
        if (!names.contains(pname) && (held(ctx.matchData, pname) || held(ctx.data, pname))) names.add(pname)
      }
    }

    val kit = names.iterator()
    while (kit.hasNext) {
      val key = kit.next()
      val isId = "id" == key
      val selected = Struct.select(reqd, key)
      val isReqd = !Struct.isempty(selected)

      if (isId || isReqd) {
        val v = Param.paramValue(ctx, ctx.point, key)
        val ka = Struct.getprop(op.alias, key)

        val qor = Struct.jt(Struct.jm(key, v))
        ka match { case s: String => qor.add(Struct.jm(s, v)); case _ => }

        // An alternative, never a replacement: a seed keeping the parameter
        // flat is still found.
        Struct.getprop(idfrom, key) match {
          case kf: String if kf != key =>
            qor.add(kf.split("\\.").foldRight(v)((seg, acc) => Struct.jm(seg, acc)))
          case _ =>
        }

        qand.add(Struct.jm("`$OR`", qor))
      }
    }

    if (ctx.ctrl.explain != null) ctx.ctrl.explain.put("test", Struct.jm("query", q))

    q
  }
}
