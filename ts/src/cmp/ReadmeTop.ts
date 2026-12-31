
import { ReadmeAgentSetup, hasDirect, titles } from './ReadmeAgentSetup'
import { OWN_DOCUMENT, documentExample, graphqlApi, pathLabel } from './ReadmeGraphql'
import { each, names, Content, File } from 'jostraca'
import { cmp } from '../helpers/component'

import {
  KIT,
  getModelPath
} from '../types'

import { quickCredential } from '../utility'
import { optionalComponent } from '../helpers/optional'
import { featureDocs, codeList } from './FeatureDocs'
import { PIPELINE_STAGES, pipelineLength } from './FeatureHook'
import type { FeatureDoc } from './FeatureDocs'

import {
  actionUses, entityPrimaryOp, entityIdField, entityPath, entityOps, introOps,
} from '../helpers/opShape'
import { mcpTools, MCP_WRITE_OPS } from '../helpers/mcpTools'
import { targetLanguage, targetWording } from '../helpers/targetLanguage'
import { definitionName, modelText } from '../helpers/text'
import { fact } from '../helpers/facts'
import { clientPairs, optionPath, serverVariableOption } from '../helpers/optionkey'
import type { OptionPairs } from '../helpers/optionkey'
import { documentOrder, externalName, surfaceOf } from '../helpers/surface'
import { copyMode, MERGE } from '../helpers/copymerge'
import { diagramAnchor } from '../helpers/diagram'
import type { DiagramCell, EntityDiagram } from '../helpers/diagram'

import {
  installCommand as pkgInstall,
  packageName,
  hasPackageName,
  registryState,
  vendorCommand,
  apiName,
  nonAffiliation,
  publisherInfo,
  docsSiteUrl,
  isDefaultPublisher,
  securityContact,
} from '../helpers/packageMeta'


const SDKGEN_REPO = 'https://github.com/voxgig/sdkgen'
const VOXGIG_SDK = 'https://voxgig.com/sdk/'


function installCommand(target: any, model: any): string {
  return pkgInstall(model, target.name)
}


function pickLeadTarget(sdkTargets: any[]): any | undefined {
  return sdkTargets[0]
}


// What the constructor needs, at the options' paths: the credential where the
// quick start shows one, each server variable the URL has no default for, and
// each option the model requires.
function clientNeeds(ctx$: any, target: any): OptionPairs {
  const { model } = ctx$
  const auth = fact(model.main[KIT], 'auth')
  const key = fact(model.main[KIT], 'quick').top.key
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const [first, second] = Object.values(auth.slot ?? {}) as string[]
  return clientPairs(model, target, targetLanguage(ctx$, target), [
    ...(key && null != first ? [[first, '...'] as [string, any]] : []),
    ...(key && auth.secret && null != second ? [[second, '...'] as [string, any]] : []),
    ...(0 === svars.length ? [] :
      [[serverVariableOption(model), svars.map((v: any) => [v.name, '...'])] as [string, any]]),
  ], [], (code) => ({ code }))
}


const ReadmeTopTitle = cmp(function ReadmeTopTitle(props: any) {
  const { model, tagline, apiSummary, websiteLine, metaSourceLine } = props.s

  Content(`# ${model.Name} SDK

${tagline}

`)
  if (apiSummary) {
    Content(`${apiSummary}

`)
  }
  if (websiteLine) {
    Content(`${websiteLine}

`)
  }
  Content(`${nonAffiliation(model)}

`)
  if (isDefaultPublisher(model)) {
    Content(`Learn more about Voxgig SDKs at [voxgig.com/sdk](${VOXGIG_SDK}).

`)
  }

  // THE GENERATED SITE, LINKED FROM THE TOP, because the repository was the
  // one place it could not be found from. `docs_url` further down is the
  // UPSTREAM API's documentation, not this, and a reader who lands on the
  // repo rather than arriving from a link had no route to the site at all.
  // Empty unless the project actually publishes one -- see docsSiteUrl.
  const siteUrl = docsSiteUrl(model)
  if (siteUrl) {
    Content(`Full documentation for this SDK: [${siteUrl}](${siteUrl})

`)
  }
  if (metaSourceLine) {
    Content(`${metaSourceLine}

`)
  }
})


