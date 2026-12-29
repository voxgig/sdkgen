
const { inspect } = require('node:util')

const { ProjectNameError } = require('./ProjectNameError')

const { plainRecord } = require('./utility/PlainUtility')
const { getprop, setprop, getpath } = require('./utility/StructUtility')

const { Operation } = require('./Operation')
const { Response } = require('./Response')
const { Result } = require('./Result')
const { Spec } = require('./Spec')


// TODO: move to own file
class Context {

  id = 'C' + ('' + Math.random()).substring(2, 10)

  // An operation's maps, each made when first read: an entity's context,
  // made for every listed record, reads none of them.
  /** @type {Record<string, any> | undefined} */
  #out
  #data
  #reqdata
  #match
  #reqmatch
  #current

  // Set by makeError as it fires PreUnexpected, which fires once per operation.
  unexpectedFired = false


  /** @type {Record<string, any>} */
  ctrl = {}
  /** @type {Record<string, any>} */
  meta = {}

  client
  utility

  op
  point

  config
  entopts
  options

  // The option table make-options builds; read it through utility/OptionUtility.
  optable

  // The clean registry, which holds every registered credential in plain form.
  cleancfg

  opmap

  response
  result
  spec

  // The values of the point's binary fields, lifted out of reqdata.
  sources

  entity

  // A binary handle's transfer: the control's own record, counted in place.
  transfer

  // Shared persistent store.
  shared


  constructor(ctxmap, basectx) {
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


  /** @returns {Record<string, any>} */
  get out() { return this.#out ??= {} }
  set out(out) { this.#out = out }

  get data() { return this.#data ??= {} }
  set data(data) { this.#data = data }

  get reqdata() { return this.#reqdata ??= {} }
  set reqdata(reqdata) { this.#reqdata = reqdata }

  get match() { return this.#match ??= {} }
  set match(match) { this.#match = match }

  get reqmatch() { return this.#reqmatch ??= {} }
  set reqmatch(reqmatch) { this.#reqmatch = reqmatch }

  // Store for the current operation.
  get current() { return this.#current ??= new WeakMap() }
  set current(current) { this.#current = current }


  resolveOp(opname) {
    const entname = getprop(this.entity, 'name', '')
    const cacheKey = entname + ':' + opname
    let op = getprop(this.opmap, cacheKey)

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


  error(code, msg) {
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
    const clean = this.utility?.clean
    return 'function' === typeof clean ? clean(this, record) : record
  }

  toString() {
    return 'Context ' + this.utility?.struct.jsonify(this.toJSON())
  }

  [inspect.custom]() {
    return this.toString()
  }

}


module.exports = {
  Context,
}
