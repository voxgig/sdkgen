import type { DocText } from './doctext';
import type { OptionRecord } from './option';
type OptionDocRow = {
    name: string;
    id?: string;
    group: string;
    type: string;
    value?: any;
    desc: string;
    required: string;
    credential: boolean;
};
declare function optionType(spec: any): string;
declare function optionDocRows(model: any, records: OptionRecord[]): OptionDocRow[];
declare function optionDocFacts(rows: OptionDocRow[], decided: any): Record<string, any>;
declare function optionDocTexts(kit: any, rows: OptionDocRow[]): DocText[];
declare function chooseOptionDescs(kit: any, rows: OptionDocRow[]): void;
export type { OptionDocRow, };
export { chooseOptionDescs, optionDocRows, optionDocFacts, optionDocTexts, optionType, };
