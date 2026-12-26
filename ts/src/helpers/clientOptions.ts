import { optionDocs } from '../cmp/ReadmeRefOptions'
import type { OptionDoc } from '../cmp/ReadmeRefOptions'


type ClientOption = OptionDoc


// The rows of a client options table, as the REFERENCE lists them.
function clientOptions(model: any, target?: any): ClientOption[] {
  return optionDocs(model, [], target)
}


export type {
  ClientOption,
}

export {
  clientOptions,
}
