declare function pointIsGraphql(point: any): boolean;
declare function definitionKind(model: any): string;
declare function exampleDocument(model: any): {
    text: string;
    vars: Record<string, string>;
};
declare function graphqlNeeds(point: any): {
    from: string;
    type: string;
}[];
declare function recordFillsInput(point: any): boolean;
declare function ownPointFirst(points: any[], entityName: string, opname: string): any[];
declare function pointGraphql(point: any): any;
declare function primaryPoint<P>(points: P[], entityName: string, opname: string): P | undefined;
declare function graphqlDirectSkip(opname: string, entityName: string): string;
export { definitionKind, exampleDocument, pointIsGraphql, pointGraphql, ownPointFirst, primaryPoint, graphqlDirectSkip, graphqlNeeds, recordFillsInput, };
