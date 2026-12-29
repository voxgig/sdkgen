
import { inspect } from 'node:util'

import { ProjectNameSDK } from './ProjectNameSDK'
import { ProjectNameError } from './ProjectNameError'

import { Utility } from './utility/Utility'
import { plainRecord } from './utility/PlainUtility'
import { getprop, setprop, getpath } from './utility/StructUtility'

import { Operation } from './Operation'
import { Response } from './Response'
import { Result } from './Result'
import { Spec } from './Spec'


class Context {

  id = 'C' + ('' + Math.random()).substring(2, 10)

  // An operation's maps, each made when first read: an entity's context,
  // made for every listed record, reads none of them.
  #out: Record<string, any> | undefined
  #data: any
  #reqdata: any
  #match: any
  #reqmatch: any
  #current: WeakMap<String, any> | undefined

  // Set by makeError as it fires PreUnexpected, which fires once per operation.
  unexpectedFired = false


  ctrl: Record<string, any> = {}
  meta: Record<string, any> = {}

  client: ProjectNameSDK
  utility: Utility

  op: Operation
  point: any

  config: Record<string, any>
  entopts: Record<string, any>
  options: Record<string, any>

  // The option table make-options builds; read it through utility/OptionUtility.
  optable?: any[]

  // The clean registry, which holds every registered credential in plain form.
  cleancfg?: any

  opmap: Record<string, Operation>

  response?: Response
  result?: Result
  spec?: Spec

  // The values of the point's binary fields, lifted out of reqdata.
  sources?: Record<string, any>

  entity?: any

  // A binary handle's transfer: the control's own record, counted in place.
  transfer?: Record<string, any>

  // Shared persistent store.
  shared: WeakMap<String, any>


  constructor(ctxmap: Record<string, any>, basectx?: Context) {
    this.client = getprop(ctxmap, 'client', getprop(basectx, 'client'))
    this.utility = getprop(ctxmap, 'utility', getprop(basectx, 'utility'))

    // An operation gets its OWN control unless the caller passed one: a
    // paging cursor left on the client's control would otherwise be picked
    // up by the next, unrelated call. A context with no opname is not an
    // operation, so it still shares (an entity's, with the client's).
    const opname = getprop(ctxmap, 'opname')
    const basectrl = null == opname ? getprop(basectx, 'ctrl', this.ctrl) : this.ctrl
    this.ctrl = getprop(ctxmap, 'ctrl', basectrl)
    this.meta = getprop(ctxmap, 'meta', getprop(basectx, 'meta', this.meta))
    this.transfer = getprop(this.ctrl, 'transfer')

    this.config = getprop(ctxmap, 'config', getprop(basectx, 'config'))
    this.entopts = getprop(ctxmap, 'entopts', getprop(basectx, 'entopts'))
    this.options = getprop(ctxmap, 'options', getprop(basectx, 'options'))
    this.optable = getprop(ctxmap, 'optable', getprop(basectx, 'optable'))
    this.cleancfg = getprop(ctxmap, 'cleancfg', getprop(basectx, 'cleancfg'))

    this.entity = getprop(ctxmap, 'entity', getprop(basectx, 'entity'))
    this.shared = getprop(ctxmap, 'shared', getprop(basectx, 'shared'))
    this.opmap = getprop(ctxmap, 'opmap', getprop(basectx, 'opmap'))

    this.#data = getprop(ctxmap, 'data')
    this.#reqdata = plainRecord(getprop(ctxmap, 'reqdata'))
    this.#match = getprop(ctxmap, 'match')
    this.#reqmatch = plainRecord(getprop(ctxmap, 'reqmatch'))

    this.point = getprop(ctxmap, 'point', getprop(basectx, 'point'))
    this.spec = getprop(ctxmap, 'spec', getprop(basectx, 'spec'))
    this.result = getprop(ctxmap, 'result', getprop(basectx, 'result'))
    this.response = getprop(ctxmap, 'response', getprop(basectx, 'response'))

    this.op = this.resolveOp(opname)
  }


  get out(): Record<string, any> { return this.#out ??= {} }
  set out(out: Record<string, any>) { this.#out = out }

  get data(): any { return this.#data ??= {} }
  set data(data: any) { this.#data = data }

  get reqdata(): any { return this.#reqdata ??= {} }
  set reqdata(reqdata: any) { this.#reqdata = reqdata }

  get match(): any { return this.#match ??= {} }
  set match(match: any) { this.#match = match }

  get reqmatch(): any { return this.#reqmatch ??= {} }
  set reqmatch(reqmatch: any) { this.#reqmatch = reqmatch }

  get current(): WeakMap<String, any> { return this.#current ??= new WeakMap() }
  set current(current: WeakMap<String, any>) { this.#current = current }


  resolveOp(opname: string): Operation {
    const entname = getprop(this.entity, 'name', '')
    const cacheKey = entname + ':' + opname
    let op: Operation = getprop(this.opmap, cacheKey)

    if (null == op && null != opname) {
      const opcfg = getpath(this.config, ['entity', entname, 'op', opname])
      let input = 'match'

      if ('update' === opname || 'create' === opname || 'patch' === opname) {
        input = 'data'
      }

      op = new Operation({
        entity: entname,
        name: opname,
        input,
        points: getprop(opcfg, 'points', [])
      })

      setprop(this.opmap, cacheKey, op)
    }

    return op
  }


  error(code: string, msg: string) {
    return new ProjectNameError(code, msg, this)
  }


  // The serialised context leaves the pipeline (a logger, an error dump), so
  // it is cleaned; the live fields stay raw for the pipeline's own use.
  toJSON() {
    const record = {
      id: this.id,
      op: this.op,
      spec: this.spec,
      entity: this.entity,
      result: this.result,
      response: this.response,
      meta: this.meta,
    }
    const clean = (this as any).utility?.clean
    return 'function' === typeof clean ? clean(this, record) : record
  }

  toString() {
    return 'Context ' + (this as any).utility?.struct.jsonify(this.toJSON())
  }

  [inspect.custom]() {
    return this.toString()
  }

}


export {
  Context,
}
