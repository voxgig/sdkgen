
import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { BaseFeature } from '../base/BaseFeature'
import { readAhead } from '../../utility/ResultBodyUtility'
import { cancelBody, timedTransfer, transferOf } from '../../utility/TransferUtility'


// Per-request timeout. Wraps the active transport and races each attempt,
// its answer's body included, against a deadline; if the deadline wins, the
// request resolves to a timeout error instead of hanging. The controller
// behind `fetchdef.signal` cancels a live `fetch` at the deadline or at the
// caller's own abort, while the mock transport simply loses the race.
class TimeoutFeature extends BaseFeature {
  version = '0.0.1'
  name = 'timeout'
  active = true

  _client?: ProjectNameSDK
  _options: any = {}


  init(ctx: Context, options: FeatureOptions): void | Promise<any> {
    this._client = ctx.client
    this._options = options || {}
    this.active = (options as any).active

    if (!this.active) {
      return
    }

    const self = this
    const utility = ctx.utility
    const inner = utility.fetcher

    utility.fetcher = async function (ctx2: any, url: string, fetchdef: any) {
      return self._withTimeout(ctx2, url, fetchdef, inner)
    }
  }


  async _withTimeout(this: any, ctx: any, url: string, fetchdef: any, inner: any): Promise<any> {
    // A file transfer is bounded by its connect and idle limits instead.
    if (null != transferOf(ctx, fetchdef)) {
      return timedTransfer(ctx, fetchdef, (def: any) => inner(ctx, url, def))
    }

    const ms = null == this._options.ms ? 30000 : this._options.ms
    if (0 >= ms) {
      return inner(ctx, url, fetchdef)
    }

    // Attach an abort signal so a real fetch can be cancelled on timeout.
    let controller: any
    const caller = fetchdef.signal
    let follow: any
    if ('function' === typeof (globalThis as any).AbortController) {
      controller = new (globalThis as any).AbortController()
      fetchdef = { ...fetchdef, signal: controller.signal }
      if (null != caller) {
        follow = () => controller.abort(caller.reason)
        if (caller.aborted) {
          follow()
        }
        else {
          caller.addEventListener('abort', follow, { once: true })
        }
      }
    }

    let timer: any
    let late: any
    const timeout = new Promise((resolve) => {
      const schedule = this._options.setTimer
      const fn = () =>
        resolve(late = ctx.error('timeout', 'Request exceeded timeout of ' + ms + 'ms'))
      if ('function' === typeof schedule) {
        timer = schedule(fn, ms)
      }
      else {
        timer = setTimeout(fn, ms)
      }
    })

    try {
      const sent = Promise.resolve().then(() => inner(ctx, url, fetchdef))
        .then((res: any) => null == late ? readAhead(ctx, res, timeout) : res)
      const res = await Promise.race([sent, timeout])

      if (res instanceof Error && (res as any).code === 'timeout') {
        // A transport that does not heed the abort still answers; that is let go.
        sent.then(cancelBody, () => undefined)
        if (null != controller) {
          try { controller.abort() } catch (_e) { }
          this._track(ctx, ms)
        }
      }

      return res
    }
    finally {
      const clear = this._options.clearTimer
      if ('function' === typeof clear) {
        clear(timer)
      }
      else if (null != timer) {
        clearTimeout(timer)
      }
      if (null != follow) {
        caller.removeEventListener('abort', follow)
      }
    }
  }


  _track(this: any, ctx: any, ms: number) {
    const client: any = this._client
    if (null == client._timeout) {
      client._timeout = { count: 0, ms }
    }
    client._timeout.count++
  }
}


export {
  TimeoutFeature
}
