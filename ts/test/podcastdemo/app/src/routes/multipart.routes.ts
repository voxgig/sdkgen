import type { FastifyInstance } from 'fastify'
import { BufferContent, collect } from '../content/content.js'
import { checkDigest } from '../content/digest.js'
import { type AppContext, episodeSlot, episodeView, findEpisode } from '../context.js'
import { badRequest, notFound, tooManyUploads } from '../errors.js'
import type { Storage } from '../storage.js'
import { type Slot, slotKey } from '../store/SlotStore.js'
import type { Multipart } from '../types.js'
import { checkSpec, openBody, type OpenSpec } from './open.js'

interface Part {
  part_number: number
  etag: string
}

type MultipartParams = { Params: { multipart_id: string } }
type PartParams = { Params: { multipart_id: string; part_number: number } }

const partParams = {
  type: 'object',
  properties: { part_number: { type: 'integer', minimum: 1 } },
}

const completeBody = {
  type: 'object',
  required: ['parts'],
  properties: {
    parts: {
      type: 'array',
      items: {
        type: 'object',
        required: ['part_number', 'etag'],
        properties: { part_number: { type: 'integer' }, etag: { type: 'string' } },
        additionalProperties: false,
      },
    },
  },
  additionalProperties: false,
}

// An upload in parts: the storage takes them, each by a link of its own, and
// the API joins them.
export default function multipartRoutes(ctx: AppContext, storage: Storage) {
  const { sessions, sessionTtlMs, partSize } = ctx.config.limits

  const find = (id: string): Multipart => {
    const multipart = ctx.multiparts.get(id)
    if (!multipart) throw notFound('Upload', id)
    return multipart
  }

  const view = (id: string, { expires, ...stated }: Multipart) => ({
    id,
    ...stated,
    part_size: partSize,
    expires_at: new Date(expires).toISOString(),
  })

  const partKey = (id: string, number: number) => slotKey('multipart', id, String(number))

  // Every part there has to be, with what the storage holds of it.
  const partsOf = (id: string, { size }: Multipart): { part_number: number; slot?: Slot }[] =>
    Array.from({ length: Math.ceil(size / partSize) }, (_, i) => ({
      part_number: i + 1,
      slot: ctx.slots.get(partKey(id, i + 1)),
    }))

  return async (fastify: FastifyInstance) => {
    fastify.post<{ Body: OpenSpec }>(
      '/api/multipart',
      { schema: { body: openBody } },
      async (request, reply) => {
        const checked = checkSpec(ctx, request.body)
        if (ctx.multiparts.count() >= sessions) throw tooManyUploads()
        const multipart = { ...checked, expires: Date.now() + sessionTtlMs }
        return reply.code(201).send(view(ctx.multiparts.add(multipart), multipart))
      },
    )

    fastify.get<MultipartParams>('/api/multipart/:multipart_id', async (request) => {
      const id = request.params.multipart_id
      return view(id, find(id))
    })

    fastify.delete<MultipartParams>('/api/multipart/:multipart_id', async (request, reply) => {
      const id = request.params.multipart_id
      find(id)
      ctx.multiparts.delete(id)
      return reply.code(204).send()
    })

    fastify.get<MultipartParams>('/api/multipart/:multipart_id/part', async (request) => {
      const id = request.params.multipart_id
      return partsOf(id, find(id)).flatMap(({ part_number, slot }) =>
        slot ? [{ part_number, etag: slot.info.etag, size: slot.info.size }] : [],
      )
    })

    fastify.post<PartParams>(
      '/api/multipart/:multipart_id/part/:part_number',
      { schema: { params: partParams } },
      async (request, reply) => {
        const { multipart_id: id, part_number } = request.params
        const count = partsOf(id, find(id)).length
        if (part_number > count) throw badRequest(`The upload has ${count} part(s)`)
        const { url, expires_at } = storage.link('PUT', partKey(id, part_number))
        return reply.code(201).send({ upload_url: url, expires_at })
      },
    )

    fastify.post<MultipartParams & { Body: { parts: Part[] } }>(
      '/api/multipart/:multipart_id/complete',
      { schema: { body: completeBody } },
      async (request) => {
        const id = request.params.multipart_id
        const multipart = find(id)
        const stated = new Map(request.body.parts.map((p) => [p.part_number, p.etag]))
        const parts = partsOf(id, multipart)
        const missing = parts.filter(
          ({ part_number, slot }) => !slot || stated.get(part_number) !== slot.info.etag,
        )
        if (0 < missing.length) {
          throw badRequest(`Parts are missing: ${missing.map((p) => p.part_number).join(', ')}`)
        }
        for (const { part_number, slot } of parts) {
          const size = Math.min(partSize, multipart.size - (part_number - 1) * partSize)
          if (slot!.info.size !== size) {
            throw badRequest(`Part ${part_number} is ${slot!.info.size} bytes long, not ${size}`)
          }
        }

        const whole = Buffer.concat(
          await Promise.all(parts.map(({ slot }) => collect(slot!.content.read(0, slot!.info.size)))),
        )
        if (multipart.digest && 'mismatch' === checkDigest(multipart.digest, whole)) {
          throw badRequest('The parts do not match the digest')
        }
        const episode = findEpisode(ctx, multipart.show_id, multipart.episode_id)
        await ctx.slots.put(
          episodeSlot(episode.id, multipart.slot),
          new BufferContent(whole, multipart.type),
        )
        ctx.multiparts.delete(id)
        return episodeView(ctx, episode)
      },
    )
  }
}