const ReadmeTopEntityDiagram = cmp(function ReadmeTopEntityDiagram(props: any) {
  const { model, activeEntities } = props.s

  const diagram: EntityDiagram = fact(model.main[KIT], 'diagram')
  if ('none' === diagram.form) {
    return
  }

  const names = new Map<string, string>(activeEntities.map((e: any) => [e.name, e.Name]))
  const title = (name: string) => names.get(name) ?? name
  const id = (prefix: string, name: string) => prefix + name.replace(/\W/g, '_')
  const label = (kind: string) => kind.replace(/\W/g, '') || 'link'
  const node = (cell: DiagramCell) => 'entity' === cell.kind ? id('e_', cell.name) :
    'area' === cell.kind ? id('a_', cell.name) : 'm_rest'

  Content(`The semantic entities of the API are shown in this diagram:

`)

  // Mermaid reads a bare `end`, `class` or `graph` as a keyword: every node id is prefixed.
  const lines = ['flowchart LR']
  diagram.boxes.forEach((box) => lines.push(
    `  ${id('e_', box.name)}["${title(box.name)}${0 < box.more ? `<br/>+${box.more} more` : ''}"]`))
  diagram.areas.forEach((area) => lines.push(
    `  ${id('a_', area.name)}(["${area.title}<br/>${area.count} entities"])`))
  if (0 < diagram.rest) {
    lines.push(`  m_rest("${diagram.rest} more ${1 === diagram.rest ? 'entity' : 'entities'}")`)
  }
  diagram.links.forEach((link) => lines.push(
    `  ${id('e_', link.from)} -- ${label(link.kind)} --> ${id('e_', link.to)}`))
  diagram.rows.forEach((row) => lines.push('  ' + row.map(node).join(' ~~~ ')))

  // A relative link would load GitHub's diagram frame in place of the page.
  if ('' !== diagram.href) {
    diagram.boxes.forEach((box) => lines.push(
      `  click ${id('e_', box.name)} href "${diagram.href}#${diagramAnchor(box.name)}"`))
    const counted = [...diagram.areas.map((area) => id('a_', area.name)), ...(0 < diagram.rest ? ['m_rest'] : [])]
    counted.forEach((name) => lines.push(`  click ${name} href "${diagram.href}#entities"`))
  }

  Content(`\`\`\`mermaid
${lines.join('\n')}
\`\`\`

`)
})


const ReadmeTopSurfaceLine = cmp(function ReadmeTopSurfaceLine(props: any) {
  const { hasCli, hasMcp, sdkTargets, consumerTargets, external, langList, definition } = props.s

  if (sdkTargets.length > 1) {
    const surfaces = []
    surfaces.push(`${langList} SDKs`)
    if (hasCli) surfaces.push('a CLI with an interactive REPL')
    if (hasMcp) surfaces.push('an MCP server for AI agents')
    consumerTargets.forEach((t: any) => surfaces.push(`the ${fact(t, 'title')} package`))
    external.forEach((t: any) => surfaces.push('the ' + externalName(t)))
    const surfaceList = surfaces.length > 1
      ? surfaces.slice(0, -1).join(', ') + ', and ' + surfaces[surfaces.length - 1]
      : surfaces[0]
    Content(`> ${surfaceList} — all generated from one ${definition} by [@voxgig/sdkgen](${SDKGEN_REPO}).

`)
  }
})


const ReadmeTopFeatureLine = cmp(function ReadmeTopFeatureLine(props: any) {
  const { model } = props.s

  // FEATURES BELONG BESIDE THE TARGETS. What an SDK can do is as much a
  // reason to choose it as which language it is in, and a reader who has to
  // scroll past every language section to discover that retries, caching and
  // tracing are built in has already decided it is a thin HTTP wrapper.
  // Named here, in one line, with the detail left to each target's README.
  const features = featureDocs(model)
  if (0 < features.length) {
    const on = features.filter((f: FeatureDoc) => f.on).map((f: FeatureDoc) => f.name)
    const state = 0 === on.length ? `opt-in,
> inactive until switched on, and configured per client.` : `configured per client.
> ${codeList(on)} ${1 === on.length ? 'runs' : 'run'} by default${on.length < features.length ?
      '; the rest are opt-in, inactive until switched on' : ''}.`
    Content(`> **Features:** ${features.map((f: FeatureDoc) => '`' + f.name + '`').join(', ')} — ${state} See the Features
> section of any SDK README below for what each one does.

`)
  }
})


const ReadmeTopAbout = cmp(function ReadmeTopAbout(props: any) {
  const { text, productName, aboutMd } = props.s

  if (aboutMd) {
    Content(`## About ${productName}

${aboutMd}

`)
  } else if (text.desc.text) {
    Content(`${text.desc.text}

`)
  }
})


