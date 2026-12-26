declare function requiredSets(info: any): string[][];
declare function infoSecurity(info: any): Record<string, any> | undefined;
declare function withSecurity(info: any): any;
declare function deriveSecurity(model: any): any;
export { deriveSecurity, infoSecurity, requiredSets, withSecurity, };
