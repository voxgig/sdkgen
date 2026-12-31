import type { FastifyInstance, FastifyRequest } from 'fastify';
import type { AppContext } from './context.js';
import type { SecondOrigin } from './second.js';
import { type Intercept } from './transfer.js';
import type { StorageSession } from './types.js';
export interface StorageIntercept extends Intercept {
    forgets?(request: FastifyRequest): boolean;
}
type Session = Omit<StorageSession, 'expires' | 'offset' | 'chunks' | 'done'>;
export declare class Storage {
    private readonly ctx;
    private readonly origin;
    private readonly secret;
    constructor(ctx: AppContext, origin: SecondOrigin);
    private sign;
    link(method: 'GET' | 'PUT', key: string, type?: string): {
        url: string;
        expires_at: string;
    };
    open(session: Session): {
        url: string;
        expires_at: string;
    };
    routes(intercept?: StorageIntercept): (fastify: FastifyInstance) => Promise<void>;
    private refusal;
    private object;
    private session;
    private flaw;
    private take;
    private graph;
    private google;
}
export {};
