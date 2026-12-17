
import { cmp, Content, seriesList } from '@voxgig/sdkgen'

import { kotlinPackage } from './utility_kotlin'
import { plainClassTypes } from './EntityTypes_kotlin'


// The types past the JVM's parameter limit, named where the model has any.
function plainClassNote(types: string[]): string {
  return 0 === types.length ? '' : '\n' + seriesList(types.map((name) => '`' + name + '`')) +
    (1 === types.length ? ' has' : ' have') + ' too many fields for a `data class`, whose copy method would take' +
    ' more parameters than a JVM method can, so ' + (1 === types.length ? 'it is' : 'each is') +
    ' a class with a constructor of no arguments and a mutable member per field.'
}


const ReadmeExplanation = cmp(function ReadmeExplanation(props: any) {
  const { target, ctx$: { model } } = props

  const pkg = kotlinPackage(model)

  Content(`### Data as maps

The Kotlin SDK uses a loose object model — \`MutableMap<String, Any?>\`
throughout — rather than a bespoke typed class per endpoint. This mirrors the
dynamic nature of the API and keeps the SDK flexible: no regeneration is
needed when the API schema changes.

Use \`Helpers.toMapAny(value)\` to safely coerce a value to a
\`MutableMap<String, Any?>\`. A \`${model.const.Name}Types.kt\` module of
reference \`data class\` types is also generated for editor documentation.${plainClassNote(plainClassTypes(model))}

### Project structure

\`\`\`
kotlin/
├── build.gradle.kts            -- Gradle build (compiles core/, utility/, feature/, entity/)
├── settings.gradle.kts         -- Gradle project settings
├── core/                       -- Main SDK client, config, entity base, error type
├── entity/                     -- Entity implementations
├── feature/                    -- Feature implementations
├── utility/                    -- Utility functions and the vendored struct library
└── test/                       -- JUnit test suites
\`\`\`

The main client class (\`${model.const.Name}SDK\`, package \`${pkg}.core\`)
exposes the entity accessors. Reference entity or utility types directly only
when needed.

`)

})


export {
  ReadmeExplanation
}
