import type { Context } from '../../../../types'

import {
  answeredFile, bodyFailure, capabilityForms, contentCoding, contentRange, numericOption,
} from '../../../../utility/TransferUtility'
import { featurePath } from '../../../../utility/OptionUtility'
import { ringAt } from '../../../../utility/RingUtility'


const ATTEMPTS = 5

// Failures another attempt cannot mend.
const FINAL = ['binary_truncated', 'binary_too_large', 'binary_digest_mismatch',
  'binary_type_unexpected', 'binary_changed', 'binary_range_ignored', 'binary_resume_invalid',
  'binary_path_refused', 'binary_exists', 'request_aborted', 'request_status',
  'binary_link_refused', 'binary_link_missing', 'binary_link_expired', 'binary_link_failed']


type Token = {
  binary$: 'resume'
  entity: string
  match: Record<string, any>
  slot: string
  part: string
  offset: number
  size: number
  etag: string
  sha256: string
  // Of a link the caller gave: nothing else could find the file again.
  url?: string
}


// Only a strong validator names one version of a file.
function strong(etag: any): boolean {
  return 'string' === typeof etag && /^"[^"]*"$/.test(etag.trim())
}


// A partial answer that continues a partial file: the same strong
// validator, from the offset, to the end of the file. The file's length, or
// undefined where it does not continue; one not yet known is the answer's.
function continues(env: any, res: any, offset: number, total: number | undefined,
  etag: string): number | undefined {
  const range = contentRange(env.headerValue(res?.headers, 'content-range'))
  if (206 !== res?.status || !strong(etag) || env.headerValue(res.headers, 'etag').trim() !== etag ||
    null == range || range.first !== offset) {
    return undefined
  }
  const end = total ?? range.total ?? range.last + 1
  return (null == total || range.total === total) && range.last === end - 1 ? end : undefined
}


function sorted(value: any): string {
  return JSON.stringify(value, (_k, v) => null != v && 'object' === typeof v && !Array.isArray(v) ?
    Object.keys(v).sort().reduce((o: any, k) => { o[k] = v[k]; return o }, {}) : v)
}


// A match as a token holds it, without what holds itself, which no call sends.
function sendable(match: any): Record<string, any> {
  return Object.fromEntries(Object.entries(match || {}).filter(([, val]) => null == ringAt(val)))
}


function invalid(ctx: Context, why: string): Error {
  return ctx.error('binary_resume_invalid', 'The resume token does not fit this download: ' + why + '.')
}


// A link signed anew names its file by another query. The token an error
// carries holds the masked text of its URL.
function sameLink(ctx: Context, held: any, url: string | undefined): boolean {
  if (null == held || null == url) {
    return held === url || (null == held && null == url)
  }
  if (held === url || held === ctx.utility.clean(ctx, url)) {
    return true
  }
  try {
    const [a, b] = [new URL(held), new URL(url)]
    return a.origin === b.origin && a.pathname === b.pathname
  }
  catch (_e) {
    return false
  }
}


// A token the caller kept, checked against the call that would use it.
function check(ctx: Context, token: any,
  call: { entity: string, match: any, slot: string, url?: string }): Token {
  if (null == token || 'object' !== typeof token || 'resume' !== token.binary$) {
    throw invalid(ctx, 'it is not a resume token')
  }
  if (token.entity !== call.entity || token.slot !== call.slot) {
    throw invalid(ctx, 'it is for another entity or slot')
  }
  // The token an error carries is a cleaned copy, its match too.
  const match = sendable(call.match)
  const matches = [match, ctx.utility.clean(ctx, match)].map(sorted)
  if (!matches.includes(sorted(token.match || {}))) {
    throw invalid(ctx, 'it is for another record')
  }
  if (!sameLink(ctx, token.url, call.url)) {
    throw invalid(ctx, 'it is for a file at another link')
  }
  if (!strong(token.etag)) {
    throw invalid(ctx, 'it holds no strong validator')
  }
  if (!Number.isSafeInteger(token.offset) || !Number.isSafeInteger(token.size) ||
    token.offset < 1 || token.size <= token.offset) {
    throw invalid(ctx, 'its offset is not within its size')
  }
  if ('string' !== typeof token.sha256 || !/^[A-Za-z0-9+/]{43}=$/.test(token.sha256)) {
    throw invalid(ctx, 'it does not bind its partial file\'s content')
  }
  return {
    binary$: 'resume', entity: token.entity, match: JSON.parse(JSON.stringify(token.match || {})),
    slot: token.slot, part: String(token.part), offset: token.offset, size: token.size,
    etag: token.etag, sha256: token.sha256,
  }
}