const ReadmeTopEntityModel = cmp(function ReadmeTopEntityModel(props: any) {
  const { model, activeEntities, sdkTargets } = props.s
  const { ctx$ } = props

  if (activeEntities.length > 0) {
    const entNames = activeEntities.map((e: any) => e.Name)
    const entCount = entNames.length
    const entList = entCount > 1
      ? entNames.slice(0, -1).join(', ') + ' and ' + entNames[entNames.length - 1]
      : entNames[0]
    const NAME_INLINE_MAX = 6
    const inlineNames = entCount <= NAME_INLINE_MAX
    const surface = inlineNames
      ? `a small set of **semantic entities** — ${entList} —`
      : `**${entCount} semantic entities**`
    const seeEntities = inlineNames
      ? ''
      : ' See the [Entities](#entities) table below for the full list.'
    const exEnt = model.main[KIT].entity[fact(model.main[KIT], 'quick').top.entity]
    const opList = introOps(model).map((o) => '`' + o + '`').join(', ')

    // In the language of the target whose rank is lowest among those that
    // write the example; with none, no example at all.
    const writer = sdkTargets
      .map((t: any) => ({
        target: t, intro: targetWording(ctx$, t).intro, fence: targetLanguage(ctx$, t).fence ?? '',
      }))
      .filter((w: any) => null != w.intro)
      .sort((a: any, b: any) => a.intro.rank - b.intro.rank)[0]
    const snippet = null == writer ? '' : writer.intro.example({
      model, Name: model.Name, entity: exEnt, op: entityPrimaryOp(exEnt),
      idF: entityIdField(exEnt), needs: clientNeeds(ctx$, writer.target),
    })
    const exBlock = '' === snippet ? '.' :
      `:\n\n\`\`\`${writer.fence}\n${snippet}\n\`\`\``

    const graphql = graphqlApi(model)
    Content(`## Entities, not endpoints

This SDK exposes the API as ${surface} that you
call directly, instead of ${graphql ? 'writing GraphQL documents' : 'assembling URL paths and query strings'}.${seeEntities} Entities are
**Capitalised** to mark them as the primary surface${'' === opList ? '' : `, each with the operations they
support (${opList})`}${exBlock}

Thinking in entities keeps the mental model small — for people and AI agents alike —
rather than reasoning about raw ${graphql ? 'queries and mutations' : 'HTTP routes and query parameters'}.

`)
  }
})


const ReadmeTopTesting = cmp(function ReadmeTopTesting(props: any) {
  const { ctx$, sdkTargets } = props.s

  if (sdkTargets.length > 0) {
    Content(`## Offline unit testing

Every SDK ships a built-in **test mode** that swaps the HTTP transport for
an in-memory mock, so your unit tests run fully offline — no server, no
network, and no credentials:

`)
    sdkTargets.forEach((tgt: any) => {
      const Test =
        optionalComponent(ctx$, tgt, 'ReadmeTopTest')
      if (Test) {
        Content(`### ${fact(tgt, 'title')}

`)
        Test['ReadmeTopTest']({ target: tgt })
        Content(`
`)
      }
    })
  }
})


const ReadmeTopPackages = cmp(function ReadmeTopPackages(props: any) {
  const { model, pkgTargets } = props.s

  // 3. Packages — real published package name + install command per
  // ecosystem. A package that is NOT yet live on its registry (the fleet
  // default: 'pending') must NOT advertise an install command that fails —
  // its Install cell links to the target README's install section instead,
  // as does one whose language gives no command.
  if (pkgTargets.length > 0) {
    Content(`## Packages

| Language | Package | Install |
| --- | --- | --- |
`)
    pkgTargets.forEach((tgt: any) => {
      const state = registryState(model, tgt.name)
      const readme = fact(tgt, 'docs').readme
      let cell: string
      if ('active' === state) {
        const cmd = installCommand(tgt, model)
        cell = cmd
          ? '`' + cmd + '`'
          : readme ? `see [${tgt.name}/README.md](${tgt.name}/README.md#install)` : `see \`${tgt.name}/\``
      } else if ('tag' === state) {
        const cmd = vendorCommand(model, tgt.name)
        cell = cmd
          ? '`' + cmd + '`'
          : 'build from source — ' + (readme ? `[${tgt.name}/README.md](${tgt.name}/README.md)` : `\`${tgt.name}/\``)
      } else {
        // The target README always gives a route that works without a
        // tag, which a repository may not have.
        cell = readme ? `publish pending — [install from source](${tgt.name}/README.md#install)` :
          `publish pending — install from source in \`${tgt.name}/\``
      }
      Content(`| ${fact(tgt, 'title')} | \`${packageName(model, tgt.name)}\` | ${cell} |
`)
    })
    Content(`
`)
  }
})


// What to set before the root README's quick starts, where anything must be.
function setBefore(model: any): string {
  const { text } = fact(model.main[KIT], 'quick').top.before
  return '' === text ? '' : text + '\n\n'
}


const ReadmeTopQuickstart = cmp(function ReadmeTopQuickstart(props: any) {
  const { model, ctx$, leadTarget } = props.s

  if (leadTarget) {
    Content(`## Quickstart

${setBefore(model)}### ${fact(leadTarget, 'title')}

`)
    const LeadQuick =
      optionalComponent(ctx$, leadTarget, 'ReadmeTopQuick')
    if (LeadQuick) {
      LeadQuick['ReadmeTopQuick']({ target: leadTarget })
    }
    const said = quickCredential(model, 'top')
    const linked = fact(leadTarget, 'docs').readme
    Content(`
${'' === said ? '' : said + '\n\n'}${!fact(model.main[KIT], 'quick').top.actions ? '' :
  'Each endpoint of this API is an action, which a call asks for by name.' + (linked ?
    `\n[REFERENCE.md](${leadTarget.name}/REFERENCE.md) lists them for each entity and shows a call.` : '') +
  '\n\n'}${linked ?
  `See the [${fact(leadTarget, 'title')} README](${leadTarget.name}/README.md) for the full guide.` : ''}

`)
  }
})


const ReadmeTopSurfaces = cmp(function ReadmeTopSurfaces(props: any) {
  const { hasCli, hasMcp, cliTargets, mcpTargets, sdkTargets, consumerTargets, external, langList } = props.s
  const paths = (targets: any[]) => targets.map((t: any) => `\`${t.name}/\``).join(' ')

  if (sdkTargets.length > 0 || hasCli || hasMcp || consumerTargets.length > 0 || external.length > 0) {
    Content(`## Surfaces

| Surface | Path |
| --- | --- |
`)
    if (sdkTargets.length > 0) {
      Content(`| **SDK** (${langList}) | ${paths(sdkTargets)} |
`)
    }
    if (hasCli) {
      Content(`| **CLI** | ${paths(cliTargets)} |
`)
    }
    if (hasMcp) {
      Content(`| **MCP server** | ${paths(mcpTargets)} |
`)
    }
    consumerTargets.forEach((t: any) => {
      Content(`| **${fact(t, 'title')}** | \`${t.name}/\` |
`)
    })
    external.forEach((t: any) => {
      Content(`| **${externalName(t)}** | generated into its own repository |
`)
    })
    Content(`
`)
  }
})


const ReadmeTopMcp = cmp(function ReadmeTopMcp(props: any) {
  const { model, hasMcp, mcpTargets } = props.s

  if (hasMcp) {
    const mcp = mcpTargets[0].name
    const mcpOps = mcpTools(model, mcp).map((tool) => tool.op)
    // The write tools the toggle would add, which the model may have none of.
    const writable = mcpTools(model, mcp, true).map((tool) => tool.op)
      .filter((op) => MCP_WRITE_OPS.includes(op))
    const toggle = `\`main: kit: target: '${mcp}': tool: write: true\``
    const phrase = (ops: string[]) => ops.length < 2 ? ops.join('') :
      ops.slice(0, -1).join(', ') + ' and ' + ops[ops.length - 1]
    // What the server reads and writes is what it registers, not the flag.
    const reads = mcpOps.some((op) => MCP_WRITE_OPS.includes(op)) ? '' : 0 === writable.length ?
      ' It only reads, as no entity has a create, update, patch or remove a plain call runs.' :
      ` It only reads: ${phrase(writable)} ${1 < writable.length ? 'become tools' : 'becomes a tool'} when the SDK's model sets
${toggle}.`
    Content(0 === mcpOps.length ? `## Use it from an AI agent (MCP)

The generated MCP server has no tools for this SDK: no entity has a list or
load a plain call runs${0 === writable.length ? ', or a create, update, patch or remove' :
        `, and ${phrase(writable)} ${1 < writable.length ? 'are' : 'is'} off until the SDK's model sets
${toggle}`}.

` : `## Use it from an AI agent (MCP)

The generated MCP server exposes this SDK's ${phrase(mcpOps)} operations as
[MCP](https://modelcontextprotocol.io) tools that Claude, Cursor or Cline
can call directly.${reads} Build and register it:

\`\`\`bash
cd ${mcp} && make build          # -> dist/<os>-<arch>/${model.name}-mcp
\`\`\`

Then add it to your agent's MCP config (Claude Desktop, Cursor, etc.):

\`\`\`json
{
  "mcpServers": {
    "${model.name}": {
      "command": "/abs/path/to/${model.name}-mcp"
    }
  }
}
\`\`\`

`)
  }
})


const ReadmeTopEntities = cmp(function ReadmeTopEntities(props: any) {
  const { model, activeEntities, sdkTargets } = props.s

  // Each box of the entity diagram leads to its entity's row.
  const diagram: EntityDiagram = fact(model.main[KIT], 'diagram')
  const anchor = (name: string) => 'none' !== diagram.form && '' !== diagram.href ?
    `<a id="${diagramAnchor(name)}"></a>` : ''

  if (activeEntities.length > 0) {
    Content(`## Entities

The API exposes ${activeEntities.length === 1 ? 'one entity' : activeEntities.length + ' entities'}:

| Entity | Description | ${pathLabel(model)} |
| --- | --- | --- |
`)

    activeEntities.map((ent: any) => {
      const opNames = entityOps(ent)
      const entdesc = fact(ent, 'desc').cell ||
        `The ${ent.Name} entity${opNames.length ? ' (' + opNames.join(', ') + ')' : ''}.`
      const path = entityPath(ent)
      Content(`| ${anchor(ent.name)}**${ent.Name}** | ${entdesc} | \`${path}\` |
`)
    })

    const opBold = introOps(model).map((o) => '**' + o + '**').join(', ')
    Content('' === opBold ? `
` : `
The operations available across these entities are ${opBold} — see each entity's
own list above for exactly which it supports.

`)

    if (activeEntities.some((ent: any) => 0 < actionUses(ent).length) &&
      sdkTargets.some((tgt: any) => fact(tgt, 'docs').readme)) {
      Content(`An entity can also have actions: endpoints that a call uses only when it asks for
them by name. Each language's \`REFERENCE.md\` lists them.

`)
    }
  }
})


const ReadmeTopOtherLanguages = cmp(function ReadmeTopOtherLanguages(props: any) {
  const { model, ctx$, sdkTargets, leadTarget } = props.s

  const otherTargets = sdkTargets.filter((t: any) => leadTarget && t.name !== leadTarget.name)
  if (otherTargets.length > 0) {
    Content(`## Quickstart in other languages

${setBefore(model)}`)
    otherTargets.forEach((tgt: any) => {
      const Quick =
        optionalComponent(ctx$, tgt, 'ReadmeTopQuick')
      if (Quick) {
        Content(`### ${fact(tgt, 'title')}

`)
        Quick['ReadmeTopQuick']({ target: tgt })
        Content(`
`)
      }
    })
  }
})


const ReadmeTopDirect = cmp(function ReadmeTopDirect(props: any) {
  const { ctx$, sdkTargets } = props.s
  const directless = sdkTargets.filter((t: any) => !hasDirect(ctx$.model, t.name))

  if (graphqlApi(ctx$.model)) {
    Content(`## Documents of your own

For what the entity model doesn't cover, send a GraphQL document of your own:

- **\`graphql(query, variables)\`** — send a query or a mutation, and get the
  server's whole answer.

See the [How-to guides](#how-to-guides) below.
${0 < directless.length ? `
The ${titles(directless)} SDK${1 === directless.length ? ' has' : 's have'} no such method: every call there is
an entity operation.
` : ''}
`)
    return
  }

  Content(`## Direct and prepare

For endpoints the entity model doesn't cover, use the low-level methods:

- **\`direct(fetchargs)\`** — build and send an HTTP request in one step.
- **\`prepare(fetchargs)\`** — build the request without sending it.

Both accept a map with \`path\`, \`method\`, \`params\`, \`query\`,
\`headers\`, and \`body\`. See the [How-to guides](#how-to-guides) below.
${0 < directless.length ? `
The ${titles(directless)} SDK${1 === directless.length ? ' has' : 's have'} neither: every call there is
an entity operation.
` : ''}
`)
})


const ReadmeTopHowtoGuides = cmp(function ReadmeTopHowtoGuides(props: any) {
  const { ctx$, sdkTargets } = props.s

  if (graphqlApi(ctx$.model)) {
    Content(`## How-to guides

### ${OWN_DOCUMENT}

For another selection of fields, or a field that no entity covers, use
\`graphql\`:

`)
    for (const tgt of sdkTargets) {
      const raw = targetWording(ctx$, tgt).graphql
      if (null != raw) {
        Content(`**${fact(tgt, 'title')}:**
${documentExample(ctx$.model, tgt, raw)}`)
      }
    }
    return
  }

  Content(`## How-to guides

### Make a direct API call

When the entity interface does not cover an endpoint, use \`direct\`:

`)

  sdkTargets.forEach((tgt: any) => {
    const Howto =
      optionalComponent(ctx$, tgt, 'ReadmeTopHowto')
    if (Howto) {
      Howto['ReadmeTopHowto']({ target: tgt })
    }
  })
})


const ReadmeTopAdvanced = cmp(function ReadmeTopAdvanced(props: any) {
  const { model, sdkTargets } = props.s

  Content(`## Advanced

> Everyday use only needs the sections above. This explains the internals
> behind every call — relevant when writing custom features.

Every entity operation runs the same ${pipelineLength()}-stage pipeline:

${PIPELINE_STAGES.map((s, i) => (i + 1) + '. **' + s.name + '** — ' + s.purpose).join('\n')}

A feature hook fires before each stage (e.g. \`${PIPELINE_STAGES[0].hook}\`, \`${PIPELINE_STAGES[1].hook}\`,
\`${PIPELINE_STAGES[2].hook}\`), so features can inspect or modify the pipeline without
forking the SDK.

`)

  // The features some SDK target documents.
  const documented = new Map<string, FeatureDoc>()
  for (const tgt of sdkTargets) {
    for (const f of featureDocs(model, tgt)) documented.set(f.name, f)
  }
  const features = [...documented.values()].sort((a: FeatureDoc, b: FeatureDoc) => a.name.localeCompare(b.name))
  if (0 < features.length) {
    Content(`### Features

| Feature | Purpose |
| --- | --- |
`)
    for (const f of features) {
      Content(`| **${f.Name}Feature** | ${f.titleCell || f.Name} |
`)
    }
    Content(`
`)
  }

  const extend = optionPath(model, 'extend')
  if (null != extend) {
    Content(`Pass custom features via the \`${extend}\` option at construction time.

`)
  }
})


const ReadmeTopCustomizing = cmp(function ReadmeTopCustomizing(props: any) {
  const { model, sdkTargets, docTargets, definition } = props.s

  // 11c. Customization: model-driven declarations, in-repo templates and
  // components, regeneration that overwrites, customising in `.sdk`, and a
  // map of which paths are the project's to edit. Every SDK repo carries
  // its own generator, so this belongs in every README. A repository that
  // regenerates `.sdk` in full says so, since its copies do not merge.
  const mapTarget = sdkTargets[0] || docTargets[0]
  const targetDir = mapTarget ? `\`<target>/\`, such as \`${mapTarget.name}/\`` : `\`<target>/\``
  const merging = MERGE === copyMode(model.main?.[KIT]?.copies)
  const mergeNote = merging ?
    `An add merges toolchain updates into the
  edited copies, and \`voxgig-sdkgen doctor\` reports any drift from what a
  resync would write.` :
    `This repository regenerates \`.sdk\` in full
  (\`main: kit: copies: 'overwrite'\`): set it to \`'merge'\` before
  customising, so that an add merges toolchain updates into the edited
  copies.`
  const copiesRow = merging ?
    `Yes. They are this project's copies, and \`target add\` merges toolchain updates into your edits.` :
    `Only after setting \`copies\` to \`'merge'\`. This repository regenerates them in full.`
  Content(`## Customizing this SDK

This repository contains its own generator (\`.sdk/\`), so the SDK is
customizable without forking any upstream tool:

- **The model** (\`.sdk/model/\`) is what generation reads: the API's
  entities and operations, the targets, the features, and this project's
  own settings. It is written in [aontu](https://aontu.dev), a JSON-based
  specification language designed for building ontologies: easy to edit
  by hand, and files unify rather than override, so small declarations
  compose into one model. Regeneration re-reads it every time.
- **Templates** (\`.sdk/tm/\`) and **components** (\`.sdk/src/cmp/\`) are
  the two layers of generation, copied into this repo: templates are the
  literal per-language source, components generate the API-shaped parts.
- **Regeneration overwrites.** Each run rewrites every generated file from
  the model, the templates and the components, so an edit made to
  generated output is lost. Say what this project needs in its own model
  (\`.sdk/model/project.aontu\`), or extend a target with a component of its
  own in \`.sdk/src/cmp/<target>/\`, registered with \`registerComponent\`,
  which \`voxgig-sdkgen doctor\` reports as an addition rather than drift.
- **Customise in \`.sdk\`.** Edit the templates and components first. When
  they cannot express a change, write a feature of this project's own, or
  an entire custom target, in \`.sdk/model/\`, \`.sdk/tm/\` and
  \`.sdk/src/cmp/\`, and add it by name (\`voxgig-sdkgen feature add\`,
  \`voxgig-sdkgen target add\`). ${mergeNote}

### Project map

| Path | What it holds | Edit it? |
| --- | --- | --- |
| \`.sdk/model/project.aontu\` | This project's own decisions: package names, versions, features and per-target settings | Yes. The scaffold writes it once and never again. |
| \`.sdk/model/text.aontu\` | The README wording, in \`main.kit.text\`: the tagline, the summary and the entity descriptions | Yes. The scaffold writes it once and never again. |
| \`.sdk/model/guide/guide.aontu\` | How the spec's paths map onto entities and operations | Yes. The scaffold writes it once and never again. |
| \`.sdk/model/\`, the rest | The API model built from the spec, and the target and feature definitions | Not by hand. Generation, \`target add\` and a new scaffold run rewrite it, apart from a feature or target this project defines itself. |
| \`.sdk/def/\` | The ${definition} | Replace it when the API changes. Generation rebuilds the model from it. |
| \`.sdk/src/cmp/<target>/\`, \`.sdk/tm/<target>/\` | The components and templates that generate each target | ${copiesRow} |
| \`.sdk/test/\` | The shared test cases the generated tests run | No. |
| ${targetDir} | One generated SDK per target, with its own tests | No. Generation overwrites it. |
| \`README.md\`, \`LICENSE\`, \`Makefile\` and the other root files | The repository's generated files | No. Generation overwrites them. |

### Common commands

Run these from \`.sdk/\`:

\`\`\`bash
npm run generate               # regenerate every target from the model
npm run add-target <target>    # add a target, or resync one after an sdkgen update
npm run add-feature <feature>  # add a feature to every target
npx voxgig-sdkgen doctor       # report where .sdk/ differs from what a resync writes
\`\`\`

In an SDK directory, \`make test\` runs that SDK's tests.

How-to: [customize and propagate templates](https://github.com/voxgig/sdkgen/blob/main/docs/how-to/customize-and-propagate-templates.md).
The full story: [voxgig.com/sdk/custom](https://voxgig.com/sdk/custom).

`)
})


const ReadmeTopPerLanguage = cmp(function ReadmeTopPerLanguage(props: any) {
  const { docTargets } = props.s

  if (docTargets.length > 0) {
    Content(`## Per-language documentation

`)
    docTargets.filter((tgt: any) => fact(tgt, 'docs').readme).forEach((tgt: any) => {
      Content(`- [${fact(tgt, 'title')}](${tgt.name}/README.md)
`)
    })
    Content(`
`)
  }
})


const ReadmeTopUpstream = cmp(function ReadmeTopUpstream(props: any) {
  const { text, definition, definitionFull, model } = props.s
  const upstream = text.upstream
  const docs = text.docs_url
  Content(`## Upstream API

This SDK is generated from the upstream ${definitionFull}.${publisherInfo(model).official ? '' : ` It is an
unofficial client and is not affiliated with the API provider.`}

The ${definition}(s) this SDK was generated from are kept in the
[\`.sdk/def/\`](.sdk/def/) folder.

`)
  if (upstream.raw) {
    // A server URL is where a client sends its routes, not a page: many APIs
    // answer 404 at it, and a templated one (`https://{instance}.example.com`)
    // is not even an address. So it is shown as code, and only a contact URL
    // or a home page is linked.
    const server = upstream.raw === String(modelText(model).servers?.[0]?.url ?? '')
    Content(server || /[{}]/.test(upstream.raw)
      ? `- Upstream API: ${upstream.code}
`
      : `- Upstream API: [${upstream.inline}](${upstream.link})
`)
  }
  if (docs.raw && docs.raw !== upstream.raw) {
    Content(`- Documentation: [${docs.inline}](${docs.link})
`)
  }
  Content(`
`)
})


const ReadmeTopSecurity = cmp(function ReadmeTopSecurity(props: any) {
  const { model } = props.s

  Content(`## Security

Please report security issues ${securityContact(model)}. See [SECURITY.md](SECURITY.md).
Do not open public issues for suspected vulnerabilities.

`)
})


const ReadmeTopFooter = cmp(function ReadmeTopFooter(props: any) {
  const { productName, definition } = props.s

  Content(`---

Generated from the ${productName} ${definition} by [@voxgig/sdkgen](${SDKGEN_REPO}).
`)
})


const ReadmeTop = cmp(function ReadmeTop(props: any) {
  const { ctx$ } = props
  const { model } = ctx$

  if (model.name && !model.Name) names(model, model.name)

  const info = modelText(model)
  const def = (model.main && model.main.def) || {}

  const text = fact(model.main[KIT], 'text')

  const productName = fact(model.main[KIT], 'apiName').inline

  const kind = fact(model.main[KIT], 'definitionKind')
  const definition = definitionName(kind)
  const definitionFull = definitionName(kind, true)

  const tagline = text.tagline.inline
    || `${productName} client, generated from the ${definition}.`

  const aboutMd = text.about_md.text

  const apiSummary = text.summary.inline
  const websiteLine = text.website.raw
    ? `Learn more about ${productName} at [${text.website.label}](${text.website.link}).`
    : ''

  // Attribution for API metadata sourced from a third-party catalogue (e.g.
  // freepublicapis.com). Rendered only when the model carries an
  // `info.meta_source` URL, so first-party SDKs never show it. The link points
  // back to the catalogue that kindly supplied the metadata.
  const metaSourceLine = text.meta_source.raw
    ? `Metadata kindly supplied by [${text.meta_source.label}](${text.meta_source.link}).`
    : ''

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const target = getModelPath(model, `main.${KIT}.target`)
  const feature = getModelPath(model, `main.${KIT}.feature`)

  each(entity, (ent: any) => { if (!ent.Name) names(ent, ent.name) })
  each(feature, (feat: any) => { if (!feat.Name) names(feat, feat.name) })

  const activeEntities = each(entity).filter((e: any) => e.active !== false)
  const activeTargets = fact(model.main[KIT], 'active').map((name: string) => target[name])

  const cliTargets = activeTargets.filter((t: any) => 'cli' === surfaceOf(t))
  const mcpTargets = activeTargets.filter((t: any) => 'mcp' === surfaceOf(t))
  const hasCli = 0 < cliTargets.length
  const hasMcp = 0 < mcpTargets.length


  const ordered = documentOrder(model, activeTargets)

  const isCliOrMcp = (t: any) => ['cli', 'mcp'].includes(surfaceOf(t))

  const sdkTargets = ordered.filter((t: any) => 'sdk' === surfaceOf(t))

  // The CLI and the MCP server have surfaces of their own below.
  const consumerTargets = ordered.filter((t: any) => 'sdk' !== surfaceOf(t) && !isCliOrMcp(t))

  const docTargets = ordered.filter((t: any) => !isCliOrMcp(t))

  const pkgTargets = ordered.filter((t: any) => hasPackageName(model, t.name))

  const external = fact(model.main[KIT], 'external')

  const langList = sdkTargets.map((t: any) => fact(t, 'title')).join(', ')
  const leadTarget = pickLeadTarget(sdkTargets)

  const s = {
    model,
    ctx$,
    info,
    def,
    text,
    productName,
    definition,
    definitionFull,
    tagline,
    aboutMd,
    apiSummary,
    websiteLine,
    metaSourceLine,
    activeEntities,
    hasCli,
    hasMcp,
    cliTargets,
    mcpTargets,
    sdkTargets,
    consumerTargets,
    docTargets,
    pkgTargets,
    external,
    langList,
    leadTarget,
  }

  File({ name: 'README.md' }, () => {
    ReadmeTopTitle({ s })
    ReadmeTopEntityDiagram({ s })
    ReadmeTopSurfaceLine({ s })
    ReadmeTopFeatureLine({ s })
    ReadmeTopAbout({ s })
    ReadmeTopEntityModel({ s })
    ReadmeTopTesting({ s })
    ReadmeTopPackages({ s })
    ReadmeTopQuickstart({ s })
    ReadmeAgentSetup({ targets: s.sdkTargets })
    ReadmeTopSurfaces({ s })
    ReadmeTopMcp({ s })
    ReadmeTopEntities({ s })
    ReadmeTopOtherLanguages({ s })
    ReadmeTopDirect({ s })
    ReadmeTopHowtoGuides({ s })
    ReadmeTopAdvanced({ s })
    ReadmeTopCustomizing({ s })
    ReadmeTopPerLanguage({ s })
    ReadmeTopUpstream({ s })
    ReadmeTopSecurity({ s })
    ReadmeTopFooter({ s })
  })
})


export {
  ReadmeTop,
  ReadmeTopDirect,
}
