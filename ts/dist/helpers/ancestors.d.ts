type AncestorLink = {
    kind: string;
    via?: string;
    entity: string;
};
declare function ancestorLinks(entity: any): AncestorLink[][];
declare function paramAncestors(entity: any): string[][];
declare function hasParamAncestors(entity: any): boolean;
declare function mapAncestorEntities(entity: any, rename: (ref: string) => string): void;
export type { AncestorLink };
export { ancestorLinks, paramAncestors, hasParamAncestors, mapAncestorEntities, };
