import { deepStrictEqual, ok, strictEqual } from 'node:assert';
import { after, before, describe, test } from 'node:test';
import { setTimeout as sleep } from 'node:timers/promises';
import { bytesOf, reprOf, start, wavFile } from '../helpers.js';
const LONGFORM = '/api/show/studio/episode/longform';
const PART = 1000;
const OCTETS = { 'content-type': 'application/octet-stream' };
describe('an upload in parts', () => {
    const file = wavFile(2500, 9);
    let app;
    before(async () => {
        app = await start({
            config: { limits: { audio: 5000, transcript: 64, sessions: 2, partSize: PART } },
            second: true,
        });
    });
    after(() => app.close());
    const post = (path, body = {}) => app.call(path, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify(body),
    });
    const open = (body = {}) => post('/api/multipart', { show_id: 'studio', episode_id: 'longform', size: file.length, ...body });
    const linkTo = async (id, number) => {
        const res = await post(`/api/multipart/${id}/part/${number}`);
        strictEqual(res.status, 201);
        const link = await res.json();
        deepStrictEqual(Object.keys(link).sort(), ['expires_at', 'upload_url']);
        ok(link.upload_url.startsWith(`${app.secondBase}/object/multipart/${id}/${number}?`));
        return link.upload_url;
    };
    const bytesAt = (number) => file.subarray((number - 1) * PART, number * PART);
    const store = async (id, number, bytes = bytesAt(number)) => {
        const res = await fetch(await linkTo(id, number), {
            method: 'PUT',
            headers: OCTETS,
            body: new Uint8Array(bytes),
        });
        strictEqual(res.status, 200);
        return { part_number: number, etag: res.headers.get('etag') };
    };
    const complete = (id, parts) => post(`/api/multipart/${id}/complete`, { parts });
    const close = (id) => app.call(`/api/multipart/${id}`, { method: 'DELETE' });
    const refusal = async (res) => [res.status, (await res.json()).message];
    test('each part goes to the storage by its own link, and the API joins them', async () => {
        const opened = await open({ digest: reprOf(file) });
        strictEqual(opened.status, 201);
        const upload = await opened.json();
        deepStrictEqual([upload.slot, upload.type, upload.size, upload.part_size], ['audio', 'audio/wav', 2500, PART]);
        ok(Date.parse(upload.expires_at) > Date.now());
        const path = `/api/multipart/${upload.id}`;
        deepStrictEqual(await (await app.call(path)).json(), upload);
        deepStrictEqual(await (await app.call(`${path}/part`)).json(), []);
        const third = await store(upload.id, 3);
        const first = await store(upload.id, 1);
        deepStrictEqual(await (await app.call(`${path}/part`)).json(), [
            { ...first, size: 1000 },
            { ...third, size: 500 },
        ]);
        const parts = [first, await store(upload.id, 2), third];
        const done = await complete(upload.id, parts);
        strictEqual(done.status, 200);
        const episode = await done.json();
        deepStrictEqual([episode.id, episode.audio.digest], ['longform', reprOf(file)]);
        ok((await bytesOf(await app.call(`${LONGFORM}/audio`))).equals(file));
        strictEqual((await app.call(path)).status, 404);
        strictEqual((await complete(upload.id, parts)).status, 404);
    });
    test('a completion names the parts that are missing', async () => {
        const { id } = await (await open()).json();
        const one = await store(id, 1);
        const three = await store(id, 3);
        deepStrictEqual(await refusal(await complete(id, [])), [400, 'Parts are missing: 1, 2, 3']);
        deepStrictEqual(await refusal(await complete(id, [one, three])), [400, 'Parts are missing: 2']);
        const two = await store(id, 2);
        const stale = { ...two, etag: '"stale"' };
        deepStrictEqual(await refusal(await complete(id, [one, stale, three])), [400, 'Parts are missing: 2']);
        strictEqual((await complete(id, [one, two, three])).status, 200);
    });
    test('a completion judges the size of each part and the digest of the whole', async () => {
        const { id } = await (await open({ digest: reprOf(Buffer.from('another file')) })).json();
        const parts = [await store(id, 1), await store(id, 2, bytesAt(1).subarray(1)), await store(id, 3)];
        deepStrictEqual(await refusal(await complete(id, parts)), [400, 'Part 2 is 999 bytes long, not 1000']);
        parts[1] = await store(id, 2);
        deepStrictEqual(await refusal(await complete(id, parts)), [400, 'The parts do not match the digest']);
        strictEqual((await close(id)).status, 204);
    });
    test('only a part of the upload has a link', async () => {
        const { id } = await (await open()).json();
        deepStrictEqual(await refusal(await post(`/api/multipart/${id}/part/4`)), [400, 'The upload has 3 part(s)']);
        for (const number of ['0', '-1', 'x']) {
            strictEqual((await post(`/api/multipart/${id}/part/${number}`)).status, 400);
        }
        strictEqual((await post('/api/multipart/nothing/part/1')).status, 404);
        strictEqual((await close(id)).status, 204);
    });
    test('an upload that is given up forgets its parts, and its links end', async () => {
        const { id } = await (await open()).json();
        await store(id, 1);
        const url = await linkTo(id, 2);
        strictEqual((await close(id)).status, 204);
        strictEqual((await close(id)).status, 404);
        strictEqual((await app.call(`/api/multipart/${id}/part`)).status, 404);
        strictEqual((await fetch(url, { method: 'PUT', headers: OCTETS, body: 'x' })).status, 404);
        strictEqual(app.ctx.slots.deletePrefix(`multipart/${id}/`), 0);
    });
    test('an upload is refused before it opens', async () => {
        strictEqual((await open({ size: 5001 })).status, 413);
        strictEqual((await open({ slot: 'transcript', size: 65 })).status, 413);
        strictEqual((await open({ slot: 'transcript', type: 'audio/wav' })).status, 400);
        strictEqual((await open({ digest: 'sha-256' })).status, 400);
        strictEqual((await open({ size: 0 })).status, 400);
        strictEqual((await open({ episode_id: 'nothing' })).status, 404);
        const ids = [await (await open()).json(), await (await open()).json()].map((u) => u.id);
        strictEqual((await open()).status, 429);
        for (const id of ids)
            strictEqual((await close(id)).status, 204);
    });
    test('an upload ends by its time', async () => {
        const brief = await start({ config: { limits: { sessionTtlMs: 20 } }, second: true });
        try {
            const res = await brief.call('/api/multipart', {
                method: 'POST',
                headers: { 'content-type': 'application/json' },
                body: JSON.stringify({ show_id: 'studio', episode_id: 'longform', size: 10 }),
            });
            const { id } = await res.json();
            await sleep(40);
            strictEqual((await brief.call(`/api/multipart/${id}`)).status, 404);
        }
        finally {
            await brief.close();
        }
    });
});
//# sourceMappingURL=parts.integration.test.js.map