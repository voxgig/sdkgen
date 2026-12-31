import episodeRoutes from './episode.routes.js';
import linkRoutes from './link.routes.js';
import multipartRoutes from './multipart.routes.js';
import showRoutes from './show.routes.js';
import uploadRoutes from './upload.routes.js';
export default function routes(ctx, storage) {
    return async (fastify) => {
        await fastify.register(showRoutes(ctx));
        await fastify.register(episodeRoutes(ctx));
        await fastify.register(uploadRoutes(ctx));
        if (storage) {
            await fastify.register(linkRoutes(ctx, storage));
            await fastify.register(multipartRoutes(ctx, storage));
        }
    };
}
//# sourceMappingURL=index.js.map