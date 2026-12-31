import type { Content } from '../content/content.js';
import type { FileInfo } from '../types.js';
export interface Slot {
    content: Content;
    info: FileInfo;
}
type SlotKind = 'show' | 'episode' | 'incoming' | 'multipart';
export declare function slotKey(kind: SlotKind, id: string, slot: string): string;
export declare class SlotStore {
    private slots;
    put(key: string, content: Content, now?: Date): Promise<FileInfo>;
    get(key: string): Slot | undefined;
    info(key: string): FileInfo | undefined;
    delete(key: string): boolean;
    deletePrefix(prefix: string): number;
    get count(): number;
}
export {};
