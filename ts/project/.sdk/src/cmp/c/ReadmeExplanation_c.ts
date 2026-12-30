import type { Grammar } from '@voxgig/sdkgen'

import {
  cmp, Content, each, entityListVar, entityOps, exampleValue, fileExampleVarName, introOps, mockExample,
  optionPath, pickExampleEntity, seriesList, stringLiteral,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cIdent } from './utility_c'

import { LANG, cEntityName } from './Language_c'


const lit = (text: string): string => stringLiteral(LANG, text)

const code = (name: string): string => '`' + name + '`'

const jsonMap = (pairs: [string, string][]): string =>
  '{' + pairs.map(([k, v]) => JSON.stringify(k) + ':' + v).join(',') + '}'

const JSON_TEXT: Grammar = {
  str: (s) => JSON.stringify(s), int: '1', float: '1', bool: 'true', nul: 'null', arr: '[]', obj: '{}',
  map: jsonMap,
  none: () => 'null',
}

// The names the program below declares in main, beside its entity's variable.
const LOCALS = ['args', 'client', 'data', 'err', 'filter', 'main', 'match', 'result', 'seed', 'show']


// The entity whose calls the section shows: one that loads by a match and
// lists, where the API has one.
function shownEntity(model: any): { entity: any, primaryOp: string | null } {
  const entity = getModelPath(model, `main.${KIT}.entity`)
  const both = each(entity).find((ent: any) => ['load', 'list'].every((op) => entityOps(ent).includes(op)) &&
    0 < (mockExample(ent, 'load', () => '').call ?? []).length)
  return null == both ? pickExampleEntity(entity) : { entity: both, primaryOp: 'list' }
}


// A map built pair by pair, `use` of it, and its release.
function lent(name: string, pairs: [string, string][], use: string): string {
  return `    voxgig_value* ${name} = v_map();
${pairs.map(([k, v]) => `    voxgig_map_set(voxgig_as_map(${name}), ${lit(k)}, ${v});\n`).join('')}    ${use};
    voxgig_release(${name});
`
}


function outcome(what: string, works: string): string {
  return `    if (err) {
        fprintf(stderr, "${what} failed: %s\\n", err->msg);
        pn_error_free(err);
        err = NULL;
    } else {
${works}    }
`
}


// The program's calls, and the test records they read as JSON.
function calls(model: any): { text: string, seed: string | null } {
  const { entity: ent, primaryOp } = shownEntity(model)

  if (null == primaryOp) {
    return {
      seed: null,
      text: lent('args', [['path', 'v_str("/api/resource")'], ['method', 'v_str("GET")']],
        'voxgig_value* result = sdk_direct(client, args, &err)') + outcome('direct', '        show(result);\n'),
    }
  }

  const evar = fileExampleVarName(ent.name, LANG, LOCALS)
  const all = entityListVar(evar, LANG)
  const ops = entityOps(ent)
  const one = ops.includes('load') ? 'load' : 'list' === primaryOp ? null : primaryOp

  const mock = (op: string, grammar: Grammar) =>
    mockExample(ent, op, (it) => exampleValue(grammar, it.type, it.text))
  const call = (op: string, arg: string, out: string): string => {
    const pairs = (mock(op, LANG.call!.grammar).call ?? []) as [string, string][]
    const use = (value: string) => `${out}${evar}->vt->${op}(${evar}, ${value}, NULL, &err)`
    return 0 === pairs.length ? `    ${use('NULL')};\n` : lent(arg, pairs, use(arg))
  }

  const parts = [`    Entity* ${evar} = ${cIdent(model)}_${cEntityName(ent.name)}(client, NULL);\n`]
  if (null != one) {
    parts.push(call(one, ['load', 'remove'].includes(one) ? 'match' : 'data', '') +
      outcome(one, `        show(${evar}->vt->data(${evar}, NULL));\n`))
  }
  if (ops.includes('list')) {
    parts.push(call('list', 'filter', `Entity** ${all} = `) +
      outcome('list', `        for (size_t i = 0; ${all}[i]; i++) {
            show(${all}[i]->vt->data(${all}[i], NULL));
        }
        entity_list_free(${all});
`))
  }

  const mocks = [one, ops.includes('list') ? 'list' : null].filter((op) => null != op)
    .map((op) => mock(op as string, JSON_TEXT))
  const record = [...new Map(mocks.flatMap((m) => (m.record ?? []) as [string, string][]))]
  const seed = 0 === record.length ? null : ['entity', ent.name, mocks[0].key]
    .reduceRight((inner: string, k: string) => jsonMap([[k, inner]]), jsonMap(record))

  return { seed, text: parts.join('\n') + `\n    entity_free(${evar});\n` }
}


// One whole program, in test mode, that frees everything it is handed.
function freeingProgram(model: any): string {
  const { text, seed } = calls(model)
  const client = `    ${model.const.Name}SDK* client = test_sdk(`
  return `#include <stdio.h>
#include <stdlib.h>
#include "core/api.h"

static void show(voxgig_value* value) {
    char* text = voxgig_to_json(value);
    printf("%s\\n", text);
    free(text);
    voxgig_release(value);
}

int main(void) {
    PNError* err = NULL;
${null == seed ? client + 'NULL, NULL);\n' : `    voxgig_value* seed = json_parse(
        ${lit(seed)});
${client}seed, NULL);
    voxgig_release(seed);
