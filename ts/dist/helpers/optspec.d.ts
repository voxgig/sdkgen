import type { OptionEntry } from './option';
declare function featureOptionSpec(feat: any): Record<string, any>;
declare function optionSpec(model: any, targetname?: string): Record<string, any>;
declare function assembledOptionSpec(model: any, targetname?: string): Record<string, any>;
declare function optionTable(model: any, targetname: string): OptionEntry[];
declare function entitySpecMap(model: any, targetname?: string): Record<string, any> | null;
export { optionSpec, optionTable, assembledOptionSpec, featureOptionSpec, entitySpecMap, };
