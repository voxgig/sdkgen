
const { ProjectNameEntityBase } = require('./ProjectNameEntityBase')

const { Point } = require('./Point')
const { Context } = require('./Context')
const { Control } = require('./Control')
const { Operation } = require('./Operation')
const { Response } = require('./Response')
const { Result } = require('./Result')
const { Spec } = require('./Spec')


/**
 * One entry of a point's `args.params`, as the model declares it.
 * @typedef {object} ParamDef
 * @property {string} name
 * @property {string} orig
 * @property {string} type
 * @property {string} kind
 * @property {boolean} reqd
 * @property {unknown} [example]
 */

/** @typedef {InstanceType<typeof import('./feature/base/BaseFeature').BaseFeature>} Feature */


module.exports = {
  Point,
  Context,
  Control,
  Operation,
  Response,
  Result,
  Spec,
  ProjectNameEntityBase,
}
