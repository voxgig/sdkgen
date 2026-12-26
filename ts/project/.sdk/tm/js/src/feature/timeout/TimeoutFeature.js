

const { BaseFeature } = require('../base/BaseFeature')
const { readAhead } = require('../../utility/ResultBodyUtility')
const { cancelBody, timedTransfer, transferOf } = require('../../utility/TransferUtility')


// Per-request timeout. Wraps the active transport and races each attempt,
// its answer's body included, against a deadline; if the deadline wins, the
// request resolves to a timeout error instead of hanging. The controller
// behind `fetchdef.signal` cancels a live `fetch` at the deadline or at the
// caller's own abort, while the mock transport simply loses the race.
class TimeoutFeature extends BaseFeature {
  version = '0.0.1'
  name = 'timeout'
  active = true

  _client
  _options = {}


  init(ctx, options) {
    this._client = ctx.client
    this._options = options || {}
    this.active = options.active

    if (!this.active) {
      return
    }

    const self = this
    const utility = ctx.utility
    const inner = utility.fetcher

    utility.fetcher = async function (ctx2, url, fetchdef) {
      return self._withTimeout(ctx2, url, fetchdef, inner)
    }
  }


  async _withTimeout(ctx, url, fetchdef, inner) {
    // A file transfer is bounded by its connect and idle limits instead.
    if (null != transferOf(ctx, fetchdef)) {
      return timedTransfer(ctx, fetchdef, (def) => inner(ctx, url, def))
    }

    const ms = null == this._options.ms ? 30000 : this._options.ms
    if (0 >= ms) {
      return inner(ctx, url, fetchdef)
    }

    // Attach an abort signal so a real fetch can be cancelled on timeout.
    let controller
    const caller = fetchdef.signal
    let follow
    if ('function' === typeof globalThis.AbortController) {
      controller = new globalThis.AbortController()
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

    let timer
    let late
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
        .then((res) => null == late ? readAhead(ctx, res, timeout) : res)
      const res = await Promise.race([sent, timeout])

      if (res instanceof Error && res.code === 'timeout') {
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


  _track(ctx, ms) {
    const client = this._client
    if (null == client._timeout) {
      client._timeout = { count: 0, ms }
    }
    client._timeout.count++
  }
}


module.exports = {
  TimeoutFeature
}
