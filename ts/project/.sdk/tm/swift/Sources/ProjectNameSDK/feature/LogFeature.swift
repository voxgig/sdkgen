// Structured hook logging. When active, every pipeline hook is written to the
// configured logger: an injected `logger` closure or, by default, a simple
// stderr text logger honouring `level` (trace|debug|info|warn|error|fatal|silent;
// default info, as is any other name).

import Foundation

public final class LogFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?
  private var logger: ((String, String, VMap) -> Void)?
  private var minLevel = 0

  public override init() {
    super.init()
    version = "0.0.1"
    name = "log"
    active = true
  }

  private static let levels: [String: Int] = [
    "trace": 10, "debug": 20, "info": 30, "warn": 40, "error": 50, "fatal": 60, "silent": 70,
  ]

  private static func levelNum(_ level: String) -> Int { levels[level] ?? 30 }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options

    if let a = gp(options, "active").asBool { active = a }

    if active {
      if let lg = gp(options, "logger").asNative as? (String, String, VMap) -> Void {
        logger = lg
      } else {
        minLevel = LogFeature.levelNum(foptStr(options, "level", "info"))
        logger = { level, msg, attrs in
          let parts = attrs.entries.map { "\($0.key)=\(stringify($0.value))" }
          let line = "level=\(level.uppercased()) name=log msg=\(msg) "
            + parts.joined(separator: " ") + "\n"
          FileHandle.standardError.write(line.data(using: .utf8)!)
        }
      }
    }
  }

  public override func postConstruct(_ ctx: Context) { loghook("PostConstruct", ctx, "") }
  public override func postConstructEntity(_ ctx: Context) { loghook("PostConstructEntity", ctx, "") }
  public override func setData(_ ctx: Context) { loghook("SetData", ctx, "") }
  public override func getData(_ ctx: Context) { loghook("GetData", ctx, "") }
  public override func setMatch(_ ctx: Context) { loghook("SetMatch", ctx, "") }
  public override func getMatch(_ ctx: Context) { loghook("GetMatch", ctx, "") }
  public override func prePoint(_ ctx: Context) { loghook("PrePoint", ctx, "") }
  public override func preSpec(_ ctx: Context) { loghook("PreSpec", ctx, "") }
  public override func preRequest(_ ctx: Context) { loghook("PreRequest", ctx, "") }
  public override func preResponse(_ ctx: Context) { loghook("PreResponse", ctx, "") }
  public override func preResult(_ ctx: Context) { loghook("PreResult", ctx, "") }

  private func loghook(_ hook: String, _ ctx: Context, _ levelIn: String) {
    guard let logger = logger else { return }

    var level = levelIn
    if level == "" { level = "info" }
    if LogFeature.levelNum(level) < minLevel { return }

    let attrs = VMap()
    attrs.entries["hook"] = .string(hook)
    if let op = ctx.op { attrs.entries["op"] = .string(op.name) }
    if let spec = ctx.spec { attrs.entries["spec"] = .string(spec.method + " " + spec.path) }

    // A log line leaves the pipeline, so it carries the cleaned record: a
    // path can hold a query credential, and a logger serialises whatever it
    // is handed.
    logger(level, "hook", fclean(ctx, attrs))
  }
}
