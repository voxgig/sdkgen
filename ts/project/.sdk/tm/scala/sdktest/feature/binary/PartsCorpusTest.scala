// The shared cases of a file that an entity sends in numbered parts. Each runs on every
// upload of this SDK that it is for, with what it states in place of the model's facts.
// Run: scala-cli run . --main-class SdkPartsCorpusTestMain -- SDKREL/.sdk/test/test.json

import java.util.{LinkedHashMap, Map => JMap}

import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.{BinarySessionEntity, SdkEntity}
import SCALAPACKAGE.feature.TestFeature

final class PartsWorld(kase0: JMap[String, Object], entity0: String) extends PartsApi(kase0, entity0) {

  import CorpusCase.{UNSAID, bytesOf, changed, count, differs, list, mapOf, member, merged, same, sub, text}
  import PartsUploads.{argumentsFor, keyOf}
  import SdkBinaryTestMain.{call => invoke}
  import SdkTestSupport.om

  private def fresh(): SdkEntity = SdkBinaryTestMain.entity(client, entity)

  // A new client's entity stands for the upload that there is.
  def begin(): Unit = {
    ent = fresh()
    if (record != null) ent.data(merged(opening, record))
  }

  // In test mode a mock holds records of each entity that an upload's file can go to.
  def mocked(options: JMap[String, Object]): JMap[String, Object] = {
    val out = merged(options)
    val names = if (java.lang.Boolean.TRUE == out.remove("empty")) Nil
      else Seq(complete, sub(facts, "slot")).map(_.get("entity")).filter(_ != null)
    out.put("entity", om(names.map(name => String.valueOf(name) ->
      om("p1" -> new LinkedHashMap[String, Object](), "p2" -> new LinkedHashMap[String, Object]()))*))
    out
  }

  private def named(names: Seq[String]): JMap[String, Object] =
    om(opening.asScala.toSeq.filter(one => names.contains(one._1))*)

  def call(step: JMap[String, Object], ctrl: JMap[String, Object]): Object = {
    val key = keyOf(entity).name
    before = null
    if ("open" == step.get("do")) {
      record = null
      invoke(ent, "create", mapOf(changed(opening, step.getOrDefault("give", om()))), ctrl)
      if (record == null) record = mapOf(ent.data())
      records.put(String.valueOf(record.get(field)), record)
      return null
    }
    // A step can name another upload, by what it loads or by its match.
    val other = merged(step.get("give"), step.get("match")).get(key)
    if (other != null) record = merged(records.get(String.valueOf(other)), om(field -> other))
    step.get("do") match {
      case "load" =>
        invoke(ent, "load", merged(named(argumentsFor(entity, "load")), om(key -> record.get(field)), step.get("give")), ctrl)
        null
      case "give up" =>
        val abort = sub(facts, "abort")
        val action = if (abort.get("action") == null) om() else om("$action" -> abort.get("action"))
        invoke(ent, String.valueOf(abort.get("op")), merged(named(list(abort.get("args")).map(String.valueOf)), action), ctrl)
        null
      case "abort" =>
        client.binary.abort(last, ctrl)
        null
      case _ => send(step, ctrl)
    }
  }

  private def send(step: JMap[String, Object], ctrl: JMap[String, Object]): Object = {
    if (step.get("token") != null) {
      ent = invoke(fresh(), "resume", changed(last, step.get("token"))).asInstanceOf[SdkEntity]
    }
    if (step.get("match") != null) ent.matchArgs(merged(opening, ent.matchArgs(), step.get("match")))
    if (step.get("data") != null) ent.data(changed(ent.data(), step.get("data")))
    if (step.get("parts") != null) sub(kase, "file").put("parts", step.get("parts"))
    expect(list(step.get("wire")).flatMap(one => legs(mapOf(one))))
    val held = ent.data()
    val source = sub(step, "source")
    val file = bytesOf(kase, merged(om("from" -> SdkTestSupport.I(0), "size" -> member(kase.get("file"), "size")), source))
    val bytes: Object = if (source.get("name") == null) file
      else client.binary.bytes(file, String.valueOf(source.get("name")), String.valueOf(source.get("type")))
    val opts = step.get("opts")
    // The entity's own method names the class of what completes the file, which a case can
    // take away.
    val answer = if (!complete.isEmpty) invoke(ent, "send", bytes, opts, ctrl)
      else {
        val entctx = client.getUtility().makeContext(om("entity" -> ent), client.getRootCtx())
        client.binaryFeature.session(ent, entctx, om("dialect" -> "parts"))
          .send(bytes, opts.asInstanceOf[JMap[String, Object]], ctrl)
      }
    before = held
    answer
  }

