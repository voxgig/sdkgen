
import { Context, Point } from '../types'

import { bytesRefused, liftSources } from './BinaryUtility'
import { handleArg, paramValue } from './ParamUtility'
import { DERIVED, OPTION, allows, option } from './OptionUtility'
import { opKeys, opsHeld } from './OpKeyUtility'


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


// Whether the call or its entity holds a select.exist key of a point: one of
// the point's path parameters wherever param() would find it, any other key in
// the call's argument, the entity's selector or what a handle's call takes.
function present(ctx: Context, reqselector: any, selector: any, point: Point, key: string): boolean {
  if ((point.args?.params || []).some((pd) => key === pd?.name)) {
    return null != paramValue(ctx, point, key)
  }
  const getprop = ctx.utility.struct.getprop
  return undefined !== getprop(reqselector, key) || undefined !== getprop(selector, key) ||
    ['query', 'header', 'cookie'].some((kind) => (point.args?.[kind] || [])
      .some((arg: any) => key === arg?.name && null != handleArg(ctx, point, kind, arg)))
}


// Whether the call gives what another point asks for beyond all this one does.
function outdone(ctx: Context, reqselector: any, point: Point): boolean {
  return (point.select.unless || []).some((names: string[]) =>
    names.every((name) => present(ctx, reqselector, undefined, point, name)))
}


// How many of a point's path parameters the call's own argument names, under
// the parameter's name or the point's alias for it.
function named(ctx: Context, reqselector: any, point: Point): number {
  const getprop = ctx.utility.struct.getprop
  let count = 0
  for (const pd of (point.args?.params || [])) {
    const name = pd?.name
    if ('string' !== typeof name) continue
    const akey = getprop(point.alias, name)
    if (null != getprop(reqselector, name) ||
      (null != akey && null != getprop(reqselector, akey))) {
      count++
    }
  }
  return count
}


// The fields the points' select.exist lists that neither the call nor the
// entity holds, each named once.
function absent(ctx: Context, reqselector: any, selector: any, points: Point[]): string[] {
  const missing: string[] = []
  for (const cand of points) {
    for (const key of (cand.select?.exist || [])) {
      if (!present(ctx, reqselector, selector, cand, key) && !missing.includes(key)) {
        missing.push(key)
      }
    }
  }
  return missing
}


// A handle's call chooses only among the points that hand out its link or move its file.
function eligible(ctx: Context): Point[] {
  const { direction, linking, session } = ctx.transfer || {}
  const points = ctx.op.points
  if (null != linking) {
    return points.filter(linking)
  }
  return null == direction || null != session ? points : points.filter((point) => {
    const moved = 'read' === direction ? point.response : point.body
    return 'raw' === moved?.kind && true === moved.binary
  })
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
  const barred = opsHeld(ctx).find((held) =>
    !opKeys(ctx, held).some((key: string) => allows(allowop, key)))
  if (null != barred) {
    return ctx.error('point_op_allow', 'Operation "' + barred.op +
      (null == barred.action ? '' : ':' + barred.action) +
      '" not allowed by SDK option ' + OPTION['allow.op'].path + ' value: "' +
      option(ctx, OPTION['allow.op']) + '"')
  }

  if (0 === op.points.length) {
    return ctx.error('point_no_points',
      'Operation "' + op.name + '" has no endpoint definitions.')
  }

  const points = eligible(ctx)

  // Operation argument has priority, but also look in current data or match.
  const reqselector = getprop(ctx, 'req' + op.input)
  const selector = getprop(ctx, op.input)

  // A lone point still needs the call's action to agree with its own; the
  // selection below refuses a mismatch either way.
  const lone = null == ctx.transfer?.linking ? op.points : points
  if (1 === lone.length &&
    sameAction(getprop(reqselector, '$action'), getprop(lone[0].select, '$action'))) {
    ctx.point = lone[0]
  }
  else {
    // Of the points the call satisfies, the one whose path it names most
    // closely; the first of equals.
    let point
    let best = -1
    for (let i = 0; i < points.length; i++) {
      const cand = points[i]
      const select = cand.select
      let found = true

      if (selector && select.exist) {
        for (let j = 0; j < select.exist.length; j++) {
          if (!present(ctx, reqselector, selector, cand, select.exist[j])) {
            found = false
            break
          }
        }
      }

      // Action is only in operation argument.
      if (found && reqselector.$action !== select.$action) {
        found = false
      }

      if (found && outdone(ctx, reqselector, cand)) {
        found = false
      }

      if (found) {
        const score = named(ctx, reqselector, cand)
        if (best < score) {
          point = cand
          best = score
        }
      }
    }
    const matched = -1 < best

    if (!matched) {
      if (null != reqselector.$action) {
        const acting = points.filter((cand: any) => reqselector.$action === cand.select?.$action)
        if (0 === acting.length) {
          return ctx.error('point_action_invalid', 'Operation "' + op.name +
            '" action "' + reqselector.$action + '" is not valid.')
        }
        return ctx.error('point_no_match', 'Operation "' + op.name + '" action "' +
          reqselector.$action + '" has no endpoint whose required fields are all given (missing: ' +
          absent(ctx, reqselector, selector, acting).join(', ') + ').')
      }

      // A call without an action falls back to a point without one, as
      // generation does, and only to a route the call can fill.
      const plain = points.filter((cand: any) => null == cand.select?.$action)

      if (0 === plain.length) {
        return ctx.error('point_action_required', 'Operation "' + op.name +
          '" has only action endpoints; pass $action to choose one.')
      }

      // A link that the entity's record holds needs no request, so no route.
      const fillable = plain.filter((cand: any) => ctx.transfer?.held || 0 === unfilled(ctx, cand).length)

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
