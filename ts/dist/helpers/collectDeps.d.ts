import type { SdkModel, ModelDep } from '../types';
type DepEntry = {
    name: string;
    version: string;
    source: 'feature' | 'target';
    owner: string;
    optional: boolean;
    raw: ModelDep;
};
declare function collectDeps(model: SdkModel, targetName: string, targetDeps: Record<string, ModelDep> | undefined, log?: any): DepEntry[];
declare function optionalDeps(model: SdkModel, targetName: string, targetDeps: Record<string, ModelDep> | undefined): DepEntry[];
export type { DepEntry, };
export { collectDeps, optionalDeps, };
