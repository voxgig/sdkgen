import { parseDigestField } from '../content/digest.js'
import { WAV_TYPE } from '../content/wav.js'
import { type AppContext, findEpisode } from '../context.js'
import { badRequest, tooLarge } from '../errors.js'
import type { UploadSlot } from '../types.js'
import { VTT_TYPE } from './episode.routes.js'

const SLOT_TYPE: Record<UploadSlot, string> = { audio: WAV_TYPE, transcript: VTT_TYPE }

export const isUploadSlot = (slot: string): slot is UploadSlot => Object.hasOwn(SLOT_TYPE, slot)

// What a caller states to open an upload of more than one request.
export interface OpenSpec {
  show_id: string
  episode_id: string
  size: number
  slot?: UploadSlot
  type?: string
  digest?: string
}

export const openBody = {
  type: 'object',
  required: ['show_id', 'episode_id', 'size'],
  properties: {
    show_id: { type: 'string' },
    episode_id: { type: 'string' },
    slot: { type: 'string', enum: ['audio', 'transcript'] },
    size: { type: 'integer', minimum: 1 },
    type: { type: 'string' },
    digest: { type: 'string' },
  },
  additionalProperties: false,
}

export function checkSpec(ctx: AppContext, spec: OpenSpec) {
  const { limits } = ctx.config
  const slot: UploadSlot = spec.slot ?? 'audio'
  findEpisode(ctx, spec.show_id, spec.episode_id)
  const type = spec.type ?? SLOT_TYPE[slot]
  if (type !== SLOT_TYPE[slot]) {
    throw badRequest(`The ${slot} slot takes ${SLOT_TYPE[slot]}, not ${type}`)
  }
  if (undefined !== spec.digest && null == parseDigestField(spec.digest)) {
    throw badRequest('digest is malformed')
  }
  const most = 'audio' === slot ? limits.audio : limits.transcript
  if (spec.size > most) throw tooLarge(`The ${slot} slot takes at most ${most} bytes`)
  return {
    show_id: spec.show_id,
    episode_id: spec.episode_id,
    size: spec.size,
    slot,
    type,
    ...(undefined === spec.digest ? {} : { digest: spec.digest }),
  }
}
