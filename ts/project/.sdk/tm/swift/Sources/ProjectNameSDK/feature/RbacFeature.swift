// Client-side role/permission enforcement. Before an operation resolves its
// endpoint, the required permission for that entity+operation is checked
// against the permissions the client holds; a disallowed call is
// short-circuited with an `rbac_denied` error (via ctx.out["point"], which
// makePoint surfaces) and never touches the network. Required permissions
// come from `rules` (keyed by `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`
// or `*`, most specific first); the default
// when no rule matches is controlled by `deny` (default: allow when
// unspecified). Held permissions are the `permissions` list (a `*` grants
// everything).

import Foundation

public final class RbacFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?
  private var granted: Set<String> = []

  // Activity tracking (mirrors the ts client._rbac record).
  private let lock = NSLock()
  public var allowed = 0
  public var denied = 0
  public var last: VMap?

  public override init() {
    super.init()
    version = "0.0.1"
    name = "rbac"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options
    active = foptBool(options, "active", false)

    granted = []
    for p in foptStrList(options, "permissions") ?? [] {
      granted.insert(p)
    }
  }

  public override func prePoint(_ ctx: Context) {
    if !active {
      return
    }

    let asked = requiredPerms(ctx)
    if asked.contains(nil) && foptBool(options, "deny", false) {
      reject(ctx, "<default-deny>")
      return
    }
    let required = asked.compactMap { $0 }
    guard let first = required.first else {
      return
    }

    if let missing = granted.contains("*") ? nil : required.first(where: { !granted.contains($0) }) {
      reject(ctx, missing)
      return
    }
    track(ctx, first, true)
  }

  // What the rules ask of each operation, nil for one that has no rule.
  private func requiredPerms(_ ctx: Context) -> [String?] {
    let rules = foptMap(options, "rules")
    return opsHeld(ctx).map { held in
      opKeys(ctx, held).lazy.compactMap { gp(rules, $0).asString }.first
    }
  }

  private func reject(_ ctx: Context, _ required: String) {
    track(ctx, required, false)

    let err = ctx.makeError("rbac_denied",
      "Permission \"" + required + "\" required for operation \"" + opName(ctx) + "\"")

    // Short-circuit endpoint resolution; makePoint surfaces this error
    // before any network activity.
    ctx.out["point"] = err
  }

  private func track(_ ctx: Context, _ required: String, _ isAllowed: Bool) {
    let l = VMap()
    l.entries["required"] = .string(required)
    l.entries["allowed"] = .bool(isAllowed)
    l.entries["op"] = .string(ctx.op?.name ?? "")
    if let action = opAction(ctx) {
      l.entries["action"] = .string(action)
    }
    let cleaned = fclean(ctx, l)

    lock.lock()
    if isAllowed {
      allowed += 1
    } else {
      denied += 1
    }
    last = cleaned
    lock.unlock()
  }

  private func opName(_ ctx: Context) -> String {
    let name = ctx.op?.name ?? "?"
    guard let action = opAction(ctx) else { return name }
    return name + ":" + action
  }
}
