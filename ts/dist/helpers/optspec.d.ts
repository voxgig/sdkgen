import type { OptionEntry } from './option';
declare function featureOptionSpec(feat: any): Record<string, any>;
declare function optionSpec(model: any, targetname?: string): Record<string, any>;
declare function assembledOptionSpec(model: any, targetname?: string): Record<string, any>;
declare function optionTable(model: any, targetname: string): OptionEntry[];
declare function optionPath(model: any, targetname: string, home: string): string | undefined;
type OptionField = [string, string | [string, string][], string?];
type OptionNode = {
    key: string;
    code?: string;
    entries?: [string, string][];
    note?: string;
    fields?: OptionNode[];
};
declare function optionNodes(model: any, targetname: string, fields: OptionField[]): OptionNode[];
declare function jsOptionText(nodes: OptionNode[], indent?: string): string;
declare function entitySpecMap(model: any, targetname?: string): Record<string, any> | null;
export type { OptionField, OptionNode, };
export { jsOptionText, optionNodes, optionPath, optionSpec, optionTable, assembledOptionSpec, featureOptionSpec, entitySpecMap, };
