// One upload of this SDK, by its model and what a case states in its place, with the far
// ends that take its file and the clients that send it.

import java.util.{Map => JMap}
import java.util.concurrent.CompletableFuture

import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.{Config, ProjectNameSDK, SdkEntity}

// An entity that stands for an upload, or for what else a case calls by hand.
final class Up(val ent: SdkEntity) {

  import CorpusCase.{mapOf, merged}
  import SdkBinaryTestMain.call

  def send(source: Object, ctrl: JMap[String, Object] = null, opts: JMap[String, Object] = null): Object =
    call(ent, "send", source, opts, ctrl)

  def run(op: String, args: JMap[String, Object]): Object = call(ent, op, merged(args), null)

  def token(): JMap[String, Object] = mapOf(call(ent, "token"))

  def resume(token: Object): Up = new Up(call(ent, "resume", token).asInstanceOf[SdkEntity])

  def data(): JMap[String, Object] = mapOf(ent.data())

  def found(): JMap[String, Object] = mapOf(ent.matchArgs())
}

final class PartsSite private (val entity: String, kase: JMap[String, Object]) extends FarSite {

  import CorpusCase.{count, list, member, merged, sub}
  import CorpusSupport.featured
  import LinkFar.Req
  import PartsFar.{L, Own}
  import PartsUploads.{argumentsFor, bodyHashed, factsOf, keyOf, kindOf, modelOf, openingOf, pointsOf}
  import SdkTestSupport.{B, jl, om}

  val part: Long = count(member(kase.get("file"), "part"))
  val opening: JMap[String, Object] = openingOf(entity, kase)
  val parts = new PartsFar(this)

  @volatile var size: Long = count(member(kase.get("file"), "size"))

  // What each part's record has beside its own, and an upload's in the answer to a kind.
  @volatile var more: JMap[String, Object] = om()
  @volatile var tells: JMap[String, Object] = om()

  override def hand(req: Req): Unit = parts.hand(req)

  override def keep(req: Req): Unit = parts.store(req)

  def facts(): JMap[String, Object] = factsOf(entity)

  def kind(): JMap[String, Object] = kindOf(entity)

  def does(what: String): Boolean = java.lang.Boolean.TRUE == kind().get(what)

  // Runs with other facts of the upload than those that the case began with.
  def restated(change: JMap[String, Object] => Unit)(run: => Unit): Unit = {
    val other = merged(facts())
    change(other)
    val held = modelOf(entity).put("session", other)
    try run
    finally modelOf(entity).put("session", held)
  }

  // Runs where a load of the upload itself hands out the link of each part, and the record
  // that opened the upload states one.
  def handingOut(run: => Unit): Unit = {
    val own = sub(facts(), "part")
    val links = pointsOf(entity, own).head.get("links")
    val told = om()
    PartsApi.linked(entity, told, links, far.far + "/parts/none")
    tells = om("open" -> told)
    val itself = om("entity" -> null, "accessor" -> null, "args" -> jl((list(own.get("args")) :+ keyOf(entity).name)*))
    val args = om(sub(own, "fields").keySet.asScala.toSeq.map(_ -> om("load" -> B(false)))*)
    val points = pointsOf(entity, om("op" -> "load"))
    val held = points.map(_.put("links", links))
    // The completion then lists each answer whole, but for its link.
    try PartsUploads.stating(entity, om("file" -> om("part" -> L(part)), "args" -> args,
      "session" -> om("part" -> itself, "complete" -> om("item" -> null))))(run)
    finally for ((point, was) <- points.zip(held)) if (was == null) point.remove("links") else point.put("links", was)
  }

  // The usual answers from here on, and nothing has come yet. What the API has stays.
  def plan(): PartsSite = {
    far.plan()
    parts.plan()
    signal = new CompletableFuture[Object]()
    this
  }

  // What the ends do with the nth request of a kind in place of the usual.
  def rule(role: String, nth: Int)(own: Own): PartsSite = {
    parts.rule(role, nth, own)
    this
  }

  // From here on these requests of a kind are refused.
  def refusing(status: Int, role: String, nths: Int*): PartsSite = {
    plan()
    nths.foreach(nth => rule(role, nth)(_ => LinkFar.say(status)))
    this
  }

  // A client with its credential, but where a signer would refuse the parts: a form has no
  // hash of its bytes, nor has a body that is read as it goes.
  def client(binary: JMap[String, Object] = om(), feature: JMap[String, Object] = om(),
      options: JMap[String, Object] = om()): ProjectNameSDK = {
    val made = om("base" -> far.api, "path" -> om("prefix" -> "", "suffix" -> ""),
      "feature" -> features(binary, feature))
    val unhashed = bodyHashed() && ("form" == kind().get("bytes") || options.containsKey("limit"))
    if (!SdkLinkTestMain.authed() || unhashed) made.put("auth", om("active" -> B(false)))
    else {
      made.putAll(SdkTestSupport.credential(CorpusWire.KEY, CorpusWire.SECRET))
      SdkTestSupport.place(made, "auth.active", B(true))
    }
    made.putAll(options)
    new ProjectNameSDK(SdkTestSupport.filled(SdkTestSupport.translated(made)))
  }

