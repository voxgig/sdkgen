declare function paramAncestors(entity: any): string[][];
declare function hasParamAncestors(entity: any): boolean;
declare function mapAncestorEntities(entity: any, rename: (ref: string) => string): void;
export { paramAncestors, hasParamAncestors, mapAncestorEntities, };
