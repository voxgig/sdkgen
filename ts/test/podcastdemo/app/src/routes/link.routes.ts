import type { FastifyInstance, FastifyRequest } from 'fastify'
import { WAV_TYPE } from '../content/wav.js'
import { type AppContext, episodeSlot, episodeView, findEpisode } from '../context.js'
import { badRequest, notFound } from '../errors.js'
import type { Storage } from '../storage.js'
import { newId } from '../store/RecordStore.js'
import { slotKey } from '../store/SlotStore.js'
import type { Episode, StorageSession } from '../types.js'

type EpisodeParams = { Params: { show_id: string; episode_id: string } }

const completeBody = {
  type: 'object',
  required: ['upload_id'],
  properties: { upload_id: { type: 'string' } },
  additionalProperties: false,
}

// Links to the storage, which serves and takes the audio in the API's place.
export default function linkRoutes(ctx: AppContext, storage: Storage) {
  const item = '/api/show/:show_id/episode/:episode_id'
  const found = ({ params }: FastifyRequest<EpisodeParams>) =>
    findEpisode(ctx, params.show_id, params.episode_id)

  const open = (way: StorageSession['way'], { show_id, id }: Episode) =>
    storage.open({
      way,
      key: episodeSlot(id, 'audio'),
      type: WAV_TYPE,
      episode_id: id,
      record: () => episodeView(ctx, findEpisode(ctx, show_id, id)),
    })

  return async (fastify: FastifyInstance) => {
    fastify.get<EpisodeParams>(`${item}/audio-download-link`, async (request, reply) => {
      const episode = found(request)
      const key = episodeSlot(episode.id, 'audio')
      const slot = ctx.slots.get(key)
      if (!slot) throw notFound('Audio of episode', episode.id)
      reply.header('cache-control', 'no-store')
      return {
        ...storage.link('GET', key),
        size: slot.info.size,
        type: slot.info.type,
        sha256: (await slot.content.sha256()).toString('hex'),
      }
    })

    fastify.post<EpisodeParams>(`${item}/audio-upload-link`, async (request, reply) => {
      const upload_id = newId()
      const key = slotKey('incoming', found(request).id, upload_id)
      return reply.code(201).send({
        ...storage.link('PUT', key, WAV_TYPE),
        method: 'PUT',
        headers: { 'content-type': WAV_TYPE },
        upload_id,
      })
    })

    fastify.post<EpisodeParams & { Body: { upload_id: string } }>(
      `${item}/audio-upload-complete`,
      { schema: { body: completeBody } },
      async (request) => {
        const episode = found(request)
        const key = slotKey('incoming', episode.id, request.body.upload_id)
        const slot = ctx.slots.get(key)
        if (!slot) throw badRequest('No file has arrived at the upload link')
        await ctx.slots.put(episodeSlot(episode.id, 'audio'), slot.content)
        ctx.slots.delete(key)
        return episodeView(ctx, episode)
      },
    )

    fastify.post<EpisodeParams>(`${item}/audio-session`, async (request) => {
      const { url, expires_at } = open('graph', found(request))
      return { uploadUrl: url, expirationDateTime: expires_at, nextExpectedRanges: ['0-'] }
    })

    fastify.post<EpisodeParams>(`${item}/audio-resumable`, async (request, reply) =>
      reply.code(200).header('location', open('google', found(request)).url).send(),
    )
  }
}
