type FeatureDoc = {
    name: string;
    Name: string;
    version: string;
    title: string;
    titleCell: string;
    transport: string;
    wraps: boolean;
    signs: boolean;
    on: boolean;
    hooks: string[];
    options: Array<{
        name: string;
        code: string;
    }>;
    extras: Array<{
        name: string;
        type: string;
    }>;
    outside: string[];
};
declare function featureDocs(model: any, target?: any): FeatureDoc[];
declare function codeList(names: string[]): string;
declare function dottedNote(features: FeatureDoc[]): string;
declare function outsideNote(f: FeatureDoc): string;
declare function honoursActivationOrder(model: any, name: string): boolean;
export { featureDocs, codeList, dottedNote, outsideNote, honoursActivationOrder, };
export type { FeatureDoc };
