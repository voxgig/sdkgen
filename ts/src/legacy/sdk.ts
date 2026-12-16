/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import type { LanguageCommands, LanguageSdk } from '../helpers/language'


// Targets whose operations return their result as a plain value: lean has no
// entity layer, so there is no instance to return.
const VALUE_RESULT_ORIGINS = ['lean']

// Targets whose client has no direct or prepare method: every lean call is an
// entity operation.
const DIRECTLESS_ORIGINS = ['lean']

const FIXED_ORDER_TARGETS = ['lean']

const RECIPE_TARGETS = ['ts', 'js']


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


// Build and test commands for a generated target directory. With `viaMake`
// the Makefile's recipes are the commands, and only the install step differs.
const LANG_CMD: Record<string, LanguageCommands> = {
  ts:  { install: 'npm install', viaMake: true },
  js:  { install: 'npm install', viaMake: true },
  go:  { viaMake: true },
  py:  { install: 'pip install -e .', viaMake: true },
  php: { install: 'composer install', viaMake: true },
  rb:  { install: 'bundle install', viaMake: true },
  lua: { install: 'luarocks make', viaMake: true },
  'go-cli': { build: 'go build ./...', note: 'A CLI surface, not an SDK client library.' },
  'go-mcp': { build: 'go build ./...', note: 'An MCP server surface for AI agents, not an SDK client library.' },
  'py-data': {
    install: 'make dev',
    viaMake: true,
    note: 'A pandas/notebook surface layered on the sibling Python SDK, not an SDK client library.',
  },
}


// The code-block tag of each bundled SDK target's documents.
const FENCES: Record<string, string> = {
  c: 'c', clojure: 'clojure', cpp: 'cpp', csharp: 'csharp', elixir: 'elixir', go: 'go',
  java: 'java', js: 'js', kotlin: 'kotlin', lua: 'lua', ocaml: 'ocaml', perl: 'perl',
  php: 'php', py: 'python', rb: 'ruby', rust: 'rust', scala: 'scala', swift: 'swift',
  ts: 'ts', zig: 'zig',
}


// The order the base model gave every project's documents.
const DOCS_ORDER = ['ts', 'py', 'php', 'go', 'rb', 'lua']


function legacyRank(name: string): number | undefined {
  const at = DOCS_ORDER.indexOf(name)
  return -1 === at ? undefined : 10 * (at + 1)
}


function own<T>(table: Record<string, T>, name: string): T | undefined {
  return Object.prototype.hasOwnProperty.call(table, name) ? table[name] : undefined
}


function legacySdk(name: string): LanguageSdk | undefined {
  const sdk: LanguageSdk = {
    ...(null == own(TEST_CLIENT, name) ? {} : { testClient: own(TEST_CLIENT, name) }),
    ...(DIRECTLESS_ORIGINS.includes(name) ? { direct: false } : {}),
    ...(VALUE_RESULT_ORIGINS.includes(name) ? { entity: false } : {}),
    ...(FIXED_ORDER_TARGETS.includes(name) ? { ordered: false } : {}),
    ...(RECIPE_TARGETS.includes(name) ? { recipes: true } : {}),
  }
  return 0 === Object.keys(sdk).length ? undefined : sdk
}


function legacyCommands(name: string): LanguageCommands | undefined {
  return own(LANG_CMD, name)
}


function legacyFence(name: string): string | undefined {
  return own(FENCES, name)
}


// A row copied from the reference target keeps its print call under any tag.
const REFERENCE_CODE = {
  fences: ['ts', 'js', 'typescript', 'javascript'],
  content: /\bconsole\.(log|error|warn|info|debug)\(/,
  cause: 'content:ts',
}


const GO_PLACEHOLDERS = { GOMODULE: 'Go module path' }

function legacyPlaceholders(name: string): Record<string, string> | undefined {
  return ['go', 'go-cli', 'go-mcp'].includes(name) ? GO_PLACEHOLDERS : undefined
}


export {
  FENCES,
  REFERENCE_CODE,
  legacySdk,
  legacyCommands,
  legacyFence,
  legacyPlaceholders,
  legacyRank,
}
