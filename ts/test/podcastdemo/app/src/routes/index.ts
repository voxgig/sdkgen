import type { FastifyInstance } from 'fastify'
import type { AppContext } from '../context.js'
import type { Storage } from '../storage.js'
import episodeRoutes from './episode.routes.js'
import linkRoutes from './link.routes.js'
import multipartRoutes from './multipart.routes.js'
import showRoutes from './show.routes.js'
import uploadRoutes from './upload.routes.js'

export default function routes(ctx: AppContext, storage?: Storage) {
  return async (fastify: FastifyInstance) => {
    await fastify.register(showRoutes(ctx))
    await fastify.register(episodeRoutes(ctx))
    await fastify.register(uploadRoutes(ctx))
    if (storage) {
      await fastify.register(linkRoutes(ctx, storage))
      await fastify.register(multipartRoutes(ctx, storage))
    }
  }
}
