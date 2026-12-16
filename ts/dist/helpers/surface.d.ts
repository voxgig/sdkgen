declare function surfaceOf(target: any): string;
declare function surfaceName(target: any): string;
declare function externalName(target: {
    title: string;
    term: {
        noun: string;
    };
    url: string;
}): string;
declare function documentOrder(model: any, targets: any[]): any[];
export { documentOrder, externalName, surfaceName, surfaceOf, };
