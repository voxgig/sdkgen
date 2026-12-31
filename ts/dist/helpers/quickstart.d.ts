declare function pointCredential(pt: any): string;
type QuickCall = {
    entity: string;
    op: string;
    credential: string;
    recorded: boolean;
};
type QuickCounts = {
    required: number;
    optional: number;
    none: number;
    unspecified: number;
    unrecorded: number;
};
type QuickScope = 'top' | 'readme' | 'surface' | 'data';
declare function quickEntities(model: any): {
    top: string;
    readme: string;
    data: string;
};
declare function onlyActions(model: any): boolean;
declare function quickCalls(model: any): Record<QuickScope, QuickCall[]>;
declare function quickCounts(calls: QuickCall[]): QuickCounts;
export type { QuickCall, QuickScope, };
export { pointCredential, quickCalls, quickCounts, quickEntities, onlyActions, };
