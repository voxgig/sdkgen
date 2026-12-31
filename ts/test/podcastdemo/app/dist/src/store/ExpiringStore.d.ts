export declare class ExpiringStore<T extends {
    expires: number;
}> {
    private readonly ended;
    private items;
    constructor(ended?: (id: string) => void);
    add(item: T): string;
    get(id: string, now?: number): T | undefined;
    count(now?: number): number;
    delete(id: string): boolean;
    deleteWhere(test: (item: T) => boolean): void;
}
