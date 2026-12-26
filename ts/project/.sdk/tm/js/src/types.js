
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

/**
 * An option as the generated table holds it (Schema's OPTION): its slot, the
 * path a caller sets it at, the generator's path where the model moved it, the
 * paths a caller is refused at, a form refused where its path holds another
 * option or its type changed, its flags, its default where a caller's value is
 * checked against a type, and why a caller who sets it is refused.
 * @typedef {object} OptionEntry
 * @property {number} slot
 * @property {string} path
 * @property {string} [home]
 * @property {string[]} was
 * @property {boolean} active
 * @property {boolean} required
 * @property {boolean} secret
 * @property {string} [retired]
 * @property {string} [unused]
 * @property {OptionEarlier} [earlier]
 * @property {any} [default]
 * @property {string} [feature]
 * @property {string} [key]
 */

/**
 * A value of type `from` at `at`, refused with `code` and `text`.
 * @typedef {object} OptionEarlier
 * @property {string} at
 * @property {string} from
 * @property {string} code
 * @property {string} text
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
