import { deepStrictEqual, notStrictEqual, ok, strictEqual } from 'node:assert';
import { after, before, beforeEach, describe, test } from 'node:test';
import { setTimeout as sleep } from 'node:timers/promises';
import { gunzipSync } from 'node:zlib';
import { BufferContent, collect } from '../../src/content/content.js';
import { generatePng } from '../../src/content/png.js';
import { GeneratedWav } from '../../src/content/wav.js';
import { arm, bytesOf, rawRequest, reprOf, start, TOKEN, wavFile } from '../helpers.js';
const PILOT = '/api/show/studio/episode/pilot/audio';
const ART = '/api/show/studio/artwork';
const PILOT_SIZE = 1048620;
const altered = (url) => url.replace(/signature=.*$/, 'signature=0');
describe('fault arming is off unless the environment allows it', () => {
    let app;
    before(async () => {
        app = await start();
    });
    after(() => app.close());
    test('the arming route does not exist and nothing fires', async () => {
        strictEqual((await arm(app, { fault: 'status' })).status, 404);
        strictEqual((await fetch(`${app.base}/debug/fault`)).status, 404);
        strictEqual(app.faults, undefined);
        strictEqual((await app.call(PILOT, { method: 'HEAD' })).status, 200);
    });
});
describe('faults', () => {
    let app;
    let pilot;
    let png;
    before(async () => {
        app = await start({ config: { faults: true, limits: { audio: 2 * 1024 * 1024 } }, second: true });
        pilot = await collect(new GeneratedWav(1, PILOT_SIZE).read(0, PILOT_SIZE));
        png = generatePng(7, 32, 32);
    });
    after(() => app.close());
    beforeEach(async () => {
        await fetch(`${app.base}/debug/fault`, { method: 'DELETE' });
        await fetch(`${app.secondBase}/debug/requests`, { method: 'DELETE' });
    });
    describe('arming', () => {
        test('arms, lists, fires once, and records the firing', async () => {
            const res = await arm(app, { fault: 'status', match: { method: 'get', path: ART }, status: 500 });
            strictEqual(res.status, 201);
            const armed = await res.json();
            deepStrictEqual({ fault: armed.fault, match: armed.match, count: armed.count, params: armed.params }, { fault: 'status', match: { method: 'GET', path: ART }, count: 1, params: { status: 500 } });
            strictEqual((await (await fetch(`${app.base}/debug/fault`)).json()).armed.length, 1);
            const stale = await app.call(ART, {
                method: 'PUT',
                headers: { 'content-type': 'image/png', 'if-match': '"stale"' },
                body: png,
            });
            strictEqual(stale.status, 412);
            strictEqual((await app.call('/api/show/studio')).status, 200);
            strictEqual((await app.call(ART)).status, 500);
            strictEqual((await app.call(ART)).status, 200);
            const listed = await (await fetch(`${app.base}/debug/fault`)).json();
            deepStrictEqual(listed.armed, []);
            deepStrictEqual(listed.fired, [{ id: armed.id, fault: 'status', method: 'GET', path: ART }]);
        });
        test('count repeats a fault, and a path ending in * is a prefix', async () => {
            await arm(app, { fault: 'status', match: { path: '/api/show/studio/*' }, count: 2, status: 503 });
            strictEqual((await app.call('/api/show/studio/episode')).status, 503);
            strictEqual((await app.call(ART)).status, 503);
            strictEqual((await app.call(ART)).status, 200);
        });
        test('an unauthenticated request neither fires nor spends a fault', async () => {
            await arm(app, { fault: 'status', match: { path: ART } });
            strictEqual((await fetch(app.base + ART)).status, 401);
            strictEqual((await app.call(ART)).status, 503);
        });
        test('the debug routes themselves are never faulted', async () => {
            await arm(app, { fault: 'early' });
            strictEqual((await fetch(`${app.base}/debug/fault`)).status, 200);
            strictEqual((await app.call('/api/show')).status, 413);
        });
        for (const [label, body] of [
            ['an unknown fault', { fault: 'meteor' }],
            ['an unknown parameter', { fault: 'cut', status: 500 }],
            ['a parameter of the wrong type', { fault: 'cut', after: '10' }],
            ['a parameter out of range', { fault: 'status', status: 200 }],
            ['a value not offered', { fault: 'redirect', status: 301 }],
            ['a zero shortlength', { fault: 'shortlength', by: 0 }],
            ['a count of zero', { fault: 'cut', count: 0 }],
            ['a relative match path', { fault: 'cut', match: { path: 'api/show' } }],
            ['an unknown match key', { fault: 'cut', match: { query: 'x' } }],
            ['an unknown origin', { fault: 'cut', match: { origin: 'third' } }],
            ['a fault of the second origin without it', { fault: 'partlost' }],
        ]) {
            test(`${label} is refused`, async () => {
                const res = await arm(app, body);
                strictEqual(res.status, 400);
                strictEqual((await (await fetch(`${app.base}/debug/fault`)).json()).armed.length, 0);
            });
        }
        test('a fault that names another origin needs it running', async () => {
            const lone = await start({ config: { faults: true } });
            try {
                for (const body of [
                    { fault: 'redirect', to: 'second' },
                    { fault: 'redirect', to: 'third' },
                    { fault: 'status', match: { origin: 'second' } },
                    { fault: 'partlost', match: { origin: 'second' } },
                ]) {
                    strictEqual((await arm(lone, body)).status, 400);
                }
                strictEqual((await arm(lone, { fault: 'redirect', to: 'same' })).status, 201);
            }
            finally {
                await lone.close();
            }
        });
    });
    describe('downloads', () => {
        test('cut: the full length is declared and the connection drops after N bytes', async () => {
            await arm(app, { fault: 'cut', match: { path: PILOT }, after: 1000 });
            const res = await rawRequest(app.base, { method: 'GET', path: PILOT });
            strictEqual(res.status, 200);
            strictEqual(res.headers['content-length'], String(PILOT_SIZE));
            ok(res.closed);
            ok(res.body.equals(pilot.subarray(0, 1000)));
            const rest = await app.call(PILOT, {
                headers: { range: 'bytes=1000-', 'if-range': res.headers.etag },
            });
            strictEqual(rest.status, 206);
            ok((await bytesOf(rest)).equals(pilot.subarray(1000)));
        });
        test('cut: fetch sees the body end early', async () => {
            await arm(app, { fault: 'cut', match: { path: PILOT }, after: 4096 });
            const res = await app.call(PILOT);
            let failed = false;
            try {
                await bytesOf(res);
            }
            catch {
                failed = true;
            }
            ok(failed);
        });
        test('stall: headers and N bytes, then silence on an open connection', async () => {
            await arm(app, { fault: 'stall', match: { path: PILOT }, after: 10, ms: 600 });
            const res = await rawRequest(app.base, { method: 'GET', path: PILOT }, 250);
            strictEqual(res.status, 200);
            strictEqual(res.closed, false);
            ok(res.body.equals(pilot.subarray(0, 10)));
            await arm(app, { fault: 'stall', match: { path: PILOT }, ms: 300 });
            const late = await rawRequest(app.base, { method: 'GET', path: PILOT }, 3000);
            ok(late.closed);
            strictEqual(late.body.length, 0);
        });
        test('stall: a client idle limit fires', async () => {
            await arm(app, { fault: 'stall', match: { path: PILOT }, after: 100 });
            const res = await app.call(PILOT, { signal: AbortSignal.timeout(300) });
            let failed = false;
            try {
                await bytesOf(res);
            }
            catch {
                failed = true;
            }
            ok(failed);
        });
        test('status: once, with Retry-After', async () => {
            await arm(app, { fault: 'status', match: { path: PILOT }, status: 429, retryAfter: 2 });
            const res = await app.call(PILOT);
            strictEqual(res.status, 429);
            strictEqual(res.headers.get('retry-after'), '2');
            strictEqual((await res.json()).error, 'Fault');
            strictEqual((await app.call(PILOT, { method: 'HEAD' })).status, 200);
        });
        test('corrupt: one byte flips and the declared digest stays', async () => {
            await arm(app, { fault: 'corrupt', match: { path: ART }, at: 5 });
            const res = await app.call(ART);
            const body = await bytesOf(res);
            strictEqual(res.headers.get('repr-digest'), reprOf(png));
            notStrictEqual(reprOf(body), reprOf(png));
            strictEqual(body.length, png.length);
            strictEqual(body[5], png[5] ^ 0xff);
            ok(body.subarray(6).equals(png.subarray(6)));
        });
        test('corrupt: by default the middle of a ranged body', async () => {
            await arm(app, { fault: 'corrupt', match: { path: PILOT } });
            const res = await app.call(PILOT, { headers: { range: 'bytes=100-199' } });
            strictEqual(res.status, 206);
            const body = await bytesOf(res);
            strictEqual(body[50], pilot[150] ^ 0xff);
        });
        test('norange: a range is answered with the whole file', async () => {
            await arm(app, { fault: 'norange', match: { path: PILOT } });
            const res = await app.call(PILOT, { headers: { range: 'bytes=0-9' } });
            strictEqual(res.status, 200);
            strictEqual(res.headers.get('content-range'), null);
            ok((await bytesOf(res)).equals(pilot));
        });
        test('retag: the content and its tag change, so If-Range restarts', async () => {
            const path = '/api/show/studio/episode/longform/audio';
            const before = await app.call(path, { method: 'HEAD' });
            const tag = before.headers.get('etag');
            await arm(app, { fault: 'retag', match: { path } });
            const res = await app.call(path, { headers: { range: 'bytes=0-9', 'if-range': tag } });
            strictEqual(res.status, 200);
            const body = await bytesOf(res);
            notStrictEqual(res.headers.get('etag'), tag);
            strictEqual(res.headers.get('repr-digest'), reprOf(body));
            const record = await (await app.call('/api/show/studio/episode/longform')).json();
            strictEqual(record.audio.etag, res.headers.get('etag'));
            strictEqual(record.audio.size, body.length);
        });
        test('redirect: to the same origin, then served normally', async () => {
            await arm(app, { fault: 'redirect', match: { path: ART }, status: 302 });
            const res = await app.call(ART, { redirect: 'manual' });
            strictEqual(res.status, 302);
            strictEqual(res.headers.get('location'), app.base + ART);
            ok((await bytesOf(await app.call(ART))).equals(png));
        });
        test('redirect: a download to the second origin, which records the headers', async () => {
            await arm(app, { fault: 'redirect', match: { path: ART }, to: 'second' });
            const res = await app.call(ART, { redirect: 'manual' });
            strictEqual(res.status, 307);
            const location = res.headers.get('location');
            ok(location.startsWith(`${app.secondBase}/files/`));
            const landed = await fetch(`${location}?sig=presigned`, {
                headers: { authorization: `Bearer ${TOKEN}`, 'x-canary': 'canary-value' },
            });
            strictEqual(landed.status, 200);
            strictEqual(landed.headers.get('content-type'), 'image/png');
            const body = await bytesOf(landed);
            ok(body.equals(png));
            for (const value of landed.headers.values())
                ok(!value.includes(TOKEN) && !value.includes('canary'));
            const { requests } = await (await fetch(`${app.secondBase}/debug/requests`)).json();
            strictEqual(requests.length, 1);
            strictEqual(requests[0].method, 'GET');
            strictEqual(requests[0].path, new URL(location).pathname);
            deepStrictEqual(requests[0].query, { sig: 'presigned' });
            strictEqual(requests[0].headers.authorization, `Bearer ${TOKEN}`);
            strictEqual(requests[0].headers['x-canary'], 'canary-value');
        });
        test('redirect: fetch following to the other origin drops the credential', async () => {
            await arm(app, { fault: 'redirect', match: { path: ART }, to: 'second', status: 308 });
            const res = await app.call(ART);
            strictEqual(res.status, 200);
            ok((await bytesOf(res)).equals(png));
            const { requests } = await (await fetch(`${app.secondBase}/debug/requests`)).json();
            strictEqual(requests.length, 1);
            strictEqual(requests[0].headers.authorization, undefined);
        });
        test('shortlength: more declared than sent', async () => {
            await arm(app, { fault: 'shortlength', match: { path: ART }, by: 100 });
            const res = await rawRequest(app.base, { method: 'GET', path: ART });
            strictEqual(res.headers['content-length'], String(png.length + 100));
            ok(res.closed);
            ok(res.body.equals(png));
        });
        test('shortlength: less declared than sent', async () => {
            await arm(app, { fault: 'shortlength', match: { path: ART }, by: -100 });
            const res = await rawRequest(app.base, { method: 'GET', path: ART });
            strictEqual(res.headers['content-length'], String(png.length - 100));
            ok(res.body.equals(png));
        });
        test('gzip: a coded body although none was asked for', async () => {
            await arm(app, { fault: 'gzip', match: { path: ART } });
            const res = await rawRequest(app.base, {
                method: 'GET',
                path: ART,
                headers: { 'accept-encoding': 'identity' },
            });
            strictEqual(res.headers['content-encoding'], 'gzip');
            strictEqual(res.headers['content-length'], String(res.body.length));
            ok(gunzipSync(res.body).equals(png));
        });
        for (const [variant, name] of [
            ['traversal', '../../../etc/passwd'],
            ['absolute', '/etc/passwd'],
            ['windows', 'CON'],
            ['control', 'line\nbreak\u0000nul\u0007.wav'],
            ['backslash', '..\\..\\windows\\evil.wav'],
        ]) {
            test(`badname: ${variant}`, async () => {
                await arm(app, { fault: 'badname', match: { path: PILOT }, variant });
                const res = await app.call(PILOT, { method: 'HEAD' });
                const disposition = res.headers.get('content-disposition');
                ok(disposition.endsWith(`filename*=UTF-8''${encodeURIComponent(name)}`), disposition);
                ok(!/[\x00-\x1f]/.test(disposition));
            });
        }
        test('badname: a name of the caller', async () => {
            await arm(app, { fault: 'badname', match: { path: PILOT }, name: 'a"b.wav' });
            const res = await app.call(PILOT, { method: 'HEAD' });
            strictEqual(res.headers.get('content-disposition'), `attachment; filename="a\\"b.wav"; filename*=UTF-8''a%22b.wav`);
        });
        test('wrongtype: an error page where audio was declared', async () => {
            await arm(app, { fault: 'wrongtype', match: { path: PILOT } });
            const res = await app.call(PILOT);
            strictEqual(res.status, 200);
            strictEqual(res.headers.get('content-type'), 'text/html');
            ok((await res.text()).includes('<h1>'));
            await arm(app, { fault: 'wrongtype', match: { path: PILOT }, status: 502, type: 'text/plain', body: 'no' });
            const other = await app.call(PILOT);
            strictEqual(other.status, 502);
            strictEqual(await other.text(), 'no');
        });
        test('a body fault waits for a download that has a body', async () => {
            await arm(app, { fault: 'cut', match: { path: PILOT }, after: 10 });
            strictEqual((await app.call(PILOT, { method: 'HEAD' })).status, 200);
            const res = await rawRequest(app.base, { method: 'GET', path: PILOT });
            strictEqual(res.body.length, 10);
        });
    });
    describe('uploads', () => {
        test('redirect: an upload to the second origin, answered before the body is read', async () => {
            const path = '/api/show/studio/episode/pilot/transcript';
            await arm(app, { fault: 'redirect', match: { method: 'PUT', path }, to: 'second', status: 308 });
            const res = await rawRequest(app.base, {
                method: 'PUT',
                path,
                headers: { 'content-type': 'text/vtt', 'content-length': '100000' },
                body: Buffer.from('WEBVTT\n'),
            });
            strictEqual(res.status, 308);
            const location = res.headers.location;
            ok(location.startsWith(`${app.secondBase}/files/`));
            const text = Buffer.from('WEBVTT\n\nmoved\n');
            const stored = await fetch(location, {
                method: 'PUT',
                headers: { 'content-type': 'text/vtt', authorization: `Bearer ${TOKEN}` },
                body: new Uint8Array(text),
            });
            strictEqual(stored.status, 201);
            const answer = await stored.json();
            deepStrictEqual(answer, { id: new URL(location).pathname.slice(7), size: text.length, type: 'text/vtt' });
            ok(!JSON.stringify(answer).includes(TOKEN));
            const back = await fetch(location);
            ok((await bytesOf(back)).equals(text));
            const { requests } = await (await fetch(`${app.secondBase}/debug/requests`)).json();
            strictEqual(requests[0].method, 'PUT');
            strictEqual(requests[0].headers.authorization, `Bearer ${TOKEN}`);
        });
        test('early: an error before the body is read', async () => {
            const before = (await app.call(PILOT, { method: 'HEAD' })).headers.get('etag');
            await arm(app, { fault: 'early', match: { method: 'PUT', path: PILOT }, status: 503 });
            const res = await rawRequest(app.base, {
                method: 'PUT',
                path: PILOT,
                headers: { 'content-type': 'audio/wav', 'content-length': '1000000' },
                body: wavFile(1000),
            });
            strictEqual(res.status, 503);
            strictEqual(res.headers.connection, 'close');
            ok(res.closed);
            strictEqual((await app.call(PILOT, { method: 'HEAD' })).headers.get('etag'), before);
        });
        test('early: by default a 413', async () => {
            await arm(app, { fault: 'early', match: { method: 'PATCH' } });
            const res = await app.call('/api/upload/anything', {
                method: 'PATCH',
                headers: { 'tus-resumable': '1.0.0', 'content-type': 'application/offset+octet-stream', 'upload-offset': '0' },
                body: Buffer.alloc(10),
            });
            strictEqual(res.status, 413);
        });
        test('stallread: the body is never read and nothing answers', async () => {
            await arm(app, { fault: 'stallread', match: { method: 'PUT', path: PILOT }, ms: 400 });
            const quiet = await rawRequest(app.base, {
                method: 'PUT',
                path: PILOT,
                headers: { 'content-type': 'audio/wav', 'content-length': '5000' },
                body: wavFile(5000),
            }, 200);
            strictEqual(quiet.status, 0);
            strictEqual(quiet.closed, false);
            await arm(app, { fault: 'stallread', match: { method: 'PUT', path: PILOT }, ms: 300 });
            const dropped = await rawRequest(app.base, { method: 'PUT', path: PILOT, headers: { 'content-type': 'audio/wav', 'content-length': '10' } }, 3000);
            ok(dropped.closed);
            strictEqual(dropped.status, 0);
        });
        test('stallread: a client upload times out', async () => {
            await arm(app, { fault: 'stallread', match: { method: 'PUT', path: PILOT } });
            let failed = false;
            try {
                await app.call(PILOT, {
                    method: 'PUT',
                    headers: { 'content-type': 'audio/wav' },
                    body: wavFile(1024 * 1024),
                    signal: AbortSignal.timeout(300),
                });
            }
            catch {
                failed = true;
            }
            ok(failed);
        });
    });
    test('closing the app releases held connections', async () => {
        const own = await start({ config: { faults: true } });
        await arm(own, { fault: 'stall', match: { path: PILOT } });
        const pending = rawRequest(own.base, { method: 'GET', path: PILOT }, 5000);
        await new Promise((r) => setTimeout(r, 100));
        const t0 = Date.now();
        await own.close();
        ok((await pending).closed);
        ok(Date.now() - t0 < 2000);
    });
    describe('at the second origin', () => {
        const LINK = '/api/show/studio/episode/pilot/audio-download-link';
        const firedAt = async () => (await (await fetch(`${app.base}/debug/fault`)).json()).fired;
        const armAt = (body) => arm(app, { ...body, match: { ...body.match, origin: 'second' } });
        const linkTo = async () => (await (await app.call(LINK)).json()).url;
        const openParts = async () => {
            const res = await app.call('/api/multipart', {
                method: 'POST',
                headers: { 'content-type': 'application/json' },
                body: JSON.stringify({ show_id: 'studio', episode_id: 'longform', size: 100 }),
            });
            strictEqual(res.status, 201);
            return `/api/multipart/${(await res.json()).id}`;
        };
        const partAt = async (path) => (await (await app.call(`${path}/part/1`, { method: 'POST' })).json()).upload_url;
        const store = (url, redirect = 'follow') => fetch(url, { method: 'PUT', redirect, body: new Uint8Array(wavFile(100)) });
        test('a fault fires at the origin that it names, and only there', async () => {
            const url = await linkTo();
            await armAt({ fault: 'status', status: 403, count: 2 });
            strictEqual((await app.call(LINK)).status, 200);
            strictEqual((await fetch(altered(url))).status, 403);
            for (const status of [403, 403, 200])
                strictEqual((await fetch(url)).status, status);
            const { pathname: path } = new URL(url);
            deepStrictEqual((await firedAt()).map(({ id: _, ...fired }) => fired), [1, 2].map(() => ({ fault: 'status', method: 'GET', path, origin: 'second' })));
            await arm(app, { fault: 'status', status: 500 });
            strictEqual((await fetch(url)).status, 200);
        });
        test('only the storage has faults there', async () => {
            await armAt({ fault: 'status' });
            const id = app.second.put(new BufferContent(Buffer.from('abc'), 'audio/wav'));
            strictEqual((await fetch(`${app.secondBase}/files/${id}`)).status, 200);
            strictEqual((await fetch(`${app.secondBase}/debug/requests`)).status, 200);
            strictEqual((await fetch(await linkTo())).status, 503);
        });
        test('a download by a link is cut, altered, or answered by a page', async () => {
            const url = await linkTo();
            const { pathname, search } = new URL(url);
            const path = pathname + search;
            const headers = { authorization: undefined };
            await armAt({ fault: 'cut', after: 10 });
            const cut = await rawRequest(app.secondBase, { method: 'GET', path, headers });
            strictEqual(cut.headers['content-length'], String(PILOT_SIZE));
            ok(cut.body.equals(pilot.subarray(0, 10)));
            await armAt({ fault: 'corrupt', at: 5 });
            const corrupt = await bytesOf(await fetch(url));
            strictEqual(corrupt[5], pilot[5] ^ 0xff);
            await armAt({ fault: 'wrongtype' });
            strictEqual((await fetch(url)).headers.get('content-type'), 'text/html');
            await armAt({ fault: 'stall', after: 10, ms: 300 });
            const stalled = await rawRequest(app.secondBase, { method: 'GET', path, headers }, 3000);
            ok(stalled.closed);
            ok(stalled.body.equals(pilot.subarray(0, 10)));
        });
        test('redirect: a download goes to the same URL at the third origin', async () => {
            const url = await linkTo();
            await armAt({ fault: 'redirect', to: 'third', status: 302 });
            const res = await fetch(url, { redirect: 'manual' });
            strictEqual(res.status, 302);
            strictEqual(res.headers.get('location'), url.replace(app.secondBase, app.thirdBase));
            await armAt({ fault: 'redirect', to: 'third', status: 302 });
            ok((await bytesOf(await fetch(url))).equals(pilot));
        });
        test('redirect: a part goes to the third origin with its body, and still arrives', async () => {
            const path = await openParts();
            const url = await partAt(path);
            await armAt({ fault: 'redirect', to: 'third', match: { method: 'PUT' } });
            const first = await store(url, 'manual');
            strictEqual(first.status, 307);
            const stored = await store(first.headers.get('location'));
            strictEqual(stored.status, 200);
            const etag = stored.headers.get('etag');
            deepStrictEqual(await (await app.call(`${path}/part`)).json(), [{ part_number: 1, etag, size: 100 }]);
            strictEqual((await app.call(path, { method: 'DELETE' })).status, 204);
        });
        test('redirect: a request to the API lands at the third origin as well', async () => {
            await arm(app, { fault: 'redirect', match: { path: ART }, to: 'third' });
            const res = await app.call(ART);
            ok(res.url.startsWith(`${app.thirdBase}/files/`));
            ok((await bytesOf(res)).equals(png));
        });
        test('partlost: a part is acknowledged and forgotten', async () => {
            const path = await openParts();
            const url = await partAt(path);
            await armAt({ fault: 'partlost' });
            const lost = await store(url);
            strictEqual(lost.status, 200);
            const parts = [{ part_number: 1, etag: lost.headers.get('etag') }];
            const complete = () => app.call(`${path}/complete`, {
                method: 'POST',
                headers: { 'content-type': 'application/json' },
                body: JSON.stringify({ parts }),
            });
            const refused = await complete();
            strictEqual(refused.status, 400);
            strictEqual((await refused.json()).message, 'Parts are missing: 1');
            strictEqual((await store(url)).headers.get('etag'), parts[0].etag);
            strictEqual((await complete()).status, 200);
        });
        test('status: a session answers it to an append and keeps its bytes', async () => {
            const res = await app.call('/api/show/studio/episode/longform/audio-session', { method: 'POST' });
            const { uploadUrl } = await res.json();
            const append = () => fetch(uploadUrl, {
                method: 'PUT',
                headers: { 'content-range': 'bytes 0-99/100' },
                body: new Uint8Array(wavFile(100)),
            });
            await armAt({ fault: 'status', status: 503, retryAfter: 1, match: { method: 'PUT' } });
            const refused = await append();
            deepStrictEqual([refused.status, refused.headers.get('retry-after')], [503, '1']);
            deepStrictEqual((await (await fetch(uploadUrl)).json()).nextExpectedRanges, ['0-']);
            strictEqual((await append()).status, 201);
        });
        test('a held connection there does not outlive the server', async () => {
            const own = await start({ config: { faults: true }, second: true });
            const { url } = await (await own.call(LINK)).json();
            await arm(own, { fault: 'stallread', match: { origin: 'second' } });
            const waiting = fetch(url).then(() => 'answered', () => 'dropped');
            while (0 === (await (await fetch(`${own.base}/debug/fault`)).json()).fired.length)
                await sleep(5);
            await own.close();
            strictEqual(await waiting, 'dropped');
        });
    });
    test('notready: a download is answered 202 with Retry-After, and then served', async () => {
        await arm(app, { fault: 'notready', match: { path: PILOT }, retryAfter: 2 });
        const res = await app.call(PILOT);
        deepStrictEqual([res.status, res.headers.get('retry-after')], [202, '2']);
        deepStrictEqual(await res.json(), { state: 'pending' });
        ok((await bytesOf(await app.call(PILOT))).equals(pilot));
    });
});
//# sourceMappingURL=faults.integration.test.js.map