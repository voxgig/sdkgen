import type { Readable } from 'node:stream';
import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import type { Slot } from './store/SlotStore.js';
export interface DownloadOptions {
    ranges: boolean;
    conditional: boolean;
    disposition?: string;
    digest?: boolean;
}
export interface Download {
    status: 200 | 206 | 304 | 416;
    headers: Record<string, string>;
    start: number;
    end: number;
    body: boolean;
}
export interface DownloadEvent {
    request: FastifyRequest;
    reply: FastifyReply;
    key: string;
    slot: Slot;
    options: DownloadOptions;
    download: Download;
    stream?: Readable;
}
type Hook = (request: FastifyRequest, reply: FastifyReply) => Promise<boolean>;
export interface Intercept {
    request?: Hook;
    answer?: Hook;
    download?(event: DownloadEvent): DownloadEvent | null | Promise<DownloadEvent | null>;
}
export declare function composeIntercepts(...all: (Intercept | undefined)[]): Intercept;
export declare function addIntercept(fastify: FastifyInstance, { request: early, answer }: Intercept, only?: (request: FastifyRequest) => boolean): void;
export declare function planDownload(method: string, headers: Record<string, string | string[] | undefined>, slot: Slot, options: DownloadOptions): Download;
export declare function sendDownload(request: FastifyRequest, reply: FastifyReply, key: string, slot: Slot, options: DownloadOptions, intercept: Intercept): Promise<FastifyReply>;
export {};
