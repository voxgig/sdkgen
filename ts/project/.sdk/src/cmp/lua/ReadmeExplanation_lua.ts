
import { cmp, Content } from '@voxgig/sdkgen'

import { luaPackage } from './utility_lua'


const FOLDERS = [
  ['config.lua', 'Configuration'],
  ['schema.lua', 'Generated option + entity specs'],
  ['features.lua', 'Feature factory'],
  ['core/', 'Core types and context'],
  ['entity/', 'Entity implementations'],
  ['feature/', 'Feature implementations'],
  ['utility/', 'Utility functions and struct library'],
]


function structure(own: string): string {
  const lines = [
    ['├── ' + own + '.lua', 'Main SDK module'],
    ['├── ' + own + '/', 'The SDK\'s own modules'],
    ...FOLDERS.map(([path, desc], i) =>
      [(FOLDERS.length - 1 === i ? '│   └── ' : '│   ├── ') + path, desc]),
    ['└── test/', 'Test suites'],
  ]
  const width = Math.max(...lines.map(([path]) => path.length)) + 2
  return lines.map(([path, desc]) => path.padEnd(width) + '-- ' + desc).join('\n')
}


const ReadmeExplanation = cmp(function ReadmeExplanation(props: any) {
  const { target, ctx$: { model } } = props
  const own = luaPackage(model)

  Content(`### Data as tables

The Lua SDK uses plain Lua tables throughout rather than typed
objects. This mirrors the dynamic nature of the API and keeps the
SDK flexible: code that works with the tables needs no regeneration
when the API schema changes. The typed models in
\`${model.name}_types.lua\` follow the schema only when the SDK is
regenerated.

Use \`to_map()\` of \`${own}.core.helpers\` to safely validate that a
value is a table.

### Module structure

\`\`\`
lua/
${structure(own)}
\`\`\`

The main module (\`${own}\`) exports the SDK constructor and test
helper. Its other modules are named under it, as \`${own}.core.helpers\`
is, so a program can load more than one generated SDK beside modules of
its own. Import them directly only when needed.

`)

})


export {
  ReadmeExplanation
}
