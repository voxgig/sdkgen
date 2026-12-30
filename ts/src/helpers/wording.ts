/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import type { ExampleInput } from './exampleCall'
import type { PrimaryCall } from './opExample'
import type { DirectRoute } from './opShape'
import type { OptionPairs } from './optionkey'


type EntityExample = ExampleInput & {
  call: PrimaryCall
}


// Expressions of the language; `reach` leads to the error where the caught value is not one.
type ErrorMembers = {
  code: string
  status: string
  missing: string
  message: string
  reach?: string
}


type ErrorsWording = {
  entity?: (x: EntityExample) => string
  error?: (Name: string) => ErrorMembers
  direct?: string | ((route: DirectRoute, model: any) => string)
  // The client is built where its set needs a feature that is off, and an
  // unauthorized answer names the feature.
  feature?: boolean
}


type GraphqlExample = {
  Name: string
  text: string
  vars: Record<string, string>
  model: any
  target: any
}


// The raw GraphQL request: `signature` heads its REFERENCE entry, `row` is the README's.
type GraphqlWording = {
  method: string
  direct: string
  signature: (Name: string) => string
  types: [string, string, string]
  row: (Name: string) => [string, string]
  example: (x: GraphqlExample) => string
  // What a failure's `err` holds, where not the SDK's error.
  err?: string
}


type StateExample = ExampleInput & {
  eName: string
  eLower: string
  arg: string
  matchIdF: string | null
  idLit: string
  matchHeld: string | null
}


type ExplanationWording = {
  featureKind: string | ((model: any) => string)
  entityState?: (x: StateExample) => string
  direct?: string
}


type StationWording = {
  port?: boolean
  connect?: boolean
  registers?: boolean
  frontDoor?: boolean
  tagged?: boolean
  envSecret?: boolean
  file?: boolean
  vendored?: boolean
  peerInstall?: (lib: string) => string
  checkout?: string
  // null where the loader imports no module for the package.
  loader?: null | ((Name: string) => string)
  bootstrap?: (pkg: string) => string
  // The client's methods, where not `options()` and `prepare()`.
  options?: string
  prepare?: string
}


type IntroExample = {
  model: any
  Name: string
  entity: any
  op: string | null
  idF: string | null
  needs: OptionPairs
}


type IntroWording = {
  rank: number
  example: (x: IntroExample) => string
}


// What a target writes in the sections every target's documents share. A
// target supplies it as `WORDING` in `src/cmp/<target>/Wording_<target>.ts`;
// a section it leaves out reads as the neutral prose, and
// docs/reference/project-layout.md says what each part holds.
type Wording = {
  errors?: ErrorsWording
  graphql?: GraphqlWording
  explanation?: ExplanationWording
  station?: StationWording
  intro?: IntroWording
}


export type {
  EntityExample,
  ErrorMembers,
  ErrorsWording,
  GraphqlExample,
  GraphqlWording,
  StateExample,
  ExplanationWording,
  StationWording,
  IntroExample,
  IntroWording,
  Wording,
}
