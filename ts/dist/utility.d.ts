declare function resolvePath(ctx$: any, path: string): any;
declare function isAuthActive(model: any): boolean;
declare function resolveAuthPrefix(model: any): string;
declare function isAuthSuppressed(model: any): boolean;
declare function resolveAuthIn(model: any): string;
declare function resolveAuthName(model: any): string;
declare function resolveAuthScheme(model: any): string | undefined;
declare function credentialPlacement(model: any): string;
declare function quickCredential(model: any, scope: 'top' | 'readme' | 'surface'): string;
declare function isHttpBasicAuth(model: any): boolean;
declare function resolveAuthExchange(model: any): Record<string, any> | null;
declare function loadOptional(ctx$: any, path: string): any;
declare function requirePath(ctx$: any, path: string, flags?: {
    ignore?: boolean;
}): any;
declare class SdkGenError extends Error {
    constructor(...args: any[]);
}
export { resolvePath, loadOptional, requirePath, isAuthActive, resolveAuthPrefix, resolveAuthIn, resolveAuthName, resolveAuthScheme, credentialPlacement, quickCredential, isAuthSuppressed, resolveAuthExchange, isHttpBasicAuth, SdkGenError, CONFIG_DATA_THRESHOLD, CONFIG_REPR_VALUES, isConfigData, configRepr, configReprSetting, configDefinition, configFeatures, configOff, configOptions, configPlaced, clean, rawStringLiteral, };
declare const CONFIG_DATA_THRESHOLD: number;
declare const CONFIG_REPR_VALUES: string[];
declare function isConfigData(configJson: string, repr?: string, threshold?: number): boolean;
declare function configRepr(configJson: string, repr?: string, threshold?: number): string;
declare function configReprSetting(model: any): string;
declare function clean(o: any, dropDefaults?: boolean): any;
declare function rawStringLiteral(s: string): string;
declare function configOptions(model: any): any;
declare function configDefinition(model: any, targetname?: string): {
    def: any;
    json: string;
};
declare function configFeatures(model: any, targetname?: string): any;
declare function configOff(model: any, targetname: string): Map<string, any>;
declare function configPlaced(model: any, targetname: string): boolean;
