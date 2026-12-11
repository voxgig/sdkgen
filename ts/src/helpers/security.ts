/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { KIT } from '@voxgig/apidef'


// The one place that knows both model shapes; every reader takes `info.security`.


function isMap(v: any): boolean {
  return null != v && 'object' === typeof v && !Array.isArray(v)
}


const DESCRIBED = ['type', 'in', 'name', 'prefix']


function describeScheme(name: string, scheme: any): Record<string, any> {
  const out: Record<string, any> = { scheme: name }
  if ('hmac' === scheme.type) {
    out.type = 'hmac'
    if (isMap(scheme.hmac)) {
      out.hmac = structuredClone(scheme.hmac)
    }
    return out
  }
  for (const key of DESCRIBED) {
    if (undefined !== scheme[key]) {
      out[key] = scheme[key]
    }
  }
  return out
}


// The scheme the first set names first is the one a client sends alone; every
// other set is an alternative, as is the first where it pairs schemes.
function infoSecurity(info: any): Record<string, any> | undefined {
  const schemes = info?.scheme
  const requirement = info?.requirement
  if (!isMap(schemes) || !Array.isArray(requirement) || 0 === requirement.length) {
    return undefined
  }

  const known = (name: any) => 'string' === typeof name &&
    Object.prototype.hasOwnProperty.call(schemes, name) && isMap(schemes[name])
  const sets: string[][] = requirement.filter((set: any) =>
    Array.isArray(set) && 0 < set.length && set.every(known))
  if (0 === sets.length) {
    return undefined
  }

  const name = sets[0][0]
  const out = describeScheme(name, schemes[name])
  const alternatives = sets.filter((set) => !(1 === set.length && name === set[0]))
    .map((set) => set.map((other) => describeScheme(other, schemes[other])))
  if (0 < alternatives.length) {
    out.alternatives = alternatives
  }
  if (isMap(schemes[name].exchange)) {
    out.exchange = structuredClone(schemes[name].exchange)
  }
  return out
}


// Keys already under `info.security` win over derived ones.
function withSecurity(info: any): any {
  const derived = infoSecurity(info)
  if (null != derived) {
    info.security = { ...derived, ...(isMap(info.security) ? info.security : {}) }
  }
  return info
}


function deriveSecurity(model: any): any {
  withSecurity(model?.main?.[KIT]?.info)
  return model
}


export {
  deriveSecurity,
  infoSecurity,
  withSecurity,
}
