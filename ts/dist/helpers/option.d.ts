type OptionRecord = {
    name: string;
    active: boolean;
    path: string;
    was: string[];
    type?: any;
    default?: any;
    example?: any;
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
    unused?: string;
    retyped?: Retyped;
    serves?: {
        feature: string;
        key: string;
    };
};
type Retyped = {
    at?: string;
    from: string;
    was: string;
    form: string;
};
type Earlier = {
    at: string;
    from: string;
    code: 'option_moved' | 'option_retyped';
    text: string;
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
    unused?: string;
    earlier?: Earlier;
    default?: any;
    example?: any;
    feature?: string;
    key?: string;
};
type AdoptedOption = {
    from: string;
    write: string;
};
declare const OPTION_GROUPS: string[];
declare function clone(v: any): any;
declare function isOptionKey(key: string): boolean;
declare function pathKeys(rec: OptionRecord): string[];
declare function placeClientOptspec(kit: any, spec: Record<string, any>): void;
declare function legacyRoot(kit: any): Record<string, any>;
declare function checkedSpec<T>(label: string | undefined, spec: T, at?: string): T;
declare function recordSpec(rec: OptionRecord): any;
declare function featureRecords(feat: any): OptionRecord[];
declare function memberAt(map: any, key: string): any;
declare function modelText(keys: string[]): string;
declare function exampleOf(rec: OptionRecord, named?: any): any;
declare function unset(val: any): boolean;
declare function activeFeatures(kit: any): Record<string, any>;
declare function resolveOptions(model: any): {
    records: OptionRecord[];
};
declare function startingOptions(records: OptionRecord[], options: any, feature: Record<string, any>, spec: any): any;
declare function optionRecords(model: any): OptionRecord[];
declare function featureOptions(feat: any, records: OptionRecord[], target?: string): [string, OptionRecord][];
declare function featureSpec(feat: any, records: OptionRecord[], target?: string): Record<string, any>;
declare function assembleOptionSpec(records: OptionRecord[], features: Record<string, any>, target?: string, root?: Record<string, any>): Record<string, any>;
declare function tableEntries(records: OptionRecord[], features: string[], target: string, off?: Map<string, any>, bound?: Set<string>): OptionEntry[];
declare function specKind(spec: any): string;
declare function schemeBound(kit: any): Set<string>;
declare function schemeSlots(kit: any): Set<string>;
declare function shippedPath(id: string): string;
declare function placeDefaults(records: OptionRecord[], options: any, feature: Record<string, any>, target?: string): Map<string, any>;
export type { AdoptedOption, OptionEntry, OptionRecord, };
export { OPTION_GROUPS, activeFeatures, assembleOptionSpec, checkedSpec, clone, exampleOf, featureOptions, featureRecords, featureSpec, isOptionKey, legacyRoot, memberAt, modelText, optionRecords, pathKeys, placeClientOptspec, placeDefaults, recordSpec, resolveOptions, schemeBound, schemeSlots, shippedPath, specKind, startingOptions, unset, tableEntries, };
