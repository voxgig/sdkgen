package SCALAPACKAGE.feature

import java.util.{Map => JMap}
import java.util.logging.{Level, Logger}
import SCALAPACKAGE.core.{Context, SdkClient}

// Hook logging via java.util.logging (JDK built-in; zero dependencies).
class LogFeature extends BaseFeature("log", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null
  private var logger: Logger = null
  private var floor: Level = Level.ALL

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options

    options.get("active") match { case b: java.lang.Boolean => this.active = b.booleanValue(); case _ => }

    if (this.active) {
      options.get("logger") match {
        case l: Logger => this.logger = l
        case _ =>
          // Every client shares this logger, so each keeps its level itself.
          this.floor = LogFeature.levelOf(options.get("level"))
          this.logger = Logger.getLogger("ProjectNameSDK.log")
          this.logger.setLevel(Level.ALL)
      }
    }
  }

  override def postConstruct(ctx: Context): Unit = loghook("PostConstruct", ctx, "")
  override def postConstructEntity(ctx: Context): Unit = loghook("PostConstructEntity", ctx, "")
  override def setData(ctx: Context): Unit = loghook("SetData", ctx, "")
  override def getData(ctx: Context): Unit = loghook("GetData", ctx, "")
  override def setMatch(ctx: Context): Unit = loghook("SetMatch", ctx, "")
  override def getMatch(ctx: Context): Unit = loghook("GetMatch", ctx, "")
  override def prePoint(ctx: Context): Unit = loghook("PrePoint", ctx, "")
  override def preSpec(ctx: Context): Unit = loghook("PreSpec", ctx, "")
  override def preRequest(ctx: Context): Unit = loghook("PreRequest", ctx, "")
  override def preResponse(ctx: Context): Unit = loghook("PreResponse", ctx, "")
  override def preResult(ctx: Context): Unit = loghook("PreResult", ctx, "")

  private def loghook(hook: String, ctx: Context, level: String): Unit = {
    val at = LogFeature.levelOf(level)
    if (this.logger == null || at.intValue() < this.floor.intValue() || !this.logger.isLoggable(at)) return

    val msg = new StringBuilder("hook=" + hook)
    if (ctx.op != null) msg.append(" op=").append(ctx.op.name)
    if (ctx.spec != null) msg.append(" spec=").append(ctx.spec.method).append(" ").append(ctx.spec.path)

    // A log line leaves the pipeline, so it carries the cleaned text.
    val line =
      if (ctx.utility == null || ctx.utility.clean == null) msg.toString
      else String.valueOf(ctx.utility.clean(ctx, msg.toString))

    this.logger.log(at, line)
  }
}

object LogFeature {
  // java.util.logging has no level above SEVERE for a fatal line.
  private val Fatal: Level = new Level("FATAL", 1100) {}

  // An unknown name is read as info.
  private def levelOf(name: Any): Level = name match {
    case "trace" => Level.FINER
    case "debug" => Level.FINE
    case "warn" => Level.WARNING
    case "error" => Level.SEVERE
    case "fatal" => Fatal
    case "silent" => Level.OFF
    case _ => Level.INFO
  }
}
