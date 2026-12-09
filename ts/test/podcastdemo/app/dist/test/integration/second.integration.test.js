import { deepStrictEqual, ok, strictEqual } from 'node:assert';
import { after, before, describe, test } from 'node:test';
import { BufferContent } from '../../src/content/content.js';
import { bytesOf, start, TOKEN } from '../helpers.js';
describe('the second origin', () => {
    let app;
    let second;
    before(async () => {
        app = await start({ second: true });
        second = app.secondBase;
    });
    after(() => app.close());
    test('listens on its own origin and takes no credential', async () => {
        ok(second !== app.base);
        const id = app.second.put(new BufferContent(Buffer.from('abc'), 'audio/wav'));
        const res = await fetch(`${second}/files/${id}`);
        strictEqual(res.status, 200);
        strictEqual(res.headers.get('content-type'), 'audio/wav');
        strictEqual(res.headers.get('content-length'), '3');
        strictEqual(await res.text(), 'abc');
        const head = await fetch(`${second}/files/${id}`, { method: 'HEAD' });
        strictEqual(head.headers.get('content-length'), '3');
    });
    test('accepts bytes by PUT and POST', async () => {
        for (const method of ['PUT', 'POST']) {
            const res = await fetch(`${second}/files/up-${method}`, {
                method,
                headers: { 'content-type': 'application/octet-stream' },
                body: new Uint8Array([1, 2, 3, 4]),
            });
            strictEqual(res.status, 201);
            deepStrictEqual(await res.json(), { id: `up-${method}`, size: 4, type: 'application/octet-stream' });
            ok((await bytesOf(await fetch(`${second}/files/up-${method}`))).equals(Buffer.from([1, 2, 3, 4])));
        }
        strictEqual((await fetch(`${second}/files/a.b`, { method: 'PUT', body: 'x' })).status, 400);
    });
    test('records every request and serves the record, and nothing else echoes it', async () => {
        await fetch(`${second}/debug/requests`, { method: 'DELETE' });
        const secret = 'canary-credential-value';
        const responses = [
            await fetch(`${second}/files/missing?token=${secret}`, {
                headers: { authorization: `Bearer ${secret}`, cookie: `s=${secret}` },
            }),
            await fetch(`${second}/nowhere/${secret}`, { headers: { 'proxy-authorization': secret } }),
            await fetch(`${second}/files/plain`, {
                method: 'PUT',
                headers: { authorization: secret },
                body: new Uint8Array(1),
            }),
            await fetch(`${second}/files/${'x'.repeat(65)}?k=${secret}`, { method: 'PUT', body: 'x' }),
        ];
        for (const res of responses) {
            const text = await res.text();
            const head = [...res.headers.entries()].join('\n');
            ok(!text.includes(secret), text);
            ok(!head.includes(secret), head);
        }
        deepStrictEqual(responses.map((r) => r.status), [404, 404, 201, 400]);
        const { requests } = await (await fetch(`${second}/debug/requests`)).json();
        strictEqual(requests.length, 4);
        deepStrictEqual(requests[0].query, { token: secret });
        strictEqual(requests[0].path, '/files/missing');
        strictEqual(requests[0].headers.authorization, `Bearer ${secret}`);
        strictEqual(requests[0].headers.cookie, `s=${secret}`);
        strictEqual(requests[1].headers['proxy-authorization'], secret);
        strictEqual(requests[2].method, 'PUT');
        strictEqual((await fetch(`${second}/debug/requests`, { method: 'DELETE' })).status, 204);
        deepStrictEqual((await (await fetch(`${second}/debug/requests`)).json()).requests, []);
    });
    test('the main origin still demands its credential', async () => {
        strictEqual((await fetch(`${app.base}/api/show`)).status, 401);
        strictEqual((await fetch(`${app.base}/api/show`, { headers: { authorization: `Bearer ${TOKEN}` } })).status, 200);
    });
});
//# sourceMappingURL=second.integration.test.js.map