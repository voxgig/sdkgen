/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import type { ExampleInput } from './exampleCall'
import type { PrimaryCall } from './opExample'
import type { DirectRoute } from './opShape'
import type { OptionPairs } from './optionkey'


type EntityExample = ExampleInput & {
  call: PrimaryCall
}


type ErrorsWording = {
  entity?: (x: EntityExample) => string
  direct: string | ((route: DirectRoute, model: any) => string)
  // The client is built where its set needs a feature that is off, and an
  // unauthorized answer names the feature.
  feature?: boolean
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
  explanation?: ExplanationWording
  station?: StationWording
  intro?: IntroWording
}


export type {
  EntityExample,
  ErrorsWording,
  StateExample,
  ExplanationWording,
  StationWording,
  IntroExample,
  IntroWording,
  Wording,
}
