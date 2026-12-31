const { T_instance, clone, isnode, typify } = require('./StructUtility')


// Stands where a value holds itself, so that no later walk runs on and on.
class Loop { }
const LOOP = new Loop()

/** @typedef {(val: any, name: string) => any} Form */


// A copy of one's own of what a program gives, as struct's clone makes it. That
// refuses a value that holds itself, whose copy here does so too.
/**
 * @param {any} val
 * @param {(val: any) => any} [copy]
 * @returns {any}
 */
function ownCopy(val, copy = clone) {
  try {
    return copy(val)
  }
  catch (err) {
    if (null == ringAt(val)) {
      throw err
    }
    return ringCopy(val, jsonForm)
  }
}


// Such a copy, made of the form each value in it has.
/**
 * @param {any} val
 * @param {Form} form
 * @returns {any}
 */
function ringCopy(val, form) {
  return copyIn(val, '', form, new Map())
}


/**
 * @param {any} val
 * @param {string} name
 * @param {Form} form
 * @param {Map<any, any>} made
 * @returns {any}
 */
function copyIn(val, name, form, made) {
  if (made.has(val)) {
    return made.get(val)
  }
  const held = form(val, name)
  if (!isBare(held)) {
    return clone({ [name]: held })[name]
  }
  /** @type {any} */
  const out = Array.isArray(held) ? new Array(held.length).fill(null) : {}
  made.set(val, out)
  for (const key of Object.keys(held)) {
    const value = copyIn(held[key], key, form, made)
    if (undefined !== value) {
      Object.defineProperty(out, key, { value, enumerable: true, writable: true, configurable: true })
    }
  }
  return out
}


// The dotted place where a value first meets one that holds it, among those
// that struct's clone copies or that `holds` names.
/**
 * @param {any} val
 * @param {(val: any) => boolean} [holds]
 * @returns {string | undefined}
 */
function ringAt(val, holds = isBare) {
  return ringIn(val, '', holds, new Map())?.join('.')
}


// The values a walk has met: true while it is within one, false from then on.
/**
 * @param {any} val
 * @param {string} name
 * @param {(val: any) => boolean} holds
 * @param {Map<any, boolean>} met
 * @returns {string[] | undefined}
 */
function ringIn(val, name, holds, met) {
  if (LOOP === val || true === met.get(val)) {
    return []
  }
  const held = met.has(val) ? undefined : jsonForm(val, name)
  if (!holds(held)) {
    return undefined
  }
  met.set(val, true)
  for (const key of Object.keys(held)) {
    const at = ringIn(held[key], key, holds, met)
    if (null != at) {
      return [key, ...at]
    }
  }
  met.set(val, false)
  return undefined
}


/**
 * @param {any} val
 * @param {string} name
 * @returns {any}
 */
function jsonForm(val, name) {
  return 'function' === typeof val?.toJSON ? val.toJSON(name) : val
}


// Whether a value is a list or a map, and not an instance, which struct's clone keeps.
/**
 * @param {any} val
 * @returns {boolean}
 */
function isBare(val) {
  return isnode(val) && 0 === (T_instance & typify(val))
}


module.exports = {
  LOOP,
  isBare,
  ownCopy,
  ringAt,
  ringCopy,
}
