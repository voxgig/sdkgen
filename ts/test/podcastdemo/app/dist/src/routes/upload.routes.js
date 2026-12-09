import { BufferContent } from '../content/content.js';
import { checkDigest, parseDigestField } from '../content/digest.js';
import { WAV_TYPE } from '../content/wav.js';
import { episodeSlot, findEpisode } from '../context.js';
import { badRequest, HttpError, notFound, preconditionFailed, requireType, tooLarge, } from '../errors.js';
import { VTT_TYPE } from './episode.routes.js';
export const TUS_VERSION = '1.0.0';
export const OFFSET_TYPE = 'application/offset+octet-stream';
const SLOT_TYPE = { audio: WAV_TYPE, transcript: VTT_TYPE };
const createBody = {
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
};
export const TUS_EXTENSIONS = 'creation,expiration,termination';
const httpDate = (iso) => new Date(iso).toUTCString();
// tus Upload-Metadata: comma-separated pairs of a key and a base64 value.
export function parseMetadata(header) {
    const out = {};
    if ('string' !== typeof header || '' === header.trim())
        return out;
    for (const pair of header.split(',')) {
        const m = /^\s*([^\s,]+)(?:\s+([A-Za-z0-9+/]*={0,2}))?\s*$/.exec(pair);
        if (!m)
            throw badRequest('Upload-Metadata is malformed');
        out[m[1]] = Buffer.from(m[2] ?? '', 'base64').toString('utf-8');
    }
    return out;
}
async function requireTus(request, reply) {
    reply.header('tus-resumable', TUS_VERSION);
    if (TUS_VERSION !== request.headers['tus-resumable']) {
        throw preconditionFailed(`Tus-Resumable ${TUS_VERSION} is required`, {
            'tus-version': TUS_VERSION,
        });
    }
}
export default function uploadRoutes(ctx) {
    const limits = ctx.config.limits;
    const slotLimit = (slot) => ('audio' === slot ? limits.audio : limits.transcript);
    const findUpload = (id) => {
        const upload = ctx.uploads.get(id);
        if (!upload)
            throw notFound('Upload', id);
        return upload;
    };
    const open = (spec) => {
        const slot = spec.slot ?? 'audio';
        findEpisode(ctx, spec.show_id, spec.episode_id);
        const type = spec.type ?? SLOT_TYPE[slot];
        if (type !== SLOT_TYPE[slot]) {
            throw badRequest(`The ${slot} slot takes ${SLOT_TYPE[slot]}, not ${type}`);
        }
        if (undefined !== spec.digest && null == parseDigestField(spec.digest)) {
            throw badRequest('digest is malformed');
        }
        if (spec.size > slotLimit(slot)) {
            throw tooLarge(`The ${slot} slot takes at most ${slotLimit(slot)} bytes`);
        }
        if (ctx.uploads.count() >= limits.sessions) {
            throw new HttpError(429, 'TooManyRequests', 'Too many open upload sessions');
        }
        return ctx.uploads.create({
            show_id: spec.show_id,
            episode_id: spec.episode_id,
            size: spec.size,
            slot,
            type,
            ...(undefined === spec.digest ? {} : { digest: spec.digest }),
        });
    };
    return async (fastify) => {
        // tus creation: an empty POST carrying Upload-Length and Upload-Metadata.
        const tusCreate = async (request, reply) => {
            const length = request.headers['upload-length'];
            if (undefined === length)
                return;
            await requireTus(request, reply);
            if ('string' !== typeof length || !/^\d{1,15}$/.test(length)) {
                throw badRequest('Upload-Length must be a non-negative integer');
            }
            const meta = parseMetadata(request.headers['upload-metadata']);
            if (!meta.show_id || !meta.episode_id) {
                throw badRequest('Upload-Metadata must name show_id and episode_id');
            }
            if (undefined !== meta.slot && !(meta.slot in SLOT_TYPE)) {
                throw badRequest('Upload-Metadata slot must be audio or transcript');
            }
            const size = Number(length);
            if (size < 1)
                throw badRequest('Upload-Length must be at least 1');
            const upload = open({
                show_id: meta.show_id,
                episode_id: meta.episode_id,
                size,
                slot: meta.slot,
                type: meta.type,
                digest: meta.digest,
            });
            return reply
                .code(201)
                .headers({ location: `/api/upload/${upload.id}`, 'upload-expires': httpDate(upload.expires) })
                .send();
        };
        fastify.post('/api/upload', { schema: { body: createBody }, onRequest: tusCreate }, async (request, reply) => {
            const upload = open(request.body);
            return reply
                .code(201)
                .header('location', `/api/upload/${upload.id}`)
                .send(upload);
        });
        const capabilities = async (_request, reply) => reply
            .code(204)
            .headers({
            'tus-resumable': TUS_VERSION,
            'tus-version': TUS_VERSION,
            'tus-extension': TUS_EXTENSIONS,
            'tus-max-size': String(Math.max(limits.audio, limits.transcript)),
        })
            .send();
        fastify.options('/api/upload', capabilities);
        fastify.options('/api/upload/:upload_id', capabilities);
        fastify.get('/api/upload/:upload_id', async (request) => findUpload(request.params.upload_id));
        fastify.head('/api/upload/:upload_id', { onRequest: requireTus }, async (request, reply) => {
            const upload = findUpload(request.params.upload_id);
            return reply
                .headers({
                'upload-offset': String(upload.offset),
                'upload-length': String(upload.size),
                'upload-expires': httpDate(upload.expires),
                'cache-control': 'no-store',
            })
                .send();
        });
        fastify.patch('/api/upload/:upload_id', { onRequest: requireTus, bodyLimit: limits.audio }, async (request, reply) => {
            const upload = findUpload(request.params.upload_id);
            requireType(request.headers['content-type'], OFFSET_TYPE);
            const offsetHeader = request.headers['upload-offset'];
            if ('string' !== typeof offsetHeader || !/^\d{1,15}$/.test(offsetHeader)) {
                throw badRequest('Upload-Offset must be a non-negative integer');
            }
            const bytes = request.body ?? Buffer.alloc(0);
            const result = ctx.uploads.append(upload.id, Number(offsetHeader), bytes);
            if ('conflict' === result.kind) {
                throw new HttpError(409, 'Conflict', `The upload is at offset ${result.offset}`, {
                    'upload-offset': String(result.offset),
                });
            }
            if ('too-large' === result.kind) {
                throw tooLarge(`The upload is ${upload.size} bytes long`);
            }
            if ('complete' === result.kind) {
                const done = result.upload;
                if (done.digest && 'mismatch' === checkDigest(done.digest, result.bytes)) {
                    ctx.uploads.restart(done.id);
                    throw badRequest('The uploaded bytes do not match the digest; the upload restarts');
                }
                const episode = ctx.episodes.get(done.show_id, done.episode_id);
                if (!episode) {
                    ctx.uploads.delete(done.id);
                    throw notFound('Episode', done.episode_id);
                }
                await ctx.slots.put(episodeSlot(episode.id, done.slot), new BufferContent(result.bytes, done.type));
            }
            return reply
                .code(204)
                .headers({
                'upload-offset': String(result.upload.offset),
                'upload-expires': httpDate(result.upload.expires),
            })
                .send();
        });
        fastify.delete('/api/upload/:upload_id', async (request, reply) => {
            if (undefined !== request.headers['tus-resumable'])
                reply.header('tus-resumable', TUS_VERSION);
            if (!ctx.uploads.delete(findUpload(request.params.upload_id).id)) {
                throw notFound('Upload', request.params.upload_id);
            }
            return reply.code(204).send();
        });
    };
}
//# sourceMappingURL=upload.routes.js.map