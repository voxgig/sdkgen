type OptionPairs = [string, any, string?][];
declare function optionPath(model: any, id: string): string | null;
declare function serverVariableOption(model: any): string;
declare function optionPairs(model: any, values: [string, any, string?][]): OptionPairs;
export type { OptionPairs, };
export { optionPairs, optionPath, serverVariableOption, };
