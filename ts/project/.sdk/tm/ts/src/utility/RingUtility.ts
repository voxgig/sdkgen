
import { T_instance, clone, isnode, typify } from './StructUtility'


// Stands where a value holds itself, so that no later walk runs on and on.
class Loop { }
const LOOP = new Loop()

type Form = (val: any, name: string) => any
type Holds = (val: any) => boolean


// A copy of one's own of what a program gives, as struct's clone makes it. That
// refuses a value that holds itself, whose copy here does so too.
function ownCopy(val: any, copy: (val: any) => any = clone): any {
  try {
    return copy(val)
  }
  catch (err: any) {
    if (null == ringAt(val)) {
      throw err
    }
    return ringCopy(val, jsonForm)
  }
}


// Such a copy, made of the form each value in it has.
function ringCopy(val: any, form: Form): any {
  return copyIn(val, '', form, new Map())
}


function copyIn(val: any, name: string, form: Form, made: Map<any, any>): any {
  if (made.has(val)) {
    return made.get(val)
  }
  const held = form(val, name)
  if (!isBare(held)) {
    return clone({ [name]: held })[name]
  }
  const out: any = Array.isArray(held) ? new Array(held.length).fill(null) : {}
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
function ringAt(val: any, holds: Holds = isBare): string | undefined {
  return ringIn(val, '', holds, new Map())?.join('.')
}


// The values a walk has met: true while it is within one, false from then on.
function ringIn(val: any, name: string, holds: Holds, met: Map<any, boolean>): string[] | undefined {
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


function jsonForm(val: any, name: string): any {
  return 'function' === typeof val?.toJSON ? val.toJSON(name) : val
}


// Whether a value is a list or a map, and not an instance, which struct's clone keeps.
function isBare(val: any): boolean {
  return isnode(val) && 0 === (T_instance & typify(val))
}


export {
  LOOP,
  isBare,
  ownCopy,
  ringAt,
  ringCopy,
}
