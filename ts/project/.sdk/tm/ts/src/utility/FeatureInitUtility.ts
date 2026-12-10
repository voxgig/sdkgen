
import { Context, Feature } from '../types'

import { featureOptions } from './OptionUtility'


function featureInit(ctx: Context, f: Feature): void {
  const fopts = featureOptions(ctx, f.name)
  if (true === fopts.active) {
    f.init(ctx, fopts)
  }
}


export {
  featureInit
}
