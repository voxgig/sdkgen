declare function modelText(model: any): any;
declare function definitionName(kind: string, full?: boolean): string;
declare function seriesList(items: string[]): string;
declare function wrapText(text: string, width?: number, first?: string, rest?: string): string;
declare function trimCharEnd(text: string, ch: string): string;
declare function trimChar(text: string, ch: string): string;
export { definitionName, modelText, seriesList, trimChar, trimCharEnd, wrapText, };
