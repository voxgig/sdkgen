
import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { BaseFeature } from '../base/BaseFeature'
import { bareOf } from '../../utility/OriginUtility'


class RatelimitFeature extends BaseFeature {
  version = '0.0.1'
  name = 'ratelimit'
  active = true

  _client?: ProjectNameSDK
  _options: any = {}
  _tokens = 0
  _last = 0


  init(ctx: Context, options: FeatureOptions): void | Promise<any> {
    this._client = ctx.client
    this._options = options || {}
    this.active = (options as any).active

    if (!this.active) {
      return
    }

    const burst = null == this._options.burst ? (this._options.rate || 5) : this._options.burst
    this._tokens = burst
    this._last = this._now()

    const self = this
    const utility = ctx.utility
    const inner = utility.fetcher

    // A request to another origin is not the API's to pace.
    utility.fetcher = async function (ctx2: any, url: string, fetchdef: any) {
      if (null == bareOf(ctx2, url, fetchdef)) {
        await self._acquire(ctx2, fetchdef?.signal)
      }
      return inner(ctx2, url, fetchdef)
    }
  }


  async _acquire(this: any, ctx: any, signal?: any): Promise<void> {
    const rate = this._options.rate || 5
    const burst = null == this._options.burst ? rate : this._options.burst

    // Refill, then reserve this call's token before any wait: a negative
    // count is the calls already queued, so overlapping calls pace in turn.
    const now = this._now()
    const elapsed = now - this._last
    this._last = now
    this._tokens = Math.min(burst, this._tokens + (elapsed / 1000) * rate) - 1

    if (this._tokens >= 0) {
      return
    }

    const waitMs = Math.ceil((-this._tokens / rate) * 1000)
    this._track(ctx, waitMs)
    await this._sleep(waitMs, signal)
  }


  _now(this: any): number {
    const now = this._options.now
    if ('function' === typeof now) {
      return now()
    }
    return Date.now()
  }


  _sleep(this: any, ms: number, signal?: any): Promise<void> {
    if (null == ms || 0 >= ms) {
      return Promise.resolve()
    }
    const sleep = this._options.sleep
    if ('function' === typeof sleep) {
      return this._untilAbort(Promise.resolve(sleep(ms)), signal)
    }
    let timer: any
    return this._untilAbort(new Promise((r) => { timer = setTimeout(r, ms) }), signal,
      () => clearTimeout(timer))
  }


  _track(this: any, ctx: any, waitMs: number) {
    const client: any = this._client
    if (null == client._ratelimit) {
      client._ratelimit = { throttled: 0, waitMs: 0 }
    }
    client._ratelimit.throttled++
    client._ratelimit.waitMs += waitMs
  }
}


export {
  RatelimitFeature
}
