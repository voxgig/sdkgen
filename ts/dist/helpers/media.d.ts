declare const RAW_BODY = "$body";
declare function configBody(body: any): any;
declare function declaresNoBody(pt: any): boolean;
declare function openBody(pt: any): boolean;
declare function activePoints(op: any): any[];
declare function opBodies(op: any): any[];
declare function opRequestBody(op: any): any;
declare function opRawBody(op: any): any;
declare function fieldsComment(op: any, opname: string, open: string, close?: string): string;
declare function bodyNote(entop: any, target: {
    values: string;
    once?: string;
    binary?: boolean;
    tier?: string;
    source?: string;
    feature?: boolean;
}, action?: string): string;
export { activePoints, opBodies, RAW_BODY, bodyNote, configBody, declaresNoBody, openBody, fieldsComment, opRawBody, opRequestBody, };
