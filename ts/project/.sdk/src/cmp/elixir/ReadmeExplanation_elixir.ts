
import { cmp, Content, featureDocs } from '@voxgig/sdkgen'

import { elixirApp } from './app_elixir'


const ReadmeExplanation = cmp(function ReadmeExplanation(props: any) {
  const { target, ctx$: { model } } = props

  const app = elixirApp(model, target)
  const carried = featureDocs(model, target).map((f: any) => f.name)
  const recorders = ['audit', 'debug', 'telemetry', 'cost'].filter((n) => carried.includes(n))
  const counted = ['audit', 'debug', 'telemetry', 'cost', 'netsim'].filter((n) => carried.includes(n))
  const bounded = ['audit', 'debug', 'telemetry', 'retry', 'netsim'].filter((n) => carried.includes(n))
  const code = (n: string) => '`' + n + '`'
  const listed = (ns: string[]) => ns.length < 2 ? ns.map(code).join('')
    : ns.slice(0, -1).map(code).join(', ') + ' and ' + code(ns[ns.length - 1])
  const kept = [
    'An entity reused across calls keeps each call\'s old match and data.',
    ...(0 < counted.length ? ['The record-keeping ' + (1 < counted.length ? 'features ' : 'feature ') +
      listed(counted) + (1 < counted.length ? ' add' : ' adds') + ' one or two rows on every call.'] : []),
    ...(carried.includes('retry') ? ['The `retry` feature adds one row on every retry.'] : []),
    ...(0 < bounded.length ? ['The `max` option of ' + listed(bounded) +
      ' bounds the buffer, not the heap, since an evicted entry stays.'] : []),
  ].join(' ')
  const handedTo = [
    'the fetch definition `system.fetch` receives',
    'the arguments of a function in the `utility` option',
    'the context a feature\'s hooks receive',
    ...(carried.includes('log') ? ['the record the `log` logger receives'] : []),
    ...(carried.includes('metrics') ? ['the counters the `metrics` sink receives'] : []),
  ]
  const handed = handedTo.slice(0, -1).join(', ') + ' and ' + handedTo[handedTo.length - 1]
  const sunk = 0 < recorders.length ? ' What ' + listed(recorders) + ' hand' +
    (1 < recorders.length ? '' : 's') + ' a sink is also in ' +
    (1 < recorders.length ? 'their' : 'its') + ' records, so it outlives the call.' : ''

  Content(`### Data as struct value nodes

The Elixir SDK models every runtime object — clients, contexts, results and
record data — as reference-stable struct value nodes from the vendored
\`Voxgig.Struct\` library rather than as compile-time structs. This mirrors
the dynamic nature of the API and lets a feature hook mutate a shared node
that every later pipeline stage observes — the immutable-Elixir way to honour
the shared-mutable hook contract.

A call takes native Elixir maps and keyword lists too, and
\`${model.Name}.Helpers.deep/1\` builds a node from one. Read fields off a record,
which an entity's \`data_get/1\` returns, with \`Voxgig.Struct.getprop/2\`.

### Memory: struct scopes

Struct nodes are rows in an ETS table, and nothing collects them. Every
operation, \`direct/2\`, \`prepare/2\` and an entity's \`stream\` therefore runs in a
struct scope (\`Voxgig.Struct.scope/1\`): when the call returns, the rows it
made are freed, except those its result reaches and those it wrote into a
node that outlives the call, such as the client, an entity or a feature's
records.

The rows a result reaches stay while the program runs. A long-running
program wraps each unit of work in \`Voxgig.Struct.scope/1\` and returns plain
Elixir data from it, such as a string, a number or the text of
\`Voxgig.Struct.jsonify/1\`; the scope then frees every row the work made.

- Build a client inside a scope only when that scope returns the client, or
  build it outside every scope. A client a scope does not return is freed
  with the scope.
- Pass a node through \`Voxgig.Struct.keep/1\` before you put it anywhere
  outside the heap: the process dictionary, an Agent, \`:persistent_term\`,
  or a message to a process that outlives the scope. \`keep/1\` makes the
  node and everything it reaches permanent.
- What the SDK hands a callback you supply is freed when the call ends:
  ${handed}. A node stored outside the heap without \`keep/1\` is gone
  by the time you read it, and the read raises \`ArgumentError\` with
  "3rd argument: not a list" from \`Voxgig.Struct.getprop/2\`. Keep the
  node, or copy out plain data, such as the text of
  \`Voxgig.Struct.jsonify/1\`.${sunk}
- A value replaced in a node that outlives the call stays in the heap,
  because a caller may still hold it. ${kept} Where what a client keeps need
  not outlive the work, build the client inside the scope that does the work,
  and both are freed together.

### Module structure

\`\`\`
elixir/
├── lib/
│   ├── ${app}.ex                 -- Main SDK module (entity factories)
│   ├── config.ex                 -- Resolved configuration
│   ├── schema.ex                 -- Generated option + entity specs
│   ├── features.ex               -- Feature factory
│   ├── pipeline.ex               -- Operation pipeline
│   └── ${app}/
│       ├── context.ex            -- Operation context
│       ├── entity_base.ex        -- Shared entity behaviour
│       ├── error.ex              -- SDK error type
│       ├── feature.ex            -- Feature implementations
│       ├── helpers.ex            -- Value helpers (deep/1, ...)
│       ├── json.ex               -- JSON encode/decode
│       └── utility.ex            -- Utility functions
│   └── entity/                   -- Per-entity modules
├── mix.exs                       -- Package manifest
└── test/                         -- ExUnit suites
\`\`\`

The main module \`${model.Name}\` exposes the SDK constructors and one entity
factory function per entity. Call an operation on the matching
\`${model.Name}.Entity.<Name>\` module.

`)

})


export {
  ReadmeExplanation
}
