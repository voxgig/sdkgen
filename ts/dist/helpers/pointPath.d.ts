type PathSegment = {
    lit?: string;
    var?: string;
};
declare function pointSegments(point: any): PathSegment[];
declare function pointParts(point: any): string[];
declare function pointSlash(point: any): string;
declare function pathNames(text: any): string[];
declare function pointPlaceholders(point: any): string[];
declare function pointLeadParams(point: any): string[];
declare function pointTerminalParam(point: any): boolean;
declare function pointPathKey(point: any): string;
export type { PathSegment, };
export { pathNames, pointSegments, pointParts, pointSlash, pointPlaceholders, pointLeadParams, pointTerminalParam, pointPathKey, };
