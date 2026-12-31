type Credential = {
    in: string;
    name: string;
    scheme?: string;
};
type DefinitionPoint = {
    entity: string;
    accessor: string;
    op: string;
    method: string;
    path: string;
    action?: string;
    args: {
        name: string;
        wire: string;
        value: any;
    }[];
    select: Record<string, any>;
    headers: {
        name: string;
        wire: string;
        value: any;
    }[];
    cookies: {
        name: string;
        wire: string;
        value: any;
    }[];
    query: string[];
    queryArgs: {
        name: string;
        wire: string;
    }[];
    bodyArgs?: string[];
    auth: Credential[][] | null;
    status: number;
    sample: any;
    idField: string;
    ownQuery?: string;
    responseMedia?: string[];
    rawBody?: {
        media: string[];
        text: boolean;
    };
    noBody?: true;
    slot?: string;
    reads?: true;
    body?: BodyValue[];
};
type BodyValue = {
    name: string;
    value?: any;
    file?: 'one' | 'list';
};
declare function definitionPlan(ctx$: any): DefinitionPoint[];
declare function pointCredentials(ctx$: any, point: any): Credential[][];
export type { Credential, DefinitionPoint, };
export { definitionPlan, pointCredentials, };
