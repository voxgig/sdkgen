import type { DocText } from './doctext';
type OptionDocRow = {
    name: string;
    type: string;
    value?: any;
    desc: string;
    required: string;
    credential: boolean;
};
declare function optionType(spec: any): string;
declare function optionDocRows(model: any): OptionDocRow[];
declare function optionDocFacts(rows: OptionDocRow[], decided: any): Record<string, any>;
declare function optionDocTexts(kit: any, rows: OptionDocRow[]): DocText[];
declare function chooseOptionDescs(kit: any, rows: OptionDocRow[]): void;
export type { OptionDocRow, };
export { chooseOptionDescs, optionDocRows, optionDocFacts, optionDocTexts, optionType, };
