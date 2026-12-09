
import { Context, Point } from '../types'

import type { StructUtility } from './StructUtility'

import { bytesRefused, liftSources } from './BinaryUtility'
import { paramValue } from './ParamUtility'
import { DERIVED, OPTION, allows, option } from './OptionUtility'
import { opAction, opKeys } from './OpKeyUtility'


function terminalParam(point: Point): boolean {
  const parts = point.parts
  const last = 0 < parts.length ? parts[parts.length - 1] : ''
  return 'string' === typeof last && 0 === last.indexOf('{')
}


function ownPoint(points: Point[]): Point {
  let best = points[0]

  for (const cand of points) {
    const candterm = terminalParam(cand)
    const bestterm = terminalParam(best)

    if (candterm !== bestterm ? candterm :
      cand.parts.length < best.parts.length) {
      best = cand
    }
  }

  return best
}


function sameAction(called: any, declared: any): boolean {
  return null == called ? null == declared : called === declared
}


// The path parameters of a point that neither the call nor the entity gives a
// value for, looked up as prepareParams looks them up.
function unfilled(ctx: Context, point: Point): string[] {
  const missing: string[] = []

  for (const part of (point.parts || [])) {
    const name = /^\{([^{}\/]+)\}$/.exec(String(part))?.[1]
    if (null != name && null == paramValue(ctx, point, name)) {
      missing.push(name)
    }
  }

  return missing
}


// The fields the points' select.exist lists that neither the call nor the
// entity holds, each named once.
function absent(getprop: StructUtility['getprop'], reqselector: any, selector: any, points: Point[]): string[] {
  const missing: string[] = []
  for (const cand of points) {
    for (const key of (cand.select?.exist || [])) {
      if (undefined === getprop(reqselector, key) && undefined === getprop(selector, key) &&
        !missing.includes(key)) {
        missing.push(key)
      }
    }
  }
  return missing
}


// Once the point is known, a body of bytes it answers is refused and the
// sources its binary fields carry are lifted out of the data.
function makePoint(ctx: Context): Point | Error {
  const point = selectPoint(ctx)
  if (point instanceof Error) {
    return point
  }
  return bytesRefused(ctx) ?? liftSources(ctx) ?? point
}


function selectPoint(ctx: Context): Point | Error {
  if (ctx.out.point) {
    return ctx.point = ctx.out.point
  }

  const getprop = ctx.utility.struct.getprop
  const op = ctx.op

  const allowop = option(ctx, DERIVED.allowop)
  if (!opKeys(ctx).some((key: string) => allows(allowop, key))) {
    const action = opAction(ctx)
    return ctx.error('point_op_allow', 'Operation "' + op.name +
      (null == action ? '' : ':' + action) +
      '" not allowed by SDK option ' + OPTION['allow.op'].path + ' value: "' +
      option(ctx, OPTION['allow.op']) + '"')
  }

  if (0 === op.points.length) {
    return ctx.error('point_no_points',
      'Operation "' + op.name + '" has no endpoint definitions.')
  }

  // Operation argument has priority, but also look in current data or match.
  const reqselector = getprop(ctx, 'req' + op.input)
  const selector = getprop(ctx, op.input)

  // A lone point still needs the call's action to agree with its own; the
  // selection below refuses a mismatch either way.
  if (1 === op.points.length &&
    sameAction(getprop(reqselector, '$action'), getprop(op.points[0].select, '$action'))) {
    ctx.point = op.points[0]
  }
  else {
    let point
    let matched = false
    for (let i = 0; i < op.points.length; i++) {
      const cand = op.points[i]
      const select = cand.select
      let found = true

      if (selector && select.exist) {
        for (let j = 0; j < select.exist.length; j++) {
          const existkey = select.exist[j]

          if (
            undefined === getprop(reqselector, existkey)
            && undefined === getprop(selector, existkey)
          ) {
            found = false
            break
          }
        }
      }

      // Action is only in operation argument.
      if (found && reqselector.$action !== select.$action) {
        found = false
      }

      if (found) {
        point = cand
        matched = true
        break
      }
    }

    if (!matched) {
      if (null != reqselector.$action) {
        const acting = op.points.filter((cand: any) => reqselector.$action === cand.select?.$action)
        if (0 === acting.length) {
          return ctx.error('point_action_invalid', 'Operation "' + op.name +
            '" action "' + reqselector.$action + '" is not valid.')
        }
        return ctx.error('point_no_match', 'Operation "' + op.name + '" action "' +
          reqselector.$action + '" has no endpoint whose required fields are all given (missing: ' +
          absent(getprop, reqselector, selector, acting).join(', ') + ').')
      }

      // A call without an action falls back to a point without one, as
      // generation does, and only to a route the call can fill.
      const plain = op.points.filter((cand: any) => null == cand.select?.$action)

      if (0 === plain.length) {
        return ctx.error('point_action_required', 'Operation "' + op.name +
          '" has only action endpoints; pass $action to choose one.')
      }

      const fillable = plain.filter((cand: any) => 0 === unfilled(ctx, cand).length)

      if (0 === fillable.length) {
        return ctx.error('point_no_match', 'Operation "' + op.name +
          '" has no endpoint whose path parameters are all given (missing: ' +
          unfilled(ctx, ownPoint(plain)).join(', ') + ').')
      }

      point = ownPoint(fillable)
    }

    if (
      null != reqselector.$action &&
      null != point &&
      reqselector.$action !== point.select.$action
    ) {
      return ctx.error('point_action_invalid', 'Operation "' + op.name +
        '" action "' + reqselector.$action + '" is not valid.')
    }

    ctx.point = point
  }

  return ctx.point
}


export {
  makePoint,
}
