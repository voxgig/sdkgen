import { type AppContext } from '../context.js';
import type { UploadSlot } from '../types.js';
export declare const isUploadSlot: (slot: string) => slot is UploadSlot;
export interface OpenSpec {
    show_id: string;
    episode_id: string;
    size: number;
    slot?: UploadSlot;
    type?: string;
    digest?: string;
}
export declare const openBody: {
    type: string;
    required: string[];
    properties: {
        show_id: {
            type: string;
        };
        episode_id: {
            type: string;
        };
        slot: {
            type: string;
            enum: string[];
        };
        size: {
            type: string;
            minimum: number;
        };
        type: {
            type: string;
        };
        digest: {
            type: string;
        };
    };
    additionalProperties: boolean;
};
export declare function checkSpec(ctx: AppContext, spec: OpenSpec): {
    show_id: string;
    episode_id: string;
    size: number;
    slot: UploadSlot;
    type: string;
    digest?: string | undefined;
};
