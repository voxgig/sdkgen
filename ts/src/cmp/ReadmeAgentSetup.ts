
import { Content, each } from 'jostraca'
import { cmp } from '../helpers/component'

import { KIT, getModelPath } from '../types'
import { fact } from '../helpers/facts'
import { isAuthActive } from '../utility'
import {
  installCommand, isPublished, originName, repoInfo,
} from '../helpers/packageMeta'
import { entityOps } from '../helpers/opShape'
import { seriesList, wrapText } from '../helpers/text'


// Targets whose operations return their result as a plain value: lean has no
// entity layer, so there is no instance to return.
const VALUE_RESULT_ORIGINS = ['lean']

// Targets whose client has no direct or prepare method: every lean call is an
// entity operation.
const DIRECTLESS_ORIGINS = ['lean']


// Each target's test-mode constructor, as its README's test mode section writes it.
const TEST_CLIENT: Record<string, (Name: string) => string> = {
  ts: (N) => N + 'SDK.test()',
  js: (N) => N + 'SDK.test()',
  py: (N) => N + 'SDK.test()',
  rb: (N) => N + 'SDK.test',
  php: (N) => N + 'SDK::test()',
  perl: (N) => N + 'SDK->test()',
  lua: () => 'sdk.test()',
  go: () => 'sdk.Test()',
  java: (N) => N + 'SDK.testSDK(null, null)',
  kotlin: (N) => N + 'SDK.testSDK(null, null)',
  scala: (N) => N + 'SDK.testSDK(null, null)',
  swift: (N) => N + 'SDK.testSDK(nil, nil)',
  csharp: (N) => N + 'SDK.TestSDK(null, null)',
  rust: () => 'test_sdk(Value::Noval, Value::Noval)',
  c: () => 'test_sdk(NULL, NULL)',
  cpp: (N) => N + 'SDK::testSDK()',
  zig: () => 'sdk.test_sdk(h.vnull(), h.vnull())',
  elixir: (N) => N + '.test()',
  clojure: () => '(api/test-sdk nil nil)',
  ocaml: () => 'Sdk_client.test ()',
}


// A target installs by its command, or from the release tag when none installs it.
function installCommandOf(model: any, name: string): string {
  const cmd = installCommand(model, name)
  return '' !== cmd && (isPublished(model, name) || 'go' === originName(model, name)) ? cmd : ''
}


function installStep(model: any, name: string, tags: string): string {
  const cmd = installCommandOf(model, name)
  return '' !== cmd ? 'install it with `' + cmd + '`' : 'install it from the release tag' + tags
}


function testClient(model: any, name: string): string {
  const client = TEST_CLIENT[originName(model, name)]
  return null == client ? 'its test-mode constructor, as its README shows'
    : '`' + client(model.const.Name) + '`'
}


function cap(s: string): string {
  return s.charAt(0).toUpperCase() + s.slice(1)
}


function returnsEntity(model: any, name: string): boolean {
  return !VALUE_RESULT_ORIGINS.includes(originName(model, name))
}


function hasDirect(model: any, name: string): boolean {
  return !DIRECTLESS_ORIGINS.includes(originName(model, name))
}


// Whether an active entity carries an operation a test can call.
function hasEntityOp(model: any): boolean {
  const entity = getModelPath(model, `main.${KIT}.entity`) || {}
  return each(entity).some((e: any) => e && e.active !== false && 0 < entityOps(e).length)
}


function titles(targets: any[]): string {
  return seriesList(targets.map((t: any) => String(fact(t, 'title'))))
}


// What an entity operation returns, in the targets named.
function resultSentence(model: any, targets: any[]): string {
  const values = targets.filter((t: any) => !returnsEntity(model, t.name))
  return 0 === values.length ? 'Entity operations return the entity, not plain data.'
    : values.length === targets.length
      ? 'Entity operations return their result as a plain value, not an entity instance.'
      : 'Entity operations return the entity, not plain data, except in ' +
        seriesList(values.map((t: any) => String(fact(t, 'title')))) +
        ', where they return the result as a plain value.'
}


// Per target: its title, install step and test client, as the prompt and the skill state them.
function setupItems(model: any, targets: any[], tags: string): { title: string, install: string, client: string }[] {
  return targets.map((t: any) => ({
    title: fact(t, 'title'),
    install: installStep(model, t.name, tags),
    client: testClient(model, t.name),
  }))
}


// A prompt a reader pastes into a coding agent, to set the SDK up in their own project.
function agentPrompt(model: any, targets: any[]): string {
  const api = fact(model.main[KIT], 'apiName').inline
  const one = 1 === targets.length
  const tagsUrl = repoInfo(model).tagsUrl
  const tagged = targets.filter((t: any) => '' === installCommandOf(model, t.name))
  const lines = one
    ? [`Add the ${api} SDK for ${fact(targets[0], 'title')} to this project.`,
      cap(installStep(model, targets[0].name, ' at ' + tagsUrl)) +
        `. Its test client is ${testClient(model, targets[0].name)}.`]
    : [`Add the ${api} SDK to this project, in the project's own language:`,
      ...targets.map((t: any) => `- ${fact(t, 'title')}: ${installStep(model, t.name, '')}; ` +
        `the test client is ${testClient(model, t.name)}.`),
      ...(0 < tagged.length ? [`The release tags are at ${tagsUrl}.`] : [])]
  const live = isAuthActive(model)
    ? 'Then show me how to build the live client with my API key.'
    : 'Then show me how to build the live client.'
  const first = 'Write one test that builds the test client, which answers from an ' +
    'in-memory mock with no network or credentials, '
  const directless = targets.filter((t: any) => !hasDirect(model, t.name))
  const test = hasEntityOp(model)
    ? first + 'calls one entity operation and checks the result. ' +
      resultSentence(model, targets) + ' Run the test until it passes.'
    : directless.length === targets.length
      ? first + 'and checks that it is constructed: with no entity operation and no direct ' +
        'method, the SDK has no route to call. Run the test until it passes.'
      : first + "calls one route through the client's direct method and checks the result. " +
        (0 < directless.length ? 'In ' + titles(directless) + ', which ' +
          (1 === directless.length ? 'has' : 'have') + ' no direct method, ' +
          'the test checks only that the client is constructed. ' : '') +
        'Run the test until it passes.'
  return `\`\`\`text
${lines.join('\n')}
${wrapText(test)}
${live}
\`\`\`
`
}


const ReadmeAgentSetup = cmp(function ReadmeAgentSetup(props: any) {
  const { targets } = props
  const { model } = props.ctx$
  if (0 === targets.length) return

  Content(`
## Set up with a coding agent

To add this SDK to a project with a coding agent, paste this prompt into
the agent in that project:

${agentPrompt(model, targets)}
`)
})


export {
  ReadmeAgentSetup,
  agentPrompt,
  hasDirect,
  hasEntityOp,
  returnsEntity,
  setupItems,
  titles,
}
