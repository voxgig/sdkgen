
import { ProjectNameEntityBase } from './ProjectNameEntityBase'

import { Point } from './Point'
import { Context } from './Context'
import { Control } from './Control'
import { Operation } from './Operation'
import { Response } from './Response'
import { Result } from './Result'
import { Spec } from './Spec'


// One entry of a point's `args.params`, as the model declares it.
interface ParamDef {
  name: string
  orig: string
  type: string
  kind: string
  reqd: boolean
  example?: unknown
}


// An option as the generated table holds it (Schema's OPTION): its slot, the
// path a caller sets it at, the generator's path where the model moved it, the
// earlier paths a caller is refused at, its flags, and for an option that is
// off, its default and whether it is retired.
interface OptionEntry {
  slot: number
  path: string
  home?: string
  was: string[]
  active: boolean
  required: boolean
  secret: boolean
  retired?: string
  default?: any
  feature?: string
  key?: string
}


type FeatureOptions = Record<string, any> | {
  active: boolean
}


interface Feature {
  version: string
  name: string
  active: boolean

  init: (ctx: Context, options: FeatureOptions) => void | Promise<any>

  PostConstruct: (ctx: Context) => void | Promise<any>
  PostConstructEntity: (ctx: Context) => void | Promise<any>
  SetData: (ctx: Context) => void | Promise<any>
  GetData: (ctx: Context) => void | Promise<any>
  GetMatch: (ctx: Context) => void | Promise<any>

  PrePoint: (ctx: Context) => void | Promise<any>
  PreSpec: (ctx: Context) => void | Promise<any>
  PreRequest: (ctx: Context) => void | Promise<any>
  PreResponse: (ctx: Context) => void | Promise<any>
  PreResult: (ctx: Context) => void | Promise<any>
  PreDone: (ctx: Context) => void | Promise<any>
  PreUnexpected: (ctx: Context) => void | Promise<any>
  SetMatch: (ctx: Context) => void | Promise<any>
}


export {
  Point,
  Context,
  Control,
  Operation,
  Response,
  Result,
  Spec,
  ProjectNameEntityBase,
}


export type {
  Feature,
  FeatureOptions,
  OptionEntry,
  ParamDef,
}
