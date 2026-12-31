
import { cmp, each, Content, codecTier, canonKey, canonScalarKey, File, isAuthActive, entityIdField, entityOps, bodyNote, fieldsComment, entityClassName, entityCollection, matchExampleItems, requestExampleItems, featureDocs, fact, optionDocs, requiredItems, activationNote, optionLines } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers, ReadmeRefValues,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { perlListArgs, perlStringLiteral, perlObject, quickOptions } from './utility_perl'
import { fileLang } from './fileexample_perl'


// A type-correct, executable Perl literal for a field's canonical type.
function perlLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'undef'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return '1'
  if ('ARRAY' === k) return '[]'
  if ('OBJECT' === k) return '{}'
  return perlStringLiteral(placeholder)
}


// Perl has no static types; describe field shapes with idiomatic Perl terms.
function perlType(type: any): string {
  const k = canonKey(type)
  const m: Record<string, string> = {
    STRING: 'string', INTEGER: 'integer', NUMBER: 'number',
    BOOLEAN: 'boolean', ARRAY: 'arrayref', OBJECT: 'hashref', NULL: 'undef',
  }
  return m[k] || 'scalar'
}


const LIST_ALL = ' The match is optional — call `list` with no argument to list all records.'

const OP_SIGNATURES: Record<string, { sig: string, returns: string, desc: string }> = {
  load: {
    sig: 'load($reqmatch, $ctrl) -> EntyClass',
    returns: 'the entity',
    desc: 'Load a single entity matching the given criteria. Returns the entity, whose record `data_get` reads, and dies on error.',
  },
  list: {
    sig: 'list($reqmatch, $ctrl) -> arrayref',
    returns: 'an arrayref of entities, one per record',
    desc: 'List entities matching the given criteria.' + LIST_ALL + ' Returns an arrayref of entities, one per record (`data_get` reads each record), and dies on error.',
  },
  create: {
    sig: 'create($reqdata, $ctrl) -> EntyClass',
    returns: 'the created entity',
    desc: 'Create a new entity with the given data. Returns the created entity and dies on error.',
  },
  update: {
    sig: 'update($reqdata, $ctrl) -> EntyClass',
    returns: 'the updated entity',
    desc: 'Update an existing entity. The data must include the entity `id`. Returns the updated entity and dies on error.',
  },
  patch: {
    sig: 'patch($reqdata, $ctrl) -> EntyClass',
    returns: 'the patched entity',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Returns the patched entity and dies on error.',
  },
  remove: {
    sig: 'remove($reqmatch, $ctrl) -> EntyClass',
    returns: 'the removed entity',
    desc: 'Remove the entity matching the given criteria. Returns the entity, marked as deleted, and dies on error.',
  },
}



