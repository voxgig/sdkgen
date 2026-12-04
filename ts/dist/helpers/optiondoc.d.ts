import type { DocText } from './doctext';
import type { OptionRecord } from './option';
type OptionDocRow = {
    name: string;
    id?: string;
    type: string;
    value?: any;
    desc: string;
    credential: boolean;
};
declare function optionType(spec: any): string;
declare function optionDocRows(model: any, records: OptionRecord[]): OptionDocRow[];
declare function optionDocFacts(rows: OptionDocRow[], decided: any): Record<string, any>;
declare function optionDocTexts(kit: any, rows: OptionDocRow[]): DocText[];
export type { OptionDocRow, };
export { optionDocRows, optionDocFacts, optionDocTexts, optionType, };
