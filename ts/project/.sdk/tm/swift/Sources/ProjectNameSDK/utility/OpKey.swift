// ProjectName SDK utility: opKeys - the keys an operation is looked up and
// filed by.

import Foundation

// An operation as it is looked up and filed: its name, and its action or nil.
struct Filed: Sendable {
  let op: String
  let action: String?

  init(_ op: String, _ action: String?) {
    self.op = op
    self.action = action == "" ? nil : action
  }
}

// The custom action a call names: `$action` in its own request argument,
// never in a response.
func opAction(_ ctx: Context) -> String? {
  let req: VMap = ctx.op?.input == "data" ? ctx.reqdata : ctx.reqmatch
  guard let action = gp(req, "$action").asString, action != "" else { return nil }
  return action
}

private func opCalled(_ ctx: Context) -> Filed {
  if let opname = ctx.op?.name, opname != "" { return Filed(opname, opAction(ctx)) }
  return Filed("_", opAction(ctx))
}

// A file that a link moves is filed as its slot's own operation.
func opFiled(_ ctx: Context) -> Filed {
  return gp(ctx.transfer, "filed").asNative as? Filed ?? opCalled(ctx)
}

func opsHeld(_ ctx: Context) -> [Filed] {
  return [opCalled(ctx), opFiled(ctx)]
}

func opKeys(_ ctx: Context) -> [String] {
  return opKeys(ctx, opCalled(ctx))
}

func opKeys(_ ctx: Context, _ held: Filed) -> [String] {
  return opKeys(opEntity(ctx), held)
}

// Most specific first: `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
func opKeys(_ entity: String, _ held: Filed) -> [String] {
  let base = entity + "." + held.op
  guard let action = held.action else { return [base, held.op, "*"] }
  return [base + ":" + action, base, held.op, "*"]
}

// The name a call is filed under for a consumer to read: the first key, with
// its action cleaned as the `action` field of a record, so a sensitive key
// name masks it as well as a registered value.
func opFileKey(_ ctx: Context) -> String {
  let filed = opFiled(ctx)
  let base = opEntity(ctx) + "." + filed.op
  guard let action = filed.action else { return base }
  guard let clean = ctx.utility?.clean,
    let cleaned = gp(clean(ctx, .map(vm(("action", .string(action))))), "action").asString
  else {
    return base + ":" + action
  }
  return base + ":" + cleaned
}

private func opEntity(_ ctx: Context) -> String {
  if let opentity = ctx.op?.entity, opentity != "" { return opentity }
  if let entname = ctx.entity?.getName(), entname != "" { return entname }
  return "_"
}
