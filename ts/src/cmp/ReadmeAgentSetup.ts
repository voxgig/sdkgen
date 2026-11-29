
import { Content } from 'jostraca'
import { cmp } from '../helpers/component'

import { KIT } from '../types'
import { fact } from '../helpers/facts'
import { isAuthActive } from '../utility'
import {
  installCommand, isPublished, originName, repoInfo,
} from '../helpers/packageMeta'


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
  return `\`\`\`text
${lines.join('\n')}
Write one test that builds the test client, which answers from an
in-memory mock with no network or credentials, calls one entity
operation and checks the result. Entity operations return the entity,
not plain data. Run the test until it passes.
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
  setupItems,
}
