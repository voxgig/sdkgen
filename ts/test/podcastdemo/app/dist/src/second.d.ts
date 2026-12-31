import { type FastifyInstance } from 'fastify';
import type { Config } from './config.js';
import { type Content } from './content/content.js';
export interface RecordedRequest {
    method: string;
    path: string;
    query: Record<string, string | string[]>;
    headers: Record<string, string | string[] | undefined>;
}
export interface SecondOrigin {
    fastify: FastifyInstance;
    requests: RecordedRequest[];
    files: Map<string, Content>;
    put(content: Content): string;
    url(path: string): string;
}
export declare function buildSecond({ logLevel, limits }: Config): SecondOrigin;