`}    if (NULL == client) return 1;

${text}    ${cIdent(model)}_sdk_free(client);
    return 0;
}`
}


function memoryText(model: any): string {
  const ident = cIdent(model)
  const ops = introOps(model)
  const { entity: ent } = shownEntity(model)
  const same = ops.filter((op) => 'list' !== op)
  const fetch = optionPath(model, 'system.fetch')

  const rows = [
    ['A `voxgig_value*`: one you built, or one that ' + (0 === ops.length ? '' : '`vt->data`, ') +
      '`sdk_direct`' + (0 === ops.length ? '' : ',') + ' or `getp` returned', 'voxgig_release'],
    ...(null == ent ? [] : [['An `Entity*` from `' + ident + '_' + cEntityName(ent.name) +
      '`, another accessor, or `vt->make`', 'entity_free']]),
    ...(ops.includes('list') ? [['The array `vt->list` returned, and the entities in it', 'entity_list_free']] : []),
    ['A `PNError*`', 'pn_error_free'],
    ['A client', ident + '_sdk_free'],
    ['Text from `voxgig_to_json`', 'free'],
  ]

  const orders = [
    ...(0 === same.length ? [] : [`${seriesList(same.map(code))} return${1 === same.length ? 's' : ''} the entity`,
      `you called ${1 === same.length ? 'it' : 'them'} on, so free that entity once.`]),
    ...(null == ent ? [] : ['Free a client and its entities in any order.']),
  ]

  return `### Memory

What a call makes for itself is freed when the call returns. What you build,
and what a call hands you, is yours to free:

| What you hold | What frees it |
| --- | --- |
${rows.map(([held, by]) => `| ${held} | ${code(by)} |\n`).join('')}
${0 === orders.length ? '' : orders.join('\n') + '\n\n'}This program frees everything it holds:

\`\`\`c
${freeingProgram(model)}
\`\`\`

The other examples here leave that out to stay short. They also pass values
straight to \`cmap\`, as in \`cmap(1, "id", v_str("example_id"))\`. \`cmap\` and
\`clist\` take a reference of their own to each value, so the one \`v_str\`
returned is never released. A program that makes calls for a long time
builds its arguments, and the answers of its own functions, with
\`voxgig_map_set\`, which takes over the value you pass it, or with
\`json_parse\`, which returns a whole tree to release at once.

A function you give the SDK, such as ${null == fetch ? '' : `a transport in \`${fetch}\` or `}a
feature's sink, is handed values that are freed when the call returns, and
so is the value it answers with. To keep one, take a reference with
\`voxgig_retain\`, and copy any text \`get_str\` gave you.

Reference counts are not atomic, so use a client, its entities, and their
values on one thread at a time.

`
}


const ReadmeExplanation = cmp(function ReadmeExplanation(props: any) {
  const { target, ctx$: { model } } = props

  Content(`### Data as \`voxgig_value*\`

The C SDK uses a single dynamic \`voxgig_value*\` type throughout rather than
a typed struct per entity. \`voxgig_value\` is the vendored voxgig struct
port (a JSON-shaped tagged union: string, number, bool, list, map, null,
undef). This mirrors the dynamic nature of the API and keeps the SDK
flexible: code that works with \`voxgig_value\` needs no regeneration when
the API schema changes. The typed models in \`entity/types.h\` follow the
schema only when the SDK is regenerated.

Build request maps with the \`cmap\` / \`clist\` / \`v_str\` / \`v_num\` /
\`v_bool\` helper builders, and read fields back with \`getp\` (or the typed
\`get_str\` / \`get_bool\` / \`to_int\`); use \`to_map\` to safely coerce a
value to a map.

${memoryText(model)}### Error handling

Fallible functions return a \`voxgig_value*\` (or a struct pointer) and take a
trailing \`PNError** err\` out-param. On success \`*err\` is left \`NULL\`; on
failure \`*err\` points to a heap \`PNError\` carrying \`code\` and \`msg\`.
Always initialise \`PNError* err = NULL;\` and branch on it after each call.

### Project structure

\`\`\`
${target.name}/
├── core/          -- Pipeline types, config, entity base, client (client.c), api.h + sdk.h
├── entity/        -- Per-entity implementations (one .c each)
├── feature/       -- Feature implementations
├── utility/       -- Utilities + the vendored voxgig struct port (utility/struct)
├── tests/         -- Test binaries (each a standalone main())
└── Makefile       -- Builds libsdk.a and runs every tests/*.c
\`\`\`

The public entry header is \`core/api.h\` — it includes \`core/sdk.h\` (the
umbrella runtime header) and declares each entity's constructor and SDK
accessor. Include it and link against \`libsdk.a\`.

`)

})


export {
  ReadmeExplanation
}