  // A project can start `retry`, so it is off where a case does not ask for it.
  private def features(binary: JMap[String, Object], feature: JMap[String, Object]): JMap[String, Object] =
    merged(if (featured("retry")) om("retry" -> om("active" -> B(false))) else om(), feature,
      om("binary" -> merged(binary, om("active" -> B(true)))))

  // The entities beside its own that the file goes to, or is completed into.
  private def beside(): Seq[String] =
    Seq("complete", "slot").map(sub(facts(), _).get("entity")).filter(_ != null).map(String.valueOf).distinct

  // What names the record of each that an upload is for.
  def naming(id: String): JMap[String, Object] = om(beside().map(name => (name + "_id") -> id)*)

  // A client in test mode, with records for a file to go to.
  def offline(binary: JMap[String, Object], ids: String*): ProjectNameSDK = {
    val held = om(beside().map(name => name -> om(ids.map(id => id -> om(keyOf(name).field -> id))*))*)
    ProjectNameSDK.testSDK(om("entity" -> held), SdkTestSupport.atPath(om("feature" -> features(binary, om()))))
  }

  def fresh(client: ProjectNameSDK): Up = PartsSite.fresh(client, entity)

  // An entity whose upload is open, with the requests before it forgotten.
  def opened(client: ProjectNameSDK, more: JMap[String, Object] = om()): Up = {
    plan()
    val up = fresh(client)
    up.run("create", merged(opening, more))
    plan()
    up
  }

  // What a load of the upload takes beside its key.
  def loadedBy(): JMap[String, Object] = {
    val takes = argumentsFor(entity, "load")
    om(opening.asScala.toSeq.filter(one => takes.contains(one._1))*)
  }

  // Another entity that loads the last upload, by what the endpoint takes.
  def loaded(client: ProjectNameSDK): Up = {
    val up = fresh(client)
    up.run("load", merged(loadedBy(), om(keyOf(entity).name -> parts.last().id)))
    plan()
    up
  }

  // Opens an upload of every other entity that has one, under this key.
  def openOthers(client: ProjectNameSDK, key: Object): Unit =
    for (name <- PartsSite.uploads() if entity != name) {
      PartsSite.fresh(client, name).run("create",
        merged(openingOf(name, om("file" -> om("part" -> L(part)))), om(keyOf(name).field -> key)))
    }

  // What a call of an operation of the upload is given where a program makes it by hand.
  def byHand(op: JMap[String, Object], record: JMap[String, Object]): JMap[String, Object] = {
    val out = merged(SdkBinaryTestMain.params(pointsOf(entity, op).head), if (op.get("entity") == null) record else om())
    for ((name, path) <- sub(op, "fields").asScala if !String.valueOf(path).contains("{")) {
      out.put(name, String.valueOf(path).split("\\.").foldLeft[Object](record)(member))
    }
    if (op.get("list") != null) out.put(String.valueOf(op.get("list")), jl())
    out
  }

  def roles(): Seq[String] = parts.requests().map(_.role)

  def took(): Seq[Req] = far.took()

  // The requests of so many parts of an upload, and of its completion.
  def flow(many: Int): Seq[String] = Seq.fill(many)("part") ++ (if (does("complete")) Seq("complete") else Nil)
}

object PartsSite {

  import CorpusCase.{list, sub}
  import PartsUploads.{factsOf, kindOf}

  // Runs with what a case states in place of the facts of the model.
  def on(entity: String, kase: JMap[String, Object])(run: PartsSite => Unit): Unit =
    PartsUploads.stating(entity, kase) {
      val site = new PartsSite(entity, kase)
      try {
        run(site)
        FarSite.expect(Nil, site.far.wrong())
      }
      finally site.close()
    }

  // Each entity of this SDK that is an upload in parts.
  def uploads(): Seq[String] = sub(Config.sharedConfig(), "entity").keySet.asScala.toSeq.sorted
    .filter(entity => "parts" == factsOf(entity).get("dialect"))

  // The plugins that an upload needs and this SDK lacks.
  def lacks(entity: String): Seq[String] =
    (list(kindOf(entity).get("plugins")).map(String.valueOf) :+ "session-parts").filterNot(SdkBinaryTestMain.has)

  def fresh(client: ProjectNameSDK, entity: String): Up = new Up(SdkBinaryTestMain.entity(client, entity))
}
