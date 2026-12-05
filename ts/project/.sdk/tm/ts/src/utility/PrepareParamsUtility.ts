
import { Context } from '../types'


function prepareParams(ctx: Context): Record<string, any> {
  const utility = ctx.utility
  const findparam = utility.param


  const point = ctx.point

  let params = point.args.params

  params = params || []

  const out: Record<string, any> = {}
  for (let pd of params) {
    let val = findparam(ctx, pd)
    if (null != val) {
      out[pd.name] = val
    }
  }


  return out
}


export {
  prepareParams
}