const ReadmeRef = cmp(function ReadmeRef(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const publishedEntities = each(entity).filter((e: any) => e.active !== false)


  File({ name: 'REFERENCE.md' }, () => {

    Content(`# ${model.Name} ${target.title} SDK Reference

Complete API reference for the ${model.Name} ${target.title} SDK.


## ${model.Name}SDK

### Constructor

`)

    const listed = 0 === optionDocs(model, [], target).length ? '' :
      ', listed under [Client options](#client-options)'

    Content(`\`\`\`perl
use lib 'lib';
use ${model.const.Name}SDK;

my $client = ${model.const.Name}SDK->new($options);
\`\`\`

Create a new SDK client instance.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`$options\` | \`hashref\` | SDK configuration options${listed}. |
`)

    ReadmeRefServers({ target })


    Content(`
### Static Methods

`)

    Content(`#### \`${model.const.Name}SDK->test($testopts, $sdkopts)\`

Create a test client with mock features active. Both arguments may be \`undef\`.

\`\`\`perl
my $client = ${model.const.Name}SDK->test();
\`\`\`

`)


    Content(`
### Instance Methods

`)


    // Entity factory methods
    publishedEntities.map((ent: any) => {
      Content(`#### \`${ent.Name}($entopts)\`

Create a new \`${ent.Name}\` entity instance. Pass \`undef\` for none.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`options() -> hashref\`

Return a deep copy of the current SDK options.

#### \`get_utility() -> utility\`

Return a copy of the SDK utility object.

#### \`direct($fetchargs) -> hashref\`

Make a direct HTTP request to any API endpoint. Returns a result \`hashref\` with \`ok\`, \`status\`, \`headers\`, \`data\`, and \`text\` (or \`err\` on failure). This escape hatch never dies — branch on \`$result->{ok}\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`$fetchargs->{path}\` | \`string\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`$fetchargs->{method}\` | \`string\` | HTTP method (default: \`'GET'\`). |
| \`$fetchargs->{params}\` | \`hashref\` | Path parameter values. |
| \`$fetchargs->{query}\` | \`hashref\` | Query string parameters, added after a query in the path. |
| \`$fetchargs->{headers}\` | \`hashref\` | Request headers (merged with defaults). |
| \`$fetchargs->{body}\` | \`any\` | Request body (hashrefs are JSON-serialized). |

**Returns:** \`hashref\`

#### \`prepare($fetchargs) -> hashref\`

Prepare a fetch definition without sending. Returns the \`fetchdef\` and dies on error.

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`data_get()`', direct: '`direct()`' })

    ReadmeRefValues({
      target,
      forms: [
        ['a `Time::Piece` or a `DateTime`', 'its ISO 8601 text'],
        ['a boolean of a JSON module, `\\1` or `\\0`', '`true` or `false`'],
        ['a `Math::BigInt` or a `Math::BigFloat`', 'its number, with every digit'],
        ['a `Set::Object`, a `Set::Scalar` or a `Set::Tiny`', 'a list'],
        ['an object with a `TO_JSON` method', 'what that method returns'],
        ['an object that overloads `""`', 'its text'],
        ['any other object based on a hash', 'an object that holds its fields'],
      ],
      map: 'a hash',
      formless: 'a code reference, a filehandle or a `qr//` pattern',
      direct: '`direct()`',
      names: 'a hash, an object based on one or a list of pairs',
    })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      // Model-driven id key: null when this entity has no id-like field.
      const idF = entityIdField(ent)
      const eVar = ent.name

      Content(`
---

## ${ent.Name} entity

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`perl
my $${eVar} = $client->${ent.Name};
\`\`\`

`)


      // Field schema
      if (fields.length > 0) {
        Content(`### Fields

| Field | Type | Required | Description |
| --- | --- | --- | --- |
`)
        each(fields, (field: any) => {
          const req = field.r ? 'Yes' : 'No'
          const desc = fact(model.main[KIT], 'field')[ent.name]?.[field.n]?.desc.cell ?? ''
          Content(`| \`${field.n}\` | \`${perlType(field.t)}\` | ${req} | ${desc} |
`)
        })

        Content(`
`)

        ReadmeRefFieldUse({ entity: ent })
      }


      const bodyWords = () => ({
        tier: codecTier(target),
        values: 'a byte string, a character string, sent as UTF-8, or a filehandle',
        once: 'a filehandle',
        source: 'a source made by `$client->binary->bytes($data, { name => ..., type => ... })`',
        feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) =>
          `my $${'list' === op ? 'results' : 'result'} = $client->${ent.Name}->${op}({
${args.map((it) => `    ${perlStringLiteral(it.name)} => ${perlLit(it.type, it.text)},\n`).join('')}});`,
      })


      // Operation details
      if (opnames.length > 0) {
        Content(`### Operations

`)

        opnames.map((opname: string) => {
          const info = OP_SIGNATURES[opname]
          if (!info) return
          const needs = requiredItems(ent, opname).map((it: any) => it.name)
          const desc = info.desc.replace(' The data must include the entity `id`.',
            null != idF && needs.includes(idF) ? ' The data must include the entity `' + idF + '`.' : '')
            .replace(LIST_ALL, 0 === needs.length ? LIST_ALL : ' The match must include ' + needs.map((n: string) => '`' + n + '`').join(', ') + '.')

          Content(`#### \`${info.sig.replace('EntyClass', entityClassName(ent, entityCollection(model)))}\`

${desc}

`)

          if ('load' === opname || 'remove' === opname) {
            const matchItems = matchExampleItems(ent, opname, idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = 0 < matchItems.length
              ? `{ ${matchItems.map((it: any) =>
                `${perlStringLiteral(it.name)} => ${perlLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)}`).join(', ')} }`
              : ''
            Content(`\`\`\`perl
my $result = $client->${ent.Name}->${opname}(${arg});
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`perl
my $results = $client->${ent.Name}->list${perlListArgs(ent)};
for my $${eVar} (@$results) {
    print $${eVar}->data_get->{id}, "\\n";
}
\`\`\`

`)
          }
          else if ('create' === opname) {
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`perl
my $result = $client->${ent.Name}->create({
`)
            createItems.map((it: any) => {
              Content(`    ${perlStringLiteral(it.name)} => ${perlLit(it.type, 'example_' + it.name)},  # ${perlType(it.type)}
`)
            })
            Content(`});
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateLines = updateItems.map((it: any) =>
              `    ${perlStringLiteral(it.name)} => ${perlLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)},\n`).join('') +
              fieldsComment(ent.op[opname], opname, '    # ')

            Content(`\`\`\`perl
my $result = $client->${ent.Name}->${opname}({
${updateLines}});
\`\`\`

`)
          }

          if ('create' === opname || 'update' === opname || 'patch' === opname) {
            const note = bodyNote(ent.op[opname], bodyWords())
            if ('' !== note) Content(note)
          }
        })
      }


      ReadmeRefFiles({ target, entity: ent, lang: fileLang(model, ent, target) })

      // Common methods
      Content(`### Common Methods

#### \`data_get() -> hashref\`

Get the entity data.

#### \`data_set($data)\`

Set the entity data.

#### \`match_get() -> hashref\`

Get the entity match criteria.

#### \`match_set($match)\`

Set the entity match criteria.

#### \`make() -> entity\`

Create a new \`${ent.Name}\` entity instance with the same options.

#### \`get_name() -> string\`

Return the entity name.

`)
    })


    ReadmeRefOptions({ target })


    // Features section
    const activeFeatures = featureDocs(model, target)
    if (activeFeatures.length > 0) {
      Content(`
---

## Features

| Feature | Version | Description |
| --- | --- | --- |
`)

      activeFeatures.map((f: any) => {
        Content(`| \`${f.name}\` | ${f.version} | ${f.titleCell} |
`)
      })

      const off = activeFeatures.filter((f: any) => !f.on)
      if (0 < off.length) {
        const auth = fact(model.main[KIT], 'auth')
        const options = optionLines(quickOptions(model, target, auth.refuses, auth.refuses && auth.secret,
          off.map((f: any): [string, any] => [`feature.${f.name}.active`, '1']),
          off.map((f: any) => f.name)), perlObject)
        Content(`

${activationNote(off)}

\`\`\`perl
my $client = ${model.const.Name}SDK->new(${perlObject(options, '')});
\`\`\`

`)
      }
      ReadmeRefFeatures({ target })
    }

  })
})




export {
  ReadmeRef
}