// A download into a file that survives a broken body: asked again from the
// verified offset with If-Range, appended where the answer is the same
// version, restarted from zero where it is not, and never a file that joins
// one version to another. Runs in the receive step, so the operation is still one.
async function receive(feature: any, env: any, ctx: any, response: any,
  transfer: Record<string, any>, expect: any, out: any): Promise<void> {
  const opts = feature._options
  const from: Token | undefined = transfer.resumeFrom
  // A range the caller asked for is one answer, never resumed.
  const attempts = null != transfer.range && null == from ? 1 :
    numericOption(opts.attempts, ATTEMPTS, 1)
  const restart = false !== opts.restart
  const hasher = (digest: any) => null == digest ? undefined :
    feature._plugins.digest?.hasher(digest.algorithm)
  const shorts = new WeakSet<object>()
  const owner = transfer.owner ?? ctx.entity

  let res = response
  let etag = env.headerValue(res.headers, 'etag').trim()
  let total: number | undefined = expect.length
  let digest: any = expect.digest
  let offset = 0
  // A continuation's own digest: of its part, never of the file.
  let part: { digest: any, hash: any } | undefined

  const fail = async (failure: any): Promise<never> => {
    const err = bodyFailure(ctx, failure, offset, total)
    await env.cancelBody(res)
    // A partial is kept only while it holds exactly the bytes its token binds.
    const keep = true === transfer.keepPartial && 0 < offset && offset === out.size() &&
      strong(etag) && null != total && offset < total && 'binary_digest_mismatch' !== err?.code
    if (keep) {
      await out.keep()
      const token = {
        binary$: 'resume', entity: owner?.name, match: JSON.parse(JSON.stringify(sendable(ctx.match))),
        slot: transfer.slot, part: out.part, offset, size: total, etag, sha256: out.sha256(),
        ...(null == owner?._url ? {} : { url: owner._url }),
      }
      if (null != token.url) {
        capabilityForms(ctx, new URL(token.url)).forEach((form) => ctx.utility.cleanAdd(ctx, form))
      }
      feature._keepToken(owner, transfer.slot, token)
      err.resume = JSON.parse(JSON.stringify(token))
    }
    else {
      await out.abort()
      feature._dropToken(owner, transfer.slot, out.part)
    }
    throw err
  }

  // The Content-Digest a continuation offers, checked over its own bytes.
  const partOf = async (answer: any) => {
    const offered = '' !== contentCoding(answer.headers) || null == feature._plugins.digest ?
      undefined : env.offeredDigest(env.headerValue(answer.headers, 'content-digest'))
    if (true === offered?.invalid) {
      await fail(ctx.error('binary_digest_mismatch', 'The server\'s ' + offered.algorithm +
        ' digest is not a base64 value.'))
    }
    part = null == offered ? undefined : { digest: offered, hash: hasher(offered) }
  }

  // A whole answer (a 200) replaces whatever the partial held.
  const whole = async (answer: any, ex: any) => {
    await out.truncate()
    offset = 0
    total = ex.length
    digest = ex.digest
    etag = env.headerValue(answer.headers, 'etag').trim()
  }

  // A token's partial takes only its continuation, or a whole file where a
  // restart is allowed; anything else leaves it as it was.
  if (null != from) {
    if (null != continues(env, res, from.offset, from.size, from.etag)) {
      offset = from.offset
      total = from.size
      digest = true === expect.coded ? undefined : transfer.digest ??
        env.offeredDigest(env.headerValue(res.headers, 'repr-digest'))
      if (true === digest?.invalid) {
        await fail(ctx.error('binary_digest_mismatch', 'The server\'s ' + digest.algorithm +
          ' digest is not a base64 value.'))
      }
      if (null == feature._plugins.digest) {
        digest = undefined
      }
      // Only a digest of the whole file can stand for it.
      if (null == digest && true === opts.requireDigest) {
        await env.cancelBody(res)
        await out.keep()
        throw ctx.error('binary_digest_required', 'The server offered no digest of the whole ' +
          'file with the rest of it, and this SDK requires one (option ' +
          featurePath('binary', 'requireDigest') + ').')
      }
      await partOf(res)
      transfer.restarted = false
    }
    else if (206 === res.status || !restart) {
      await env.cancelBody(res)
      await out.keep()
      throw 206 === res.status ? invalid(ctx, 'the server answered a range other than the ' +
        'rest of the file') : etag !== from.etag ?
        ctx.error('binary_changed', 'The file changed since the partial was kept.') :
        invalid(ctx, 'the server answered the whole file where the rest was asked for')
    }
    else {
      try {
        await whole(res, expect)
      }
      catch (err) {
        await fail(err)
      }
      transfer.restarted = true
    }
  }

  let hash = hasher(digest)
  if (null != hash && 0 < offset) {
    try {
      for await (const chunk of out.read()) {
        hash.update(chunk)
      }
    }
    catch (err) {
      // Raised as it is, past fail(): the answer in hand is still let go.
      await env.cancelBody(res)
      throw err
    }
  }
  transfer.total = total
  transfer.count = offset

  // One answer's body appended to the partial: undefined when it is whole.
  const drain = async (): Promise<any> => {
    try {
      for await (const chunk of env.bodyChunks(res)) {
        if (null != total && total < offset + chunk.byteLength) {
          throw ctx.error('binary_truncated', 'The server sent more than the ' + total +
            ' bytes it declared.')
        }
        if (null != expect.cap && expect.cap < offset + chunk.byteLength) {
          throw ctx.error('binary_too_large', 'response: body is longer than ' +
            expect.capName + ' (' + expect.cap + ' bytes)')
        }
        hash?.update(chunk)
        part?.hash?.update(chunk)
        await out.write(chunk)
        offset += chunk.byteLength
        transfer.count = offset
        transfer.tick()
      }
    }
    catch (err) {
      return err
    }
    if (null != total && offset !== total) {
      const short = ctx.error('binary_truncated', 'The server sent ' + offset + ' of the ' +
        total + ' bytes it declared.')
      shorts.add(short)
      return short
    }
    return undefined
  }

  const resumable = (err: any) => null != err && (shorts.has(err) || !FINAL.includes(err?.code)) &&
    true !== ctx.ctrl?.signal?.aborted

  // The rest of the file asked again, from what is verified so far: by its
  // link where it has one.
  const again = async (): Promise<any> => {
    const range = 'bytes=' + offset + '-' + (null == total ? '' : String(total - 1))
    if ('function' === typeof transfer.again) {
      try {
        return await transfer.again(ctx, { range, 'if-range': etag })
      }
      catch (err) {
        return err
      }
    }
    const def = ctx.utility.makeFetchDef(ctx)
    if (def instanceof Error) {
      return def
    }
    const headers: Record<string, any> = {}
    for (const [name, value] of Object.entries(def.headers || {})) {
      if (!['range', 'if-range'].includes(name.toLowerCase())) {
        headers[name] = value
      }
    }
    headers.range = range
    headers['if-range'] = etag
    def.headers = headers
    try {
      return await ctx.utility.fetcher(ctx, def.url, def)
    }
    catch (err) {
      return err
    }
  }

  let attempt = (transfer.attempt || 0) + 1
  transfer.attempt = attempt
  for (let failure = await drain(); null != failure; failure = await drain()) {
    if (!resumable(failure) || 0 === offset || !strong(etag) || attempts <= attempt) {
      await fail(failure)
    }

    for (; ;) {
      transfer.attempt = attempt + 1
      const next = await again()
      attempt = transfer.attempt
      if (null == next || next instanceof Error) {
        if (attempts <= attempt || (null != next && !resumable(next))) {
          await fail(next ?? failure)
        }
        continue
      }

      if (206 === next.status) {
        const end = continues(env, next, offset, total, etag)
        if (null == end) {
          res = next
          await fail(ctx.error('binary_truncated', 'The server answered a resume with a range ' +
            'other than the rest of the file.'))
        }
        res = next
        total = end
        transfer.total = total
        try {
          answeredFile(ctx, next.headers, false !== opts.identity, transfer.media)
        }
        catch (err) {
          await fail(err)
        }
        await partOf(next)
        transfer.restarted = false
        break
      }

      if (200 === next.status) {
        const answered = env.headerValue(next.headers, 'etag').trim()
        if (!restart && answered !== etag) {
          res = next
          await fail(ctx.error('binary_changed', 'The file changed during the download, and ' +
            'this SDK does not restart one (option restart: false).'))
        }
        let ex: any
        const asked = transfer.range
        transfer.range = undefined
        try {
          ex = feature._expect(ctx, next, transfer, 'sink')
        }
        catch (err) {
          res = next
          await fail(err)
        }
        finally {
          transfer.range = asked
        }
        res = next
        part = undefined
        try {
          await whole(next, ex)
        }
        catch (err) {
          // Raised as it is, past fail(): the answer in hand and the partial
          // are still let go.
          await env.cancelBody(res)
          await out.abort()
          feature._dropToken(owner, transfer.slot, out.part)
          throw err
        }
        expect = ex
        hash = hasher(digest)
        transfer.total = total
        transfer.count = 0
        transfer.restarted = true
        break
      }

      res = next
      await fail(ctx.error('binary_truncated', 'The download broke at ' + offset +
        (null == total ? '' : ' of ' + total) + ' bytes, and a resume was answered with status ' +
        next.status + '.'))
    }
  }

  const sent = part as { digest: any, hash: any } | undefined
  if (null != sent?.hash && sent.hash.digest() !== sent.digest.value) {
    await fail(ctx.error('binary_digest_mismatch', 'The rest of the file does not match its ' +
      sent.digest.algorithm + ' digest.'))
  }

  if (null != hash) {
    if (hash.digest() !== digest.value) {
      await fail(ctx.error('binary_digest_mismatch', 'The file does not match its ' +
        digest.algorithm + ' digest.'))
    }
    transfer.info = { ...(transfer.info || {}), digest: { algorithm: digest.algorithm, verified: true } }
  }
  else if (null != digest) {
    transfer.info = { ...(transfer.info || {}), digest: { algorithm: digest.algorithm, verified: false } }
  }

  try {
    await out.commit()
  }
  catch (err) {
    await out.abort()
    throw err
  }
  feature._dropToken(owner, transfer.slot, out.part)
}


const binaryResume = {
  name: 'resume',
  check,
  receive,
}


export {
  binaryResume,
}
