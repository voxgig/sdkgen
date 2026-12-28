
import { Context } from '../types'

import { eventRecord } from './ResultBodyUtility'


function transformResponse(ctx: Context) {
  const spec = ctx.spec
  const result = ctx.result
  const utility = ctx.utility
  const point = ctx.point
  const isfunc = utility.struct.isfunc
  const transform = utility.struct.transform

  if (spec) {
    spec.step = 'resform'
  }

  if (null == result || !result.ok) {
    return undefined
  }

  try {
    const resform = point.transform.res
    const resdata = eventRecord(ctx) ? result.body :
      isfunc(resform) ? resform(ctx) : transform(ctx.result, resform)
    result.resdata = resdata
    return resdata
  }
  catch (err) {
    return utility.makeError(ctx, err)
  }
}


export {
  transformResponse
}
