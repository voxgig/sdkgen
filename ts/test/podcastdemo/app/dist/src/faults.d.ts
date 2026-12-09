import type { FastifyInstance } from 'fastify';
import type { AppContext } from './context.js';
import type { SecondOrigin } from './second.js';
import { type Intercept } from './transfer.js';
export type Phase = 'request' | 'answer' | 'download';
interface ParamSpec {
    kind: 'int' | 'string';
    default?: number | string;
    min?: number;
    max?: number;
    oneOf?: (number | string)[];
}
interface FaultSpec {
    phase: (method: string) => Phase;
    params: Record<string, ParamSpec>;
    body?: boolean;
}
export declare const BADNAMES: Record<string, string>;
export declare const FAULTS: Record<string, FaultSpec>;
export interface Match {
    method?: string;
    path?: string;
}
export interface ArmedFault {
    id: string;
    fault: string;
    match: Match;
    count: number;
    params: Record<string, number | string>;
}
export interface FiredFault {
    id: string;
    fault: string;
    method: string;
    path: string;
}
export declare class FaultStore {
    private readonly ctx;
    private readonly second?;
    private armed;
    readonly fired: FiredFault[];
    private held;
    constructor(ctx: AppContext, second?: SecondOrigin | undefined);
    arm(body: unknown): ArmedFault;
    list(): {
        armed: ArmedFault[];
        fired: FiredFault[];
    };
    clear(): void;
    releaseHeld(): void;
    private take;
    private hold;
    private location;
    intercept(): Intercept;
    private download;
}
export declare function registerFaultRoutes(fastify: FastifyInstance, store: FaultStore): void;
export {};
