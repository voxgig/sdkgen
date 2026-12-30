

import { Content } from 'jostraca'
import { cmp } from '../helpers/component'

import {
  KIT,
  getModelPath
} from '../types'

import { optionalComponent } from '../helpers/optional'
import { featureDocs, honoursActivationOrder } from './FeatureDocs'
import { PIPELINE_STAGES, pipelineLength } from './FeatureHook'

import { entityIdField, pickExampleEntity } from '../helpers/opShape'
import { dataArg, heldMatch, idLiteral, listMatchArg, matchArg } from '../helpers/opExample'
import { exampleVarName } from '../helpers/naming'
import { entityName } from '../helpers/exampleCall'
import { hasDirect } from './ReadmeAgentSetup'
import { graphqlApi } from './ReadmeGraphql'
import { targetLanguage, targetWording } from '../helpers/targetLanguage'
import type { ExplanationWording } from '../helpers/wording'


// A target that supplies none writes neutral prose and no code.
const NEUTRAL: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature implements hooks named
after the pipeline stages, and each hook receives the context.

`,
  direct: `The \`direct\` method gives full control over the HTTP request. Use it
for non-standard endpoints, bulk operations, or any path not modelled
as an entity. The \`prepare\` method is useful for debugging — it
shows exactly what \`direct\` would send.

`,
}


function explainFeatureClass(lang: string, point: string, spec: string, extra = ''): string {
  return `Features are the extension mechanism. A feature is a ${lang} class${extra}
with hook methods named after pipeline stages (e.g. \`${point}\`,
\`${spec}\`). Each method receives the context.

`
}

function explainState(op: string, fence: string, code: string, make: string): string {
  return `Entity instances are stateful. After a successful \`${op}\`, the entity
stores the returned data and match criteria internally.

\`\`\`${fence}
${code}
\`\`\`

Call \`${make}\` to create a fresh instance with the same configuration
but no stored state.

`
}

function explainDirect(direct: string, prepare: string): string {
  return `\`${direct}\` gives full control over the HTTP request. Use it for
non-standard endpoints, bulk operations, or any path not modelled as
an entity. \`${prepare}\` builds the request without sending it — useful
for debugging or custom transport.

`
}

const ReadmeExplanation = cmp(function ReadmeExplanation(props: any) {
  const { target, ctx$ } = props
  const { model } = ctx$

  const language = targetLanguage(ctx$, target)
  const lang = targetWording(ctx$, target).explanation ?? NEUTRAL

  // An entity with a real op, a read op where it has one. Where no entity
  // has an op, the entity-state section is left out.
  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  const { entity: ex, primaryOp } = pickExampleEntity(entity || {})
  const hasEntityExample = !!(ex && primaryOp && lang.entityState)

  let eName = 'Entity', eLower = 'entity', stateArg = '', matchIdF: string | null = null, idLit = ''
  let idF: string | null = null, matchHeld: string | null = null
  if (hasEntityExample) {
    eName = entityName(ex)
    eLower = exampleVarName(eName.toLowerCase(), language)
    idF = entityIdField(ex)
    const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp
    // Type-correct example id literal (numeric when the id param is integer-
    // typed), derived from the OP's param type so an id carried only in the
    // match compiles.
    idLit = idLiteral(ex, primaryOp as string, idF)
    // Language-correct call argument for the primary op: a match for
    // load/remove/list, a required-field body for create/update.
    if ('list' === primaryOp) {
      stateArg = listMatchArg(language, ex)
    } else if (isMatchOp) {
      stateArg = matchArg(language, ex, primaryOp as string, idF, idLit)
    } else {
      stateArg = dataArg(language, ex, primaryOp as string, idF)
    }
    // Only a match op that names a record by its id says what `.match()` returns.
    matchIdF = isMatchOp ? idF : null
    matchHeld = null == matchIdF ? null : heldMatch(language, ex, primaryOp as string, idF, idLit)
  }

  Content(`
## Advanced

> The sections above cover everyday use. The material below explains the
> SDK's internals — useful when extending it with custom features, but not
> needed for normal use.

### The operation pipeline

Every entity operation follows a ${pipelineLength()}-stage pipeline. Each stage fires a
feature hook before executing:

\`\`\`
${PIPELINE_STAGES.map((s) => s.hook).join(' → ')}
\`\`\`

${PIPELINE_STAGES.map((s) => '- **' + s.hook + '**: ' + s.purpose).join('\n')}

If any stage errors, the pipeline short-circuits and the error surfaces
to the caller — see [Error handling](#error-handling) for how that looks
in this language.

`)


  Content(`### Features and hooks

`)

  Content('string' === typeof lang.featureKind ? lang.featureKind : lang.featureKind(model))

  // This section describes a TARGET's features.
  const features = featureDocs(model, target)
  if (0 < features.length) {
    Content(`The SDK ships with built-in features:

`)
    for (const f of features) {
      Content(`- **${f.Name}Feature**: ${f.title || f.Name}
`)
    }

    Content(honoursActivationOrder(model, target.name) ? `
Features are initialized in order. Hooks fire in the order features
were added, so later features can override earlier ones.

` : `
Features are initialized in a fixed catalog order, whatever order they
were added in.

`)
  }


  const ReadmeExplanation_sdk =
    optionalComponent(ctx$, target, 'ReadmeExplanation')

  if (ReadmeExplanation_sdk) {
    ReadmeExplanation_sdk['ReadmeExplanation']({ target })
  }


  // Entity state — only when the SDK actually has an entity op to show.
  if (hasEntityExample && lang.entityState) {
    Content(`### Entity state

`)
    Content(lang.entityState({
      model, ent: ex, op: primaryOp as string, idF,
      eName, eLower, arg: stateArg, matchIdF, idLit, matchHeld,
    }))
  }


  const direct = hasDirect(model, target.name)
  if (direct && graphqlApi(model)) {
    Content(`### Documents of your own vs entity access

The entity interface writes the document of each operation, sends its
variables, and reads the records from the answer. Use it for the operations
each entity declares.

\`${targetWording(ctx$, target).graphql?.method ?? 'graphql'}\` sends any document. Use it for another selection of fields,
for several fields in one request, or for a field that no entity covers.

`)
    return
  }

  Content(`### ${direct ? 'Direct vs entity access' : 'Entity access'}

The entity interface handles URL construction, parameter placement,
and response parsing automatically. Use it for the operations each
entity declares.

`)

  Content(direct ? (lang.direct ?? NEUTRAL.direct as string) : `This SDK has no \`direct\` or \`prepare\` method: every call is an
entity operation, so a route that no entity declares is out of its
reach.

`)

})


export {
  ReadmeExplanation
}

export {
  explainFeatureClass,
  explainState,
  explainDirect,
}
