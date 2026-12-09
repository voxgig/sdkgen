import Fastify from 'fastify';
import { BufferContent } from './content/content.js';
import { mediaEssence } from './errors.js';
import { newId } from './store/RecordStore.js';
const ID_RE = /^[A-Za-z0-9_-]{1,64}$/;
const MAX_RECORDED = 1000;
// Another origin, as a redirect or a presigned URL would name: it takes no
// credential and records what reaches it. Request headers appear only in that
// record, never in any other answer.
export function buildSecond(options) {
    const fastify = Fastify({ logger: { level: options.logLevel }, exposeHeadRoutes: false });
    const requests = [];
    const files = new Map();
    fastify.addHook('onRequest', async (request) => {
        const [path, search = ''] = request.url.split('?');
        if (path.startsWith('/debug/'))
            return;
        const query = {};
        for (const [k, v] of new URLSearchParams(search)) {
            const had = query[k];
            query[k] = undefined === had ? v : [...(Array.isArray(had) ? had : [had]), v];
        }
        requests.push({ method: request.method, path, query, headers: { ...request.headers } });
        if (requests.length > MAX_RECORDED)
            requests.shift();
    });
    fastify.removeAllContentTypeParsers();
    fastify.addContentTypeParser('*', { parseAs: 'buffer', bodyLimit: options.maxBody }, (_r, body, done) => done(null, body));
    fastify.setErrorHandler((error, _request, reply) => {
        const status = error.statusCode;
        const code = 'number' === typeof status && status < 500 ? status : 500;
        reply.status(code).send({ error: 'SecondOriginError', message: `Status ${code}` });
    });
    fastify.setNotFoundHandler((_request, reply) => reply.status(404).send({ error: 'NotFoundError', message: 'No such route' }));
    fastify.get('/debug/requests', async () => ({ requests }));
    fastify.delete('/debug/requests', async (_request, reply) => {
        requests.length = 0;
        return reply.code(204).send();
    });
    const serve = async (request, reply) => {
        const content = files.get(request.params.id);
        if (!content)
            return reply.code(404).send({ error: 'NotFoundError', message: 'No such file' });
        reply.headers({ 'content-type': content.type, 'content-length': String(content.size) });
        return 'HEAD' === request.method ? reply.send() : reply.send(content.read(0, content.size));
    };
    fastify.get('/files/:id', serve);
    fastify.head('/files/:id', serve);
    const store = async (request, reply) => {
        const id = request.params.id;
        if (!ID_RE.test(id))
            return reply.code(400).send({ error: 'ValidationError', message: 'Bad id' });
        const body = Buffer.isBuffer(request.body) ? request.body : Buffer.alloc(0);
        const type = mediaEssence(request.headers['content-type']) ?? 'application/octet-stream';
        files.set(id, new BufferContent(body, type));
        return reply.code(201).send({ id, size: body.length, type });
    };
    fastify.put('/files/:id', store);
    fastify.post('/files/:id', store);
    return {
        fastify,
        requests,
        files,
        put(content) {
            const id = newId();
            files.set(id, content);
            return id;
        },
        url(path) {
            const address = fastify.server.address();
            if (!address)
                throw new Error('The second origin is not listening');
            const host = address.family === 'IPv6' ? `[${address.address}]` : address.address;
            return `http://${host}:${address.port}${path}`;
        },
    };
}
//# sourceMappingURL=second.js.map