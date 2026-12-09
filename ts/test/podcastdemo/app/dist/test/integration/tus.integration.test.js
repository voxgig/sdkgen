import { deepStrictEqual, ok, strictEqual } from 'node:assert';
import { after, before, describe, test } from 'node:test';
import { parseMetadata } from '../../src/routes/upload.routes.js';
import { bytesOf, start, wavFile } from '../helpers.js';
const TUS = { 'tus-resumable': '1.0.0' };
const b64 = (s) => Buffer.from(s).toString('base64');
describe('tus protocol extensions', () => {
    let app;
    before(async () => {
        app = await start({ config: { limits: { audio: 4096, transcript: 64 } } });
    });
    after(() => app.close());
    for (const path of ['/api/upload', '/api/upload/any']) {
        test(`OPTIONS ${path} states the version, extensions and maximum`, async () => {
            const res = await app.call(path, { method: 'OPTIONS' });
            strictEqual(res.status, 204);
            strictEqual(res.headers.get('tus-resumable'), '1.0.0');
            strictEqual(res.headers.get('tus-version'), '1.0.0');
            strictEqual(res.headers.get('tus-extension'), 'creation,expiration,termination');
            strictEqual(res.headers.get('tus-max-size'), '4096');
            strictEqual((await fetch(app.base + path, { method: 'OPTIONS' })).status, 401);
        });
    }
    test('creation, append, expiration and termination by the tus headers alone', async () => {
        const file = wavFile(300, 4);
        const created = await app.call('/api/upload', {
            method: 'POST',
            headers: {
                ...TUS,
                'upload-length': String(file.length),
                'upload-metadata': `show_id ${b64('studio')},episode_id ${b64('longform')},filename ${b64('../x.wav')}`,
            },
        });
        strictEqual(created.status, 201);
        strictEqual(created.headers.get('tus-resumable'), '1.0.0');
        const location = created.headers.get('location');
        ok(/^\/api\/upload\/[A-Za-z0-9_-]{12}$/.test(location));
        ok(Date.parse(created.headers.get('upload-expires')) > Date.now());
        strictEqual((await bytesOf(created)).length, 0);
        const session = await (await app.call(location)).json();
        deepStrictEqual([session.slot, session.type, session.size, session.offset], ['audio', 'audio/wav', 300, 0]);
        const head = await app.call(location, { method: 'HEAD', headers: TUS });
        ok(head.headers.get('upload-expires'));
        const patched = await app.call(location, {
            method: 'PATCH',
            headers: { ...TUS, 'content-type': 'application/offset+octet-stream', 'upload-offset': '0' },
            body: file,
        });
        strictEqual(patched.status, 204);
        ok(patched.headers.get('upload-expires'));
        ok((await bytesOf(await app.call('/api/show/studio/episode/longform/audio'))).equals(file));
        const gone = await app.call(location, { method: 'DELETE', headers: TUS });
        strictEqual(gone.status, 204);
        strictEqual(gone.headers.get('tus-resumable'), '1.0.0');
        strictEqual((await app.call(location)).status, 404);
    });
    test('creation is refused as the JSON create is', async () => {
        const create = (headers) => app.call('/api/upload', { method: 'POST', headers });
        const meta = `show_id ${b64('studio')},episode_id ${b64('longform')}`;
        strictEqual((await create({ 'upload-length': '10', 'upload-metadata': meta })).status, 412);
        strictEqual((await create({ ...TUS, 'upload-length': 'ten', 'upload-metadata': meta })).status, 400);
        strictEqual((await create({ ...TUS, 'upload-length': '0', 'upload-metadata': meta })).status, 400);
        strictEqual((await create({ ...TUS, 'upload-length': '10' })).status, 400);
        strictEqual((await create({ ...TUS, 'upload-length': '10', 'upload-metadata': `${meta},slot ${b64('artwork')}` })).status, 400);
        strictEqual((await create({ ...TUS, 'upload-length': '4097', 'upload-metadata': meta })).status, 413);
        strictEqual((await create({ ...TUS, 'upload-length': '10', 'upload-metadata': `show_id ${b64('studio')},episode_id ${b64('nope')}` }))
            .status, 404);
        const transcript = await create({
            ...TUS,
            'upload-length': '10',
            'upload-metadata': `${meta},slot ${b64('transcript')}`,
        });
        strictEqual(transcript.status, 201);
        await app.call(transcript.headers.get('location'), { method: 'DELETE' });
    });
    test('Upload-Metadata parsing', () => {
        deepStrictEqual(parseMetadata(`a ${b64('x y')},empty,b ${b64('é')}`), { a: 'x y', empty: '', b: 'é' });
        deepStrictEqual(parseMetadata(undefined), {});
        let refused = false;
        try {
            parseMetadata('a b c');
        }
        catch {
            refused = true;
        }
        ok(refused);
    });
});
//# sourceMappingURL=tus.integration.test.js.map