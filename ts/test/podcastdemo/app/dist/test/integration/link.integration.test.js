import { deepStrictEqual, notStrictEqual, ok, strictEqual } from 'node:assert';
import { after, before, beforeEach, describe, test } from 'node:test';
import { setTimeout as sleep } from 'node:timers/promises';
import { collect } from '../../src/content/content.js';
import { GeneratedWav } from '../../src/content/wav.js';
import { incomingSlot } from '../../src/context.js';
import { bytesOf, reprOf, sha256, start, TOKEN, wavFile } from '../helpers.js';
const PILOT = '/api/show/studio/episode/pilot';
const LONGFORM = '/api/show/studio/episode/longform';
const PILOT_SIZE = 1048620;
const WAV = { 'content-type': 'audio/wav' };
const post = (app, path, body) => app.call(path, {
    method: 'POST',
    ...(undefined === body
        ? {}
        : { headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) }),
});
const put = (url, body, headers = WAV) => fetch(url, { method: 'PUT', headers, body: new Uint8Array(body) });
// The URL with one parameter of its query changed.
const altered = (url, name, value) => {
    const to = new URL(url);
    to.searchParams.set(name, value);
    return to.href;
};
const requestsAt = async (origin) => (await (await fetch(`${origin}/debug/requests`)).json()).requests;
describe('a link to a file', () => {
    let app;
    let pilot;
    before(async () => {
        app = await start({ config: { limits: { audio: 2 * PILOT_SIZE } }, second: true });
        pilot = await collect(new GeneratedWav(1, PILOT_SIZE).read(0, PILOT_SIZE));
    });
    after(() => app.close());
    beforeEach(() => fetch(`${app.secondBase}/debug/requests`, { method: 'DELETE' }));
    test('a download link serves the audio at the second origin', async () => {
        const res = await app.call(`${PILOT}/audio-download-link`);
        strictEqual(res.status, 200);
        strictEqual(res.headers.get('cache-control'), 'no-store');
        const link = await res.json();
        deepStrictEqual(Object.keys(link).sort(), ['expires_at', 'sha256', 'size', 'type', 'url']);
        ok(link.url.startsWith(`${app.secondBase}/object/`));
        ok(Date.parse(link.expires_at) > Date.now());
        deepStrictEqual([link.size, link.type], [PILOT_SIZE, 'audio/wav']);
        strictEqual(link.sha256, sha256(pilot).toString('hex'));
        const file = await fetch(link.url);
        strictEqual(file.status, 200);
        strictEqual(file.headers.get('repr-digest'), null);
        ok((await bytesOf(file)).equals(pilot));
        const part = await fetch(link.url, {
            headers: { range: 'bytes=1000-1999', 'if-range': file.headers.get('etag') },
        });
        strictEqual(part.status, 206);
        ok((await bytesOf(part)).equals(pilot.subarray(1000, 2000)));
        for (const { headers } of await requestsAt(app.secondBase)) {
            strictEqual(headers.authorization, undefined);
        }
    });
    test('an upload link takes a file, which becomes the audio when it is completed', async () => {
        const before = (await app.call(`${LONGFORM}/audio`, { method: 'HEAD' })).headers.get('etag');
        const res = await post(app, `${LONGFORM}/audio-upload-link`);
        strictEqual(res.status, 201);
        const link = await res.json();
        deepStrictEqual(Object.keys(link).sort(), ['expires_at', 'headers', 'method', 'upload_id', 'url']);
        deepStrictEqual([link.method, link.headers], ['PUT', WAV]);
        const complete = () => post(app, `${LONGFORM}/audio-upload-complete`, { upload_id: link.upload_id });
        strictEqual((await complete()).status, 400);
        const file = wavFile(5000, 3);
        strictEqual((await put(link.url, file, { 'content-type': 'text/plain' })).status, 403);
        const stored = await put(link.url, file, link.headers);
        strictEqual(stored.status, 200);
        strictEqual(stored.headers.get('content-length'), '0');
        const etag = stored.headers.get('etag');
        strictEqual((await app.call(`${LONGFORM}/audio`, { method: 'HEAD' })).headers.get('etag'), before);
        const done = await complete();
        strictEqual(done.status, 200);
        const { audio } = await done.json();
        deepStrictEqual([audio.size, audio.etag], [5000, etag]);
        ok((await bytesOf(await app.call(`${LONGFORM}/audio`))).equals(file));
        strictEqual((await complete()).status, 400);
    });
    test('only the URL as it was signed is taken', async () => {
        const { url } = await (await app.call(`${PILOT}/audio-download-link`)).json();
        const upload = await (await post(app, `${LONGFORM}/audio-upload-link`)).json();
        const file = wavFile(100);
        const refused = [
            await fetch(altered(url, 'signature', '0'.repeat(64))),
            await fetch(altered(url, 'expires', String(Date.now() + 86_400_000))),
            await fetch(url.replace('/pilot/', '/longform/')),
            await fetch(url.split('?')[0]),
            await put(url, file),
            await fetch(upload.url),
            await put(altered(upload.url, 'type', 'text/plain'), file, { 'content-type': 'text/plain' }),
        ];
        deepStrictEqual(refused.map((r) => r.status), refused.map(() => 403));
        for (const res of refused) {
            deepStrictEqual(await res.json(), {
                error: 'StorageError',
                message: 'The signature does not match',
            });
        }
        const second = await fetch(url, { headers: { authorization: `Bearer ${TOKEN}` } });
        strictEqual(second.status, 400);
        strictEqual((await fetch(url)).status, 200);
    });
    test('a link ends', async () => {
        const brief = await start({ config: { limits: { linkTtlMs: 1 } }, second: true });
        try {
            const { url } = await (await brief.call(`${PILOT}/audio-download-link`)).json();
            await sleep(10);
            const res = await fetch(url);
            strictEqual(res.status, 403);
            strictEqual((await res.json()).message, 'The link has expired');
        }
        finally {
            await brief.close();
        }
    });
    test('the same URL holds at the third origin', async () => {
        const { url } = await (await app.call(`${PILOT}/audio-download-link`)).json();
        const res = await fetch(url.replace(app.secondBase, app.thirdBase));
        strictEqual(res.status, 200);
        ok((await bytesOf(res)).equals(pilot));
    });
    test('an upload ends by its time, and its file with it', async (t) => {
        t.mock.timers.enable({ apis: ['Date'], now: Date.now() });
        const own = await start({ config: { limits: { sessions: 2, linkTtlMs: 1e9 } }, second: true });
        const open = () => post(own, `${PILOT}/audio-upload-link`);
        try {
            const seeded = own.ctx.slots.count;
            const { url, upload_id } = await (await open()).json();
            strictEqual((await put(url, wavFile(10))).status, 200);
            strictEqual((await open()).status, 201);
            strictEqual((await open()).status, 429);
            strictEqual(own.ctx.slots.count, seeded + 1);
            t.mock.timers.tick(own.ctx.config.limits.sessionTtlMs);
            strictEqual((await put(url, wavFile(10))).status, 404);
            strictEqual(own.ctx.slots.count, seeded);
            strictEqual((await post(own, `${PILOT}/audio-upload-complete`, { upload_id })).status, 400);
            strictEqual((await open()).status, 201);
        }
        finally {
            await own.close();
        }
    });
    test('an upload ends with its episode', async () => {
        const own = await start({ second: true });
        try {
            const { url, upload_id } = await (await post(own, `${PILOT}/audio-upload-link`)).json();
            strictEqual((await put(url, wavFile(10))).status, 200);
            ok(own.ctx.slots.info(incomingSlot(upload_id)));
            strictEqual((await own.call(PILOT, { method: 'DELETE' })).status, 204);
            strictEqual(own.ctx.slots.info(incomingSlot(upload_id)), undefined);
            strictEqual((await put(url, wavFile(10))).status, 404);
        }
        finally {
            await own.close();
        }
    });
    test('an upload completes for the episode it was opened for', async () => {
        const { url, upload_id } = await (await post(app, `${LONGFORM}/audio-upload-link`)).json();
        strictEqual((await put(url, wavFile(10))).status, 200);
        const complete = (path) => post(app, `${path}/audio-upload-complete`, { upload_id });
        strictEqual((await complete(PILOT)).status, 400);
        strictEqual((await complete(LONGFORM)).status, 200);
    });
    test('without a second origin there are no links', async () => {
        const lone = await start();
        try {
            strictEqual((await lone.call(`${PILOT}/audio-download-link`)).status, 404);
            strictEqual((await post(lone, '/api/multipart', {})).status, 404);
        }
        finally {
            await lone.close();
        }
    });
});
describe('an upload session at a URL', () => {
    const GRAPH_GRAIN = 327_680;
    const GOOGLE_GRAIN = 262_144;
    const SIZE = 700_000;
    const file = wavFile(SIZE, 5);
    let app;
    before(async () => {
        app = await start({ config: { limits: { audio: 1_000_000, sessions: 2 } }, second: true });
    });
    after(() => app.close());
    const append = (url, start, end, total = SIZE, from = file) => put(url, from.subarray(start, end), { 'content-range': `bytes ${start}-${end - 1}/${total}` });
    describe('the way of Microsoft Graph', () => {
        const open = async () => {
            const res = await post(app, `${LONGFORM}/audio-session`);
            strictEqual(res.status, 200);
            return res.json();
        };
        const end = (url) => fetch(url, { method: 'DELETE' });
        test('takes a file in ranges, each acknowledged, and answers the last with the episode', async () => {
            const session = await open();
            const url = session.uploadUrl;
            ok(url.startsWith(`${app.secondBase}/session/`));
            deepStrictEqual(session.nextExpectedRanges, ['0-']);
            ok(Date.parse(session.expirationDateTime) > Date.now());
            await sleep(2);
            let ends = Date.parse(session.expirationDateTime);
            for (const from of [0, GRAPH_GRAIN]) {
                const res = await append(url, from, from + GRAPH_GRAIN);
                strictEqual(res.status, 202);
                const held = await res.json();
                deepStrictEqual(held.nextExpectedRanges, [`${from + GRAPH_GRAIN}-`]);
                ok(Date.parse(held.expirationDateTime) > ends);
                ends = Date.parse(held.expirationDateTime);
                deepStrictEqual(await (await fetch(url)).json(), held);
                await sleep(2);
            }
            const last = await append(url, 2 * GRAPH_GRAIN, SIZE);
            strictEqual(last.status, 201);
            const episode = await last.json();
            deepStrictEqual([episode.id, episode.audio.size], ['longform', SIZE]);
            strictEqual(episode.audio.digest, reprOf(file));
            strictEqual((await fetch(url)).status, 404);
            strictEqual((await append(url, 0, SIZE)).status, 404);
        });
        test('refuses what the API it stands for refuses', async () => {
            const { uploadUrl: url } = await open();
            const sent = await put(url, file.subarray(0, GRAPH_GRAIN), {
                'content-range': `bytes 0-${GRAPH_GRAIN - 1}/${SIZE}`,
                authorization: `Bearer ${TOKEN}`,
            });
            strictEqual(sent.status, 401);
            strictEqual((await put(url, file)).status, 400);
            strictEqual((await append(url, 0, GRAPH_GRAIN, '*')).status, 400);
            strictEqual((await append(url, 0, 1000)).status, 400);
            strictEqual((await append(url, GRAPH_GRAIN, 2 * GRAPH_GRAIN)).status, 416);
            strictEqual((await append(url, 0, GRAPH_GRAIN, 5_000_000)).status, 413);
            strictEqual((await append(url, 0, GRAPH_GRAIN)).status, 202);
            strictEqual((await append(url, 0, GRAPH_GRAIN)).status, 416);
            strictEqual((await append(url, GRAPH_GRAIN, 2 * GRAPH_GRAIN, SIZE + 1)).status, 400);
            deepStrictEqual((await (await fetch(url)).json()).nextExpectedRanges, [`${GRAPH_GRAIN}-`]);
            strictEqual((await fetch(altered(url, 'signature', '0'))).status, 403);
            strictEqual((await end(url)).status, 204);
            strictEqual((await end(url)).status, 404);
        });
        test('sessions are bounded, for both ways together', async () => {
            const { uploadUrl: url } = await open();
            const other = await post(app, `${LONGFORM}/audio-resumable`);
            strictEqual(other.status, 200);
            strictEqual((await post(app, `${LONGFORM}/audio-session`)).status, 429);
            strictEqual((await post(app, `${LONGFORM}/audio-resumable`)).status, 429);
            strictEqual((await end(url)).status, 204);
            strictEqual((await end(other.headers.get('location'))).status, 499);
            strictEqual(app.ctx.sessions.count(), 0);
        });
    });
    describe('the way of Google', () => {
        const open = async () => {
            const res = await post(app, `${LONGFORM}/audio-resumable`);
            strictEqual(res.status, 200);
            strictEqual(await res.text(), '');
            return res.headers.get('location');
        };
        const state = (url, total = '*') => put(url, Buffer.alloc(0), { 'content-range': `bytes */${total}` });
        test('answers 308 with the bytes held until the file is whole', async () => {
            const url = await open();
            ok(url.startsWith(`${app.secondBase}/session/`));
            const none = await state(url, SIZE);
            deepStrictEqual([none.status, none.headers.get('range')], [308, null]);
            const first = await append(url, 0, GOOGLE_GRAIN);
            deepStrictEqual([first.status, first.headers.get('range')], [308, `bytes=0-${GOOGLE_GRAIN - 1}`]);
            const again = await append(url, 0, 2 * GOOGLE_GRAIN, SIZE);
            strictEqual(again.headers.get('range'), `bytes=0-${2 * GOOGLE_GRAIN - 1}`);
            strictEqual((await state(url)).headers.get('range'), `bytes=0-${2 * GOOGLE_GRAIN - 1}`);
            const last = await append(url, 2 * GOOGLE_GRAIN, SIZE);
            strictEqual(last.status, 200);
            const episode = await last.json();
            strictEqual(episode.audio.digest, reprOf(file));
            const later = await state(url);
            strictEqual(later.status, 200);
            deepStrictEqual(await later.json(), episode);
            strictEqual((await fetch(url, { method: 'DELETE' })).status, 499);
            strictEqual((await state(url)).status, 404);
        });
        test('takes an empty file by its size alone', async () => {
            const url = await open();
            const res = await state(url, 0);
            strictEqual(res.status, 200);
            strictEqual((await res.json()).audio.size, 0);
            await fetch(url, { method: 'DELETE' });
        });
        test('refuses what the API it stands for refuses', async () => {
            const url = await open();
            strictEqual((await fetch(url)).status, 404);
            strictEqual((await append(url, 0, 1000)).status, 400);
            strictEqual((await append(url, GOOGLE_GRAIN, 2 * GOOGLE_GRAIN)).status, 400);
            strictEqual((await append(url, 0, GOOGLE_GRAIN, 5_000_000)).status, 413);
            strictEqual((await append(url, 0, GOOGLE_GRAIN)).status, 308);
            strictEqual((await append(url, GOOGLE_GRAIN, 2 * GOOGLE_GRAIN, SIZE + 1)).status, 400);
            strictEqual((await state(url)).headers.get('range'), `bytes=0-${GOOGLE_GRAIN - 1}`);
            await fetch(url, { method: 'DELETE' });
        });
    });
    test('a session ends, by its time and with its episode', async (t) => {
        t.mock.timers.enable({ apis: ['Date'], now: Date.now() });
        const old = await (await post(app, `${LONGFORM}/audio-session`)).json();
        strictEqual((await fetch(old.uploadUrl)).status, 200);
        t.mock.timers.tick(app.ctx.config.limits.sessionTtlMs);
        strictEqual((await fetch(old.uploadUrl)).status, 404);
        const { uploadUrl } = await (await post(app, `${PILOT}/audio-session`)).json();
        strictEqual((await app.call(PILOT, { method: 'DELETE' })).status, 204);
        strictEqual((await fetch(uploadUrl)).status, 404);
        notStrictEqual((await post(app, `${LONGFORM}/audio-session`)).status, 429);
    });
});
//# sourceMappingURL=link.integration.test.js.map