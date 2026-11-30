
import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { BaseFeature } from '../base/BaseFeature'
import { opAction, opKeys } from '../../utility/OpKeyUtility'


class RbacFeature extends BaseFeature {
  version = '0.0.1'
  name = 'rbac'
  active = true

  _client?: ProjectNameSDK
  _options: any = {}
  _granted: Set<string> = new Set()


  init(ctx: Context, options: FeatureOptions): void | Promise<any> {
    this._client = ctx.client
    this._options = options || {}
    this.active = (options as any).active

    this._granted = new Set()
    const perms = this._options.permissions || []
    for (const p of perms) {
      this._granted.add(p)
    }
  }


  PrePoint(this: any, ctx: any) {
    if (!this.active) {
      return
    }

    const required = this._required(ctx)
    if (null == required) {
      if (true === this._options.deny) {
        return this._reject(ctx, '<default-deny>')
      }
      return
    }

    if (this._granted.has('*') || this._granted.has(required)) {
      this._track(ctx, required, true)
      return
    }

    return this._reject(ctx, required)
  }


  _required(this: any, ctx: any): string | null {
    const rules = this._options.rules || {}
    for (const key of opKeys(ctx)) {
      if (null != rules[key]) {
        return rules[key]
      }
    }
    return null
  }


  _reject(this: any, ctx: any, required: string) {
    this._track(ctx, required, false)
    const err = ctx.error('rbac_denied',
      'Permission "' + required + '" required for operation "' +
      this._opname(ctx) + '"')
    // Short-circuit endpoint resolution; the pipeline surfaces this error.
    ctx.out.point = err
    return err
  }


  _track(this: any, ctx: any, required: string, allowed: boolean) {
    const client: any = this._client
    if (null == client._rbac) {
      client._rbac = { allowed: 0, denied: 0, last: undefined }
    }
    client._rbac[allowed ? 'allowed' : 'denied']++
    const last: any = { required, allowed, op: ctx.op && ctx.op.name }
    const action = opAction(ctx)
    if (null != action) {
      last.action = action
    }
    client._rbac.last = ctx.utility.clean(ctx, last)
  }


  _opname(this: any, ctx: any): string {
    const name = (ctx.op && ctx.op.name) || '?'
    const action = opAction(ctx)
    return null == action ? name : name + ':' + action
  }
}


export {
  RbacFeature
}
