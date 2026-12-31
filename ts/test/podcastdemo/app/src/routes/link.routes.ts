import type { FastifyInstance, FastifyRequest } from 'fastify'
import { WAV_TYPE } from '../content/wav.js'
import { type AppContext, episodeSlot, episodeView, findEpisode, incomingSlot } from '../context.js'
import { badRequest, notFound, tooManyUploads } from '../errors.js'
import type { Storage } from '../storage.js'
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
  const { sessions, sessionTtlMs } = ctx.config.limits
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
      const { id: episode_id } = found(request)
      if (ctx.incoming.count() >= sessions) throw tooManyUploads()
      const upload_id = ctx.incoming.add({ episode_id, expires: Date.now() + sessionTtlMs })
      return reply.code(201).send({
        ...storage.link('PUT', incomingSlot(upload_id), WAV_TYPE),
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
        const { upload_id } = request.body
        const own = ctx.incoming.get(upload_id)?.episode_id === episode.id
        const slot = own ? ctx.slots.get(incomingSlot(upload_id)) : undefined
        if (!slot) throw badRequest('No file has arrived at the upload link')
        await ctx.slots.put(episodeSlot(episode.id, 'audio'), slot.content)
        ctx.incoming.delete(upload_id)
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
