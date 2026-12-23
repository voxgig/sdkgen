package KOTLINPACKAGE.feature

import java.util.logging.Level
import java.util.logging.Logger

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.SdkClient

/** Hook logging via java.util.logging (JDK built-in; zero dependencies). */
class LogFeature : BaseFeature("log", "0.0.1", true) {

  private var client: SdkClient? = null
  private var options: MutableMap<String, Any?>? = null
  private var logger: Logger? = null
  private var floor = Level.ALL

  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.options = options

    val a = options["active"]
    if (a is Boolean) {
      this.active = a
    }

    if (this.active) {
      val lg = options["logger"]
      if (lg is Logger) {
        this.logger = lg
      } else {
        // Every client shares this logger, so each keeps its level itself.
        this.floor = levelOf(options["level"])
        this.logger = Logger.getLogger("ProjectNameSDK.log")
        this.logger!!.level = Level.ALL
      }
    }
  }

  override fun postConstruct(ctx: Context) = loghook("PostConstruct", ctx, "")

  override fun postConstructEntity(ctx: Context) = loghook("PostConstructEntity", ctx, "")

  override fun setData(ctx: Context) = loghook("SetData", ctx, "")

  override fun getData(ctx: Context) = loghook("GetData", ctx, "")

  override fun setMatch(ctx: Context) = loghook("SetMatch", ctx, "")

  override fun getMatch(ctx: Context) = loghook("GetMatch", ctx, "")

  override fun prePoint(ctx: Context) = loghook("PrePoint", ctx, "")

  override fun preSpec(ctx: Context) = loghook("PreSpec", ctx, "")

  override fun preRequest(ctx: Context) = loghook("PreRequest", ctx, "")

  override fun preResponse(ctx: Context) = loghook("PreResponse", ctx, "")

  override fun preResult(ctx: Context) = loghook("PreResult", ctx, "")

  private fun loghook(hook: String, ctx: Context, level: String) {
    val logger = this.logger ?: return
    val at = levelOf(level)
    if (at.intValue() < this.floor.intValue() || !logger.isLoggable(at)) return

    val msg = StringBuilder("hook=$hook")

    msg.append(" op=").append(ctx.op.name)

    val spec = ctx.spec
    if (spec != null) {
      msg.append(" spec=").append(spec.method).append(" ").append(spec.path)
    }

    // A log line leaves the pipeline, so it carries the cleaned text.
    val u = ctx.utility
    val line = if (u == null) msg.toString() else u.clean(ctx, msg.toString()).toString()

    logger.log(at, line)
  }

  companion object {
    // java.util.logging has no level above SEVERE for a fatal line.
    private val FATAL: Level = object : Level("FATAL", 1100) {}

    // An unknown name is read as info.
    private fun levelOf(name: Any?): Level = when (name) {
      "trace" -> Level.FINER
      "debug" -> Level.FINE
      "warn" -> Level.WARNING
      "error" -> Level.SEVERE
      "fatal" -> FATAL
      "silent" -> Level.OFF
      else -> Level.INFO
    }
  }
}
