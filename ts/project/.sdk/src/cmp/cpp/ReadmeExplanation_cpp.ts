
import { cmp, Content } from '@voxgig/sdkgen'

import { ownNamespace } from './utility_cpp'


const ReadmeExplanation = cmp(function ReadmeExplanation(props: any) {
  const { target, ctx$: { model } } = props

  Content(`### Data as \`Value\`

The C++ SDK uses a single dynamic \`sdk::Value\` type (a JSON-like variant
over string / number / bool / list / map) throughout rather than generated
typed structs. This mirrors the dynamic nature of the API and keeps the
SDK flexible: code that works with \`sdk::Value\` needs no regeneration
when the API schema changes. The typed models in
\`${model.const.Name.toLowerCase()}_types.hpp\` follow the schema only when the
SDK is regenerated.

Build maps with \`sdk::vmap({{"key", sdk::Value("v")}})\` and lists with
\`sdk::vlist({...})\`; read fields back with \`sdk::getp(value, "key")\`. Use
\`sdk::to_map()\` to safely coerce a value that should be a map, and
\`sdk::Struct::jsonify(value)\` to render it as JSON.

### Directory structure

\`\`\`
${target.name}/
├── core/                        -- Runtime type graph, config, generated client
├── entity/                      -- Per-entity client headers
├── feature/                     -- Feature implementations
├── utility/                     -- Operation pipeline, a source per utility, + vendored struct
├── test/                        -- Test suites
├── Makefile                     -- Builds libsdk.a and runs the tests (C++17)
└── VERSION                      -- SDK version
\`\`\`

Include the umbrella header \`core/sdk.hpp\` to pull in the whole SDK: the
runtime types, the pipeline utilities, the vendored struct, the generated
config, the per-entity clients and the generated \`${model.const.Name}SDK\`
client class, and link \`libsdk.a\`, which holds the pipeline utilities' code
and the generated config's JSON.
Everything lives in the \`sdk\` namespace. Within it, and within those of the
libraries the SDK carries, the names are in an inline namespace of the SDK's
own, \`${ownNamespace(model)}\`, so one program can hold more than one
generated SDK. A file that includes two of them says which one's name it means
where both have it: \`sdk::${ownNamespace(model)}::Value\`.

`)

})


export {
  ReadmeExplanation
}
