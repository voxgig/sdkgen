

const { BaseFeature } = require('../base/BaseFeature')
const { opAction, opFiled, opKeys } = require('../../utility/OpKeyUtility')


// Client-side role/permission enforcement. Before an operation resolves its
// endpoint, the required permission for that entity+operation is checked
// against the permissions the client holds; a disallowed call is
// short-circuited with an `rbac_denied` error and never touches the
// network. Required permissions come from `rules` (keyed by
// `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, or `*`, most specific
// first); the default when no rule matches is
// controlled by `deny` (default: allow when unspecified). Held permissions
// are the `permissions` list (a `*` grants everything).
class RbacFeature extends BaseFeature {
  version = '0.0.1'
  name = 'rbac'
  active = true

  _client
  _options = {}
  _granted = new Set()


  init(ctx, options) {
    this._client = ctx.client
    this._options = options || {}
    this.active = options.active

    this._granted = new Set()
    const perms = this._options.permissions || []
    for (const p of perms) {
      this._granted.add(p)
    }
  }


  PrePoint(ctx) {
    if (!this.active) {
      return
    }

    const required = this._required(ctx)
    if (0 === required.length) {
      // No rule: honour the default policy.
      if (true === this._options.deny) {
        return this._reject(ctx, '<default-deny>')
      }
      return
    }

    const missing = this._granted.has('*') ? undefined :
      required.find((permission) => !this._granted.has(permission))
    if (null == missing) {
      this._track(ctx, required[0], true)
      return
    }

    return this._reject(ctx, missing)
  }


  // What the rules ask of the call's own operation and, for a file that a link
  // moves, of the slot's.
  _required(ctx) {
    const rules = this._options.rules || {}
    const asked = [opKeys(ctx), opKeys(ctx, opFiled(ctx))]
      .map((keys) => keys.map((key) => rules[key]).find((rule) => null != rule))
    return asked.filter((rule, i) => null != rule && i === asked.indexOf(rule))
  }


  _reject(ctx, required) {
    this._track(ctx, required, false)
    const err = ctx.error('rbac_denied',
      'Permission "' + required + '" required for operation "' +
      this._opname(ctx) + '"')
    // Short-circuit endpoint resolution; the pipeline surfaces this error.
    ctx.out.point = err
    return err
  }


  _track(ctx, required, allowed) {
    const client = this._client
    if (null == client._rbac) {
      client._rbac = { allowed: 0, denied: 0, last: undefined }
    }
    client._rbac[allowed ? 'allowed' : 'denied']++
    const last = { required, allowed, op: ctx.op && ctx.op.name }
    const action = opAction(ctx)
    if (null != action) {
      last.action = action
    }
    client._rbac.last = ctx.utility.clean(ctx, last)
  }


  _opname(ctx) {
    const name = (ctx.op && ctx.op.name) || '?'
    const action = opAction(ctx)
    return null == action ? name : name + ':' + action
  }
}


module.exports = {
  RbacFeature
}
