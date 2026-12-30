import type { Language } from './language';
type OptionPairs = [string, any, string?][];
type OptionVariable = {
    id: string;
    path: string;
    name: string;
    text: boolean;
    example: any;
};
declare function credentialIds(model: any): string[];
declare function optionPath(model: any, id: string): string | null;
declare function serverVariableOption(model: any): string;
declare function optionPairs(model: any, values: [string, any, string?][]): OptionPairs;
declare function clientPairs(model: any, target: any, language: Language, values: [string, any, string?][], on?: string[], write?: (code: string) => any): OptionPairs;
declare function optionLines(pairs: OptionPairs, line: (entry: OptionPairs) => string): OptionPairs;
declare function optionVariables(model: any, target: any, on?: string[]): OptionVariable[];
declare function optionMap(pairs: OptionPairs, spell: {
    open: string;
    close: string;
    sep: string;
    key: (name: string) => string;
    str: (value: string) => string;
}): string;
export type { OptionPairs, OptionVariable, };
export { clientPairs, credentialIds, optionLines, optionPairs, optionMap, optionPath, optionVariables, serverVariableOption, };
