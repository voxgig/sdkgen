type OptionRecord = {
    name: string;
    active: boolean;
    path: string;
    was: string[];
    type?: any;
    default?: any;
    required: boolean;
    secret: boolean;
    group: string;
    desc: string;
    reason: string;
    target: string[];
    when?: {
        required: {
            desc: string;
        };
    };
    feature?: string;
    key?: string;
    keys?: string[];
};
type OptionEntry = {
    id: string;
    slot: number;
    path: string;
    home?: string;
    was: string[];
    active: boolean;
    required: boolean;
    secret: boolean;
    retired?: string;
    default?: any;
    feature?: string;
    key?: string;
};
type AdoptedOption = {
    from: string;
    write: string;
};
type DeferredOption = {
    from: string;
    path: string;
    rule: string;
};
declare const OPTION_GROUPS: string[];
declare function isOptionKey(key: string): boolean;
declare function pathKeys(rec: OptionRecord): string[];
declare function placeClientOptspec(kit: any, spec: Record<string, any>): void;
declare function legacyRoot(kit: any): Record<string, any>;
declare function checkedSpec<T>(label: string | undefined, spec: T, at?: string): T;
declare function recordSpec(rec: OptionRecord): any;
declare function featureRecords(feat: any): OptionRecord[];
declare function activeFeatures(kit: any): Record<string, any>;
declare function resolveOptions(model: any): {
    records: OptionRecord[];
    adopted: AdoptedOption[];
    deferred: DeferredOption[];
};
declare function optionRecords(model: any): OptionRecord[];
declare function featureSpec(feat: any, records: OptionRecord[], target?: string): Record<string, any>;
declare function assembleOptionSpec(records: OptionRecord[], features: Record<string, any>, target?: string, root?: Record<string, any>): Record<string, any>;
declare function tableEntries(records: OptionRecord[], features: string[], target: string, off?: Map<string, any>, bound?: Set<string>): OptionEntry[];
declare function schemeBound(kit: any): Set<string>;
declare function renamedRecords(records: OptionRecord[]): {
    rec: OptionRecord;
    from: string;
}[];
declare function placeDefaults(records: OptionRecord[], options: any, feature: Record<string, any>, target: string): Map<string, any>;
declare function warnAdoptedOptions(model: any, log: any): AdoptedOption[];
export type { AdoptedOption, DeferredOption, OptionEntry, OptionRecord, };
export { OPTION_GROUPS, activeFeatures, assembleOptionSpec, checkedSpec, featureRecords, featureSpec, isOptionKey, legacyRoot, optionRecords, pathKeys, placeClientOptspec, placeDefaults, recordSpec, renamedRecords, resolveOptions, schemeBound, tableEntries, warnAdoptedOptions, };
