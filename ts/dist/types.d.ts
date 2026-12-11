import Fs from 'node:fs';
import type { JostracaResult } from 'jostraca';
import type { NpmHost } from './helpers/npm';
import { KIT, getModelPath } from '@voxgig/apidef';
type FsUtil = typeof Fs;
type NameCases = {
    name?: string;
    Name?: string;
    NAME?: string;
};
type ModelDep = {
    key$?: string;
    version?: string;
    active?: boolean;
    optional?: boolean;
    kind?: string;
    replace?: string;
    [extra: string]: any;
};
type ModelHook = {
    active?: boolean;
    [extra: string]: any;
};
type ModelFeature = NameCases & {
    active?: boolean;
    title?: string;
    version?: string;
    transport?: string;
    hook?: Record<string, ModelHook>;
    deps?: Record<string, Record<string, ModelDep>>;
    [extra: string]: any;
};
type ModelTarget = NameCases & {
    active?: boolean;
    title?: string;
    base?: string;
    module?: {
        name?: string;
        path?: string;
        package?: string;
        goversion?: string;
    };
    srcfeature?: boolean;
    output?: {
        path?: string;
        repo?: string;
        create?: boolean;
        adopt?: boolean;
        sdkrel?: string;
        root?: boolean;
    };
    phase?: Record<string, {
        active?: boolean;
    }>;
    [extra: string]: any;
};
type ModelAncestor = string | {
    kind: 'param' | 'segment' | 'query' | 'body' | 'field';
    via?: string;
    entity: string;
};
type ModelEntity = NameCases & {
    active?: boolean;
    short?: string;
    desc?: string;
    op?: Record<string, any>;
    relations?: {
        ancestors?: ModelAncestor[][];
        area?: string;
    };
    [extra: string]: any;
};
type ModelKit = {
    info?: Record<string, any>;
    config?: Record<string, any>;
    target?: Record<string, ModelTarget>;
    feature?: Record<string, ModelFeature>;
    entity?: Record<string, ModelEntity>;
    [extra: string]: any;
};
type SdkModel = NameCases & {
    origin?: string;
    const?: Record<string, any>;
    main: {
        kit?: ModelKit;
        def?: Record<string, any>;
        [extra: string]: any;
    };
    [extra: string]: any;
};
type ActionContext = {
    fs: () => FsUtil;
    log: any;
    folder: string;
    model: SdkModel;
    url: string;
    opts: any;
    jostraca: any;
    flags?: Record<string, any>;
    fetchPackage?: (pkgname: string, actx: ActionContext) => Promise<void>;
    npmHost?: NpmHost;
    copyGuarded?: boolean;
};
type ActionResult = {
    jres?: JostracaResult;
    report?: ActionReport;
};
type ActionReport = {
    ok: boolean;
    summary?: string;
    [key: string]: any;
};
export { KIT, getModelPath, };
export type { ActionContext, ActionResult, ActionReport, SdkModel, ModelKit, ModelTarget, ModelFeature, ModelEntity, ModelDep, ModelHook, };
