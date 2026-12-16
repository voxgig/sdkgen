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
};
declare function featureDocs(model: any, target?: any): FeatureDoc[];
declare function codeList(names: string[]): string;
declare function honoursActivationOrder(model: any, name: string): boolean;
export { featureDocs, codeList, honoursActivationOrder, };
export type { FeatureDoc };
