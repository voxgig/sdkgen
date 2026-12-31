export declare const DEFAULT_PORT = 8903;
export declare const DEFAULT_SECOND_PORT = 8904;
export declare const DEFAULT_THIRD_PORT = 8905;
export declare const DEFAULT_TOKEN = "podcastdemo-local-token";
export declare const LOOPBACK_HOSTS: Set<string>;
export interface Limits {
    audio: number;
    artwork: number;
    transcript: number;
    sessions: number;
    sessionTtlMs: number;
    linkTtlMs: number;
    partSize: number;
}
export interface Config {
    host: string;
    port: number;
    secondPort: number;
    thirdPort: number;
    faults: boolean;
    token: string;
    logLevel: string;
    dataPath?: string;
    limits: Limits;
}
export declare function loadConfig(env?: NodeJS.ProcessEnv): Config;
