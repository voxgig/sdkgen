
import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { BaseFeature } from '../base/BaseFeature'
import { isStream } from '../../utility/MediaUtility'
import { cancelBody, idempotent, resendBody, transferOf } from '../../utility/TransferUtility'


// The SDK's own refusals: another attempt would be refused the same way.
const REFUSED = ['binary_link_refused', 'binary_redirect_refused', 'binary_source_refused',
  'binary_source_spent', 'fetch_getonly_block', 'fetch_mode_block', 'fetch_test_block', 'fetch_tls',
  'hmac_body', 'hmac_credential', 'hmac_secret', 'request_aborted']


class RetryFeature extends BaseFeature {
  version = '0.0.1'
  name = 'retry'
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
      return self._withRetry(ctx2, url, fetchdef, inner)
    }
  }


  async _withRetry(this: any, ctx: any, url: string, fetchdef: any, inner: any): Promise<any> {
    const opts = this._options
    const max = null == opts.retries ? 2 : (opts.retries | 0)
    const minDelay = null == opts.minDelay ? 50 : opts.minDelay
    const maxDelay = null == opts.maxDelay ? 2000 : opts.maxDelay
    const factor = null == opts.factor ? 2 : opts.factor

    const signal = fetchdef?.signal
    let attempt = 0
    let last: any

    for (; ;) {
      let res: any
      let threw = false
      try {
        res = await inner(ctx, url, fetchdef)
      }
      catch (err: any) {
        threw = true
        res = err
      }

      last = res

      // An abort is never retried, whatever the transport threw for it: the
      // reason need not be an Error, so decide before the retryable test.
      if (threw && true === signal?.aborted) {
        throw signal.reason
      }

      const retryable = this._retryable(res)
      if (!retryable || attempt >= max) {
        // Rethrow a thrown error to preserve pipeline semantics, otherwise
        // return the last response/error.
        if (threw) {
          throw res
        }
        return res
      }

      if (true === signal?.aborted) {
        await cancelBody(res)
        throw signal.reason
      }

      // A stream body is sent again only from its reopen, and only where the
      // method may be repeated; nothing buffers it to make it so. A file sent
      // to a link by a POST or a PATCH could be there twice.
      const streamed = isStream(fetchdef?.body)
      const posted = 'link' === transferOf(ctx, fetchdef)?.via &&
        ['PATCH', 'POST'].includes(String(fetchdef.method).toUpperCase())
      if (posted || (streamed && !idempotent(ctx, fetchdef))) {
        if (threw) {
          throw res
        }
        return res
      }
      if (streamed && 'function' !== typeof fetchdef.reopen) {
        await cancelBody(res)
        return this._spent(ctx, res)
      }

      const wait = this._backoff(res, attempt, minDelay, maxDelay, factor)
      this._track(ctx, attempt + 1, res, wait)
      await cancelBody(res)
      await this._sleep(wait, signal)
      attempt++

      if (streamed) {
        fetchdef = { ...fetchdef, body: resendBody(fetchdef).body }
      }
    }
  }


  _spent(this: any, ctx: any, res: any): Error {
    const failed = res instanceof Error ? res.message : 'status ' + res?.status
    const err = ctx.error('binary_source_spent', 'The request failed (' + failed +
      ') and is not retried: its body is a stream, which cannot be sent again.')
    Object.defineProperty(err, 'cause', { value: res, writable: true, configurable: true })
    return err
  }


  _retryable(this: any, res: any): boolean {
    if (null == res) {
      return true
    }
    if (res instanceof Error) {
      return !REFUSED.includes((res as any).code)
    }
    const status = res.status
    if ('number' !== typeof status) {
      return false
    }
    const statuses = this._options.statuses || [408, 425, 429, 500, 502, 503, 504]
    return statuses.indexOf(status) >= 0
  }


  _backoff(this: any, res: any, attempt: number, minDelay: number, maxDelay: number, factor: number): number {
    // A server-provided Retry-After wins over the computed backoff.
    const ra = this._retryAfter(res)
    if (null != ra) {
      return Math.min(maxDelay, ra)
    }
    const base = minDelay * Math.pow(factor, attempt)
    const jitter = false === this._options.jitter ? 0 : Math.floor(Math.random() * minDelay)
    return Math.min(maxDelay, base + jitter)
  }


  _retryAfter(this: any, res: any): number | null {
    if (null == res || null == res.headers) {
      return null
    }
    let v: any
    if ('function' === typeof res.headers.get) {
      v = res.headers.get('retry-after')
    }
    else {
      v = res.headers['retry-after']
    }
    if (null == v) {
      return null
    }
    return retryAfterMs(String(v), Date.now())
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


  _track(this: any, ctx: any, attempt: number, res: any, wait: number) {
    const client: any = this._client
    if (null == client._retry) {
      client._retry = { attempts: 0, retries: [] }
    }
    client._retry.attempts++
    const retries = client._retry.retries
    retries.push({
      attempt,
      status: res && res.status,
      error: res instanceof Error ? ctx.utility.clean(ctx, res.message) : undefined,
      wait,
    })
    const max = null == this._options.max ? 1000 : this._options.max
    while (0 < retries.length && max < retries.length) {
      retries.shift()
    }
  }
}


const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']

const IMF_FIXDATE =
  /^(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), (\d{2}) ([A-Z][a-z]{2}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$/


// RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else null.
function retryAfterMs(value: string, now: number): number | null {
  const s = value.replace(/^[ \t]+|[ \t]+$/g, '')
  if (/^[0-9]+$/.test(s)) {
    return Number(s) * 1000
  }
  const m = IMF_FIXDATE.exec(s)
  const month = null == m ? -1 : MONTHS.indexOf(m[2])
  if (null == m || month < 0 || +m[1] < 1 || 31 < +m[1] ||
    23 < +m[4] || 59 < +m[5] || 60 < +m[6]) {
    return null
  }
  const at = Date.UTC(+m[3], month, +m[1], +m[4], +m[5], +m[6])
  return Math.max(0, at - now)
}


export {
  RetryFeature
}
