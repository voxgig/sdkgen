import type { TargetOrigins } from '../action/resolve';
import type { Language } from './language';
declare function entityCollection(model: any): any;
declare function deriveEntityNames(entityColl: any): any[];
declare const OP_SUFFIX: Record<string, 'Match' | 'Data'>;
declare function opTypeName(Name: string, opname: string): string;
type OpShapeItem = {
    name: string;
    type: any;
    optional: boolean;
    requiredBy?: string[];
    assumed?: boolean;
    in?: 'body' | 'header' | 'cookie';
    wire?: string;
    credential?: true;
};
declare function opActions(op: any): {
    action: string;
    path: string;
}[];
declare function entityActions(entity: any): {
    op: string;
    action: string;
    path: string;
}[];
type SlotWay = 'read' | 'write';
type SlotLink = {
    op: string;
    action: string;
    session?: string[];
};
type BinarySlot = {
    name: string;
    action: string;
    read?: string;
    write?: string;
    max?: number;
    link?: Partial<Record<SlotWay, SlotLink>>;
};
type SlotOptions = {
    links?: readonly SlotWay[];
    sessions?: readonly string[];
    parts?: any;
};
declare function slotLinks(pt: any, sessions?: readonly string[]): {
    url: string;
    slot: string;
    dir: SlotWay;
    [fact: string]: any;
}[];
declare function entitySlots(entity: any, opts?: SlotOptions): BinarySlot[];
declare function slotPoints(entity: any, slot: BinarySlot, way: SlotWay): any[];
declare function linkFact(entity: any, slot: BinarySlot, way: SlotWay): any;
declare function slotCall(entity: any, slot: BinarySlot, way: SlotWay): {
    op?: string;
    points: any[];
};
declare function slotMedia(entity: any, slot: BinarySlot): {
    read?: string;
    write?: string;
    max?: number;
};
declare function modelCodecs(model: any, opts?: SlotOptions): {
    form: boolean;
    multipart: boolean;
    raw: boolean;
    slots: boolean;
};
declare function modelRawBody(model: any, opts?: SlotOptions): boolean;
declare function cleanSkips(model: any): {
    body: string;
    raw: string[];
    answer: string;
};
declare function ownRoute(op: any, opname: string): any;
declare function entityPath(entity: any): string;
type DirectRoute = {
    path: string;
    method: string;
    param: string;
};
declare function directRoute(model: any): DirectRoute;
declare function ownPoint(points: any[], creates?: boolean): any;
declare function opReachable(op: any, given: string[]): boolean;
declare function filePointAt(op: any, given: string[], file: any): any;
declare function opReachableAt(op: any, given: string[], action: string): boolean;
declare function opReadsRecord(op: any, given: string[]): boolean;
declare function routeParams(op: any): {
    name: string;
    type: any;
    value: string | number;
}[];
declare function routeCall(op: any): {
    rest: {
        name: string;
        value: string | number;
    }[];
    rivals: string[];
};
declare function routeDirectPath(model: any, op: any): string;
declare function answersBytes(pt: any): boolean;
declare function opNeedsHandle(op: any): boolean;
declare function opNeedsAction(op: any): boolean;
declare function selectablePoints(op: any): any[];
declare const SESSION_DIALECT: ReadonlyMap<string, {
    plugin: string;
    name: string;
    entity?: boolean;
}>;
declare const PARTS_PLUGIN = "session-parts";
declare function shipsPlugin(plugin: any, target: any): boolean;
declare function linkedSlotOptions(model: any, target: any): SlotOptions;
type AppendSession = {
    dialect: string;
    append: string;
    offset: string;
};
type EntitySession = AppendSession | PartsSession;
declare function entitySession(entity: any): AppendSession | undefined;
declare function entitySession(entity: any, opts: SlotOptions): EntitySession | undefined;
declare const SESSION_OPS: readonly ['part', 'complete', 'abort', 'held'];
type SessionOp = {
    entity?: string;
    accessor?: string;
    op: string;
    action?: string;
    args?: string[];
    fields?: Record<string, string>;
    text?: string[];
};
type PartBytes = {
    kind: 'raw';
} | {
    kind: 'form';
    field: string;
} | {
    kind: 'link';
    slot: string;
};
type PartSize = {
    part?: number | string;
    total?: string;
    min?: number;
    max?: number;
    multiple?: number;
    count?: number;
};
type PartsSession = {
    dialect: 'parts';
    part: SessionOp & {
        first?: number;
        bytes: PartBytes;
    };
    complete?: SessionOp & {
        list?: string;
        item?: any;
    };
    abort?: SessionOp;
    held?: SessionOp;
    size?: PartSize;
    slot?: {
        entity: string;
        action: string;
    };
    loads?: boolean;
};
declare function isParts(session: EntitySession): session is PartsSession;
declare const MODEL_META: string[];
declare function completionFacts(entities: any): void;
declare function partsPlugins({ part, complete }: PartsSession): string[];
declare function partsRequired(ent: any, session: PartsSession, entities: any): OpShapeItem[];
type SessionOff = {
    entity: string;
    off: string[];
};
declare function warnSessionsOff(model: any, log: any): SessionOff[];
declare function activeArgs(g: any): Record<string, any[]>;
declare function pointRequires(pt: any): string[];
declare function carriedItems(points: any[]): OpShapeItem[];
type CarriedUse = OpShapeItem & {
    uses: {
        op: string;
        action?: string;
    }[];
};
declare function carriedUses(ent: any): CarriedUse[];
type ActionUse = {
    op: string;
    action: string;
    route: string;
    needs: OpShapeItem[];
    body?: string;
    file?: 'whole' | 'part';
};
declare function actionUses(ent: any): ActionUse[];
declare function namedActions(ent: any): ActionUse[];
declare function opParams(op: any): any[];
declare function opTypeParams(op: any): any[];
declare function bodyFieldNames(pt: any, fields: any[]): string[];
declare function matchBodyFields(opname: string, pt: any): string[] | undefined;
declare function bodyIfGiven(opname: string, pt: any): boolean;
type ActionShape = {
    action: string;
    items: OpShapeItem[];
    raw: boolean;
};
declare function opRequestShape(ent: any, opname: string): {
    items: OpShapeItem[];
    fromParams: boolean;
};
declare function opTakes(ent: any, opname: string): string[];
declare function opTypeShape(ent: any, opname: string): {
    items: OpShapeItem[];
    fromParams: boolean;
    actions: ActionShape[];
    open: boolean;
    closed: boolean;
};
declare function withMore(items: OpShapeItem[], more: OpShapeItem[]): OpShapeItem[];
declare function pointRequestShape(ent: any, opname: string, pt: any): {
    items: OpShapeItem[];
    fromParams: boolean;
};
declare function exampleView(ent: any, opname: string): any;
declare function exampleRequired(ent: any, opname: string): OpShapeItem[];
declare function exampleReach(entity: any, opname: string): {
    items: OpShapeItem[];
    pt: any;
};
declare function opensUpload(ent: any): boolean;
declare function entityIdField(ent: any): string | null;
declare function handlePoints(ent: any, opts?: SlotOptions): any[];
declare function entityMatchItems(ent: any, opts?: SlotOptions): {
    name: string;
    types: any[];
}[];
declare function invalidRequest(ent: any): {
    op: string;
    field: string;
    args: Record<string, any>;
} | null;
declare const CANON_OP_ORDER: string[];
declare function entityOps(ent: any): string[];
declare function introOps(model: any): string[];
declare function generatedOps(model: any): string[];
type UngeneratedOp = {
    entity: string;
    op: string;
    points: string[];
};
declare function ungeneratedOps(model: any): UngeneratedOp[];
declare function warnUngeneratedOps(model: any, log: any, origins: TargetOrigins): UngeneratedOp[];
declare function entityPrimaryOp(ent: any): string | null;
declare function entityClassNames(entityColl: any, fold?: boolean): Record<string, string>;
declare function entityClassName(ent: any, entityColl: any, fold?: boolean): string;
declare function entityTypeCollisions(entityColl: any, fold?: boolean): string[];
declare function warnEntityTypeCollisions(entityColl: any, log: any, language: Language): string[];
declare function pickExampleEntity(entity: any): {
    entity: any;
    primaryOp: string | null;
};
declare function entityDataIdField(ent: any): string | null;
declare function entityRecordIdField(ent: any): string;
export { CANON_OP_ORDER, OP_SUFFIX, answersBytes, bodyFieldNames, bodyIfGiven, matchBodyFields, withMore, carriedItems, carriedUses, actionUses, deriveEntityNames, entityCollection, opTypeName, opParams, opTypeParams, selectablePoints, pointRequires, activeArgs, entitySession, opReachable, filePointAt, opReachableAt, opReadsRecord, routeParams, routeCall, routeDirectPath, opNeedsHandle, opNeedsAction, namedActions, ownPoint, ownRoute, opActions, entityActions, entitySlots, linkFact, linkedSlotOptions, MODEL_META, PARTS_PLUGIN, partsPlugins, partsRequired, SESSION_DIALECT, SESSION_OPS, isParts, warnSessionsOff, shipsPlugin, slotCall, slotLinks, slotPoints, handlePoints, slotMedia, modelCodecs, modelRawBody, cleanSkips, entityPath, directRoute, opRequestShape, opTakes, opTypeShape, pointRequestShape, completionFacts, exampleView, exampleReach, opensUpload, exampleRequired, entityIdField, entityDataIdField, entityRecordIdField, entityOps, introOps, generatedOps, invalidRequest, entityPrimaryOp, pickExampleEntity, entityClassName, entityClassNames, entityMatchItems, entityTypeCollisions, warnEntityTypeCollisions, ungeneratedOps, warnUngeneratedOps, };
export type { ActionUse, BinarySlot, DirectRoute, EntitySession, OpShapeItem, PartsSession, SlotOptions, SlotWay, UngeneratedOp, };
