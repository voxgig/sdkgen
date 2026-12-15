"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.INTRO = void 0;
const canonType_1 = require("../helpers/canonType");
const opExample_1 = require("../helpers/opExample");
const optionkey_1 = require("../helpers/optionkey");
const keyed_1 = require("./keyed");
const names_1 = require("./names");
const quoted = (v) => JSON.stringify(v);
const JS_MAP = {
    open: '{ ', close: ' }', sep: ': ', key: names_1.jsKey, str: (v) => "'" + v + "'",
};
function tsExampleLiteral(type) {
    const k = (0, canonType_1.canonScalarKey)(type);
    if ('NULL' === k)
        return 'null';
    if ('INTEGER' === k || 'NUMBER' === k)
        return '1';
    if ('BOOLEAN' === k)
        return 'true';
    if ('ARRAY' === k)
        return '[]';
    if ('OBJECT' === k)
        return '{}';
    return `'example'`;
}
const INTRO = {
    ts: {
        rank: 10,
        example: (x) => {
            const ex = x.entity.Name;
            const v = (0, keyed_1.exampleVarName)(ex.toLowerCase(), 'ts');
            let call = '';
            if ('list' === x.op) {
                call = `const items = await client.${ex}().list(${(0, keyed_1.listMatchArg)('ts', x.entity)})`;
            }
            else if ('load' === x.op) {
                const arg = (0, keyed_1.matchArg)('ts', x.entity, 'load', x.idF, (0, opExample_1.idLiteral)(x.entity, 'load', x.idF));
                call = `const ${v} = await client.${ex}().load(${arg})`;
            }
            else if ('create' === x.op || 'update' === x.op || 'patch' === x.op) {
                // The id is left out only where the request shape says it is
                // optional: one that comes from a path parameter is required.
                const items = (0, opExample_1.requestExampleItems)(x.entity, x.op)
                    .filter((it) => (it.name !== x.idF && it.name !== 'id') || !it.optional);
                const required = items.filter((it) => !it.optional);
                const lines = (required.length ? required : items.slice(0, 3))
                    .map((it) => `  ${(0, names_1.jsKey)(it.name)}: ${tsExampleLiteral(it.type)},`);
                const body = lines.length ? `\n${lines.join('\n')}\n` : '';
                call = `const ${v} = await client.${ex}().${x.op}({${body}})`;
            }
            return `const client = new ${x.Name}SDK(${(0, optionkey_1.optionMap)(x.needs, JS_MAP)})${call ? '\n' + call : ''}`;
        },
    },
    js: {
        rank: 20,
        example: (x) => {
            const call = (0, keyed_1.introCall)('js', x);
            return `const client = new ${x.Name}SDK(${(0, optionkey_1.optionMap)(x.needs, JS_MAP)})` +
                (call ? `\nconst ${call.resultVar} = await ${call.expr}` : '');
        },
    },
    py: {
        rank: 30,
        example: (x) => {
            const call = (0, keyed_1.introCall)('py', x);
            const args = (0, optionkey_1.optionMap)(x.needs, { open: '{', close: '}', sep: ': ', key: quoted, str: quoted });
            return `client = ${x.Name}SDK(${args})` +
                (call ? `\n${call.resultVar} = ${call.expr}` : '');
        },
    },
    go: {
        rank: 40,
        example: (x) => {
            const call = (0, keyed_1.introCall)('go', x);
            const args = (0, optionkey_1.optionMap)(x.needs, { open: 'map[string]any{', close: '}', sep: ': ', key: quoted, str: quoted });
            return `client, err := sdk.New${x.Name}SDK(${'' === args ? 'nil' : args})` +
                (call ? `\n${call.resultVar}, err := ${call.expr}` : '');
        },
    },
    php: {
        rank: 50,
        example: (x) => {
            const call = (0, keyed_1.introCall)('php', x);
            const args = (0, optionkey_1.optionMap)(x.needs, { open: '[', close: ']', sep: ' => ', key: quoted, str: quoted });
            return `$client = new ${x.Name}SDK(${args});` +
                (call ? `\n$${call.resultVar} = ${call.expr};` : '');
        },
    },
    rb: {
        rank: 60,
        example: (x) => {
            const call = (0, keyed_1.introCall)('rb', x);
            const args = (0, optionkey_1.optionMap)(x.needs, { open: '{', close: '}', sep: ' => ', key: quoted, str: quoted });
            return `client = ${x.Name}SDK.new${'' === args ? '' : '(' + args + ')'}` +
                (call ? `\n${call.resultVar} = ${call.expr}` : '');
        },
    },
    lua: {
        rank: 70,
        example: (x) => {
            const call = (0, keyed_1.introCall)('lua', x);
            const args = (0, optionkey_1.optionMap)(x.needs, { open: '{', close: '}', sep: ' = ', key: (k) => '[' + quoted(k) + ']', str: quoted });
            return `local client = sdk.new(${args})` +
                (call ? `\nlocal ${call.resultVar}, err = ${call.expr}` : '');
        },
    },
};
exports.INTRO = INTRO;
//# sourceMappingURL=intro.js.map