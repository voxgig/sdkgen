import type { OptionDoc } from '../cmp/ReadmeRefOptions';
type ClientOption = OptionDoc;
declare function clientOptions(model: any): ClientOption[];
export type { ClientOption, };
export { clientOptions, };
