declare function tags(val: any): string[];
declare function carries(target: any, feature: any): boolean;
declare function featureApplies(feature: any, target: any): boolean;
declare function providedBy(target: any): string[];
declare function targetFeatures(model: any, target: any): Record<string, any>;
declare function shippedProvides(origin: string): string[];
declare const TAGS: string[];
declare function unknownTags(val: any): string[];
export { carries, featureApplies, providedBy, shippedProvides, targetFeatures, tags as featureTags, unknownTags, TAGS, };