  // A link is asked for each part before its bytes go, and nothing completes an upload that
  // its last part ends.
  private def legs(one: JMap[String, Object]): Seq[JMap[String, Object]] = {
    val req = sub(one, "req")
    val op = req.get("op")
    val linked = "link" == sub(part, "bytes").get("kind")
    val leg = merged(one, om("req" -> om("op" -> "leg", "part" -> req.get("part"),
      "headers" -> om("content-type" -> "#ANY"))))
    if ("complete" == op && complete.isEmpty) Nil
    else if ("leg" == op) Seq(leg)
    else if (linked && "part" == op) Seq(om("req" -> merged(req, om("op" -> "ask"))), leg)
    else Seq(merged(one, om("req" -> merged(req, om("op" -> (if (linked || "ask" != op) op else "part"))))))
  }

  def token(): JMap[String, Object] =
    if (!ent.isInstanceOf[BinarySessionEntity]) null else invoke(ent, "token").asInstanceOf[JMap[String, Object]]

  // What send() leaves: the token, the entity that it answers, and in test mode the file.
  def outcome(out: JMap[String, Object], got: Object, token: JMap[String, Object]): Seq[String] = {
    val wrong = Seq.newBuilder[String]
    def hold(what: String, value: Object, want: Object): Unit =
      if (!same(value, want)) wrong += what + " is " + text(value) + ", not " + text(want)
    wrong ++= differs(token, out.getOrDefault("token", UNSAID), "the token")
    if (member(out.get("token"), "offset") != null && entries.nonEmpty) {
      val empty = 0L == count(member(kase.get("file"), "size"))
      val went = parts().indices.count(n => empty || count(valuesOf(n).get("offset")) < count(token.get("offset")))
      hold("what the token lists", token.get("parts"),
        if (complete.get("list") == null || 0 == went) null else SdkTestSupport.jl(entries.take(went)*))
    }
    if (before != null) answered(got.asInstanceOf[SdkEntity], out.get("made"), hold)
    if (out.containsKey("slot")) {
      val slot = sub(facts, "slot")
      val want = merged(out.get("slot"))
      val of = String.valueOf(slot.getOrDefault("entity", entity))
      val id = want.remove("id") match {
        case null => if (of == entity) member(ent.data(), field) else "p1"
        case one => one
      }
      val test = client.features.asScala.collectFirst { case one: TestFeature => one }.get
      val file = sub(sub(test.slots(), of), String.valueOf(id)).get(String.valueOf(slot.get("action")))
      hold("the file in the slot", SdkTestSupport.B(file != null), SdkTestSupport.B(out.get("slot") != null))
      wrong ++= differs(file, want, "the file in the slot")
    }
    wrong.result()
  }

  private def answered(got: SdkEntity, title: Object, hold: (String, Object, Object) => Unit): Unit = {
    val other = complete.get("entity")
    val file = mapOf(got.data())
    // The entity keeps its record where nothing that it sends answers one.
    val own = if (complete.isEmpty && part.get("entity") != null) before
      else records.get(String.valueOf(file.get(field)))
    if (other == null) hold("what send() answers", SdkTestSupport.B(got eq ent), SdkTestSupport.B(true))
    else {
      hold("the entity that send() answers", got.getName(), other)
      hold("the record of the upload", ent.data(), before)
    }
    if (title != null) {
      hold("the record of the file", file.get(keyOf(String.valueOf(complete.getOrDefault("entity", entity))).field), title)
    }
    else hold("the record of the file", file, if (made != null) made else if (other == null) own else file)
  }
}

object SdkPartsCorpusTestMain {

  import CorpusCase.{mapOf, sub}

  private def missing(kase: JMap[String, Object]): String = CorpusSupport.lacksOf(kase, Seq("session-parts")) match {
    case null => if (PartsUploads.uploadsFor(kase).isEmpty) "an upload like " + CorpusCase.text(sub(kase, "upload")) else null
    case lacking => lacking
  }

  private def runCase(raw: JMap[String, Object]): Seq[String] = PartsUploads.uploadsFor(raw).flatMap { entity =>
    PartsUploads.stating(entity, raw) {
      val kase = mapOf(CorpusCase.filledIn(raw, System.currentTimeMillis(), PartsUploads.wordOf(entity, _, _)))
      kase.put("origin", CorpusCase.ORIGIN)
      new PartsWorld(kase, entity).runSteps().map(_ + " (" + entity + ")")
    }
  }

  def main(args: Array[String]): Unit =
    if (!CorpusSupport.runSection(SdkTestSupport.readJson(args(0)), "parts", missing, runCase)) System.exit(1)
}
