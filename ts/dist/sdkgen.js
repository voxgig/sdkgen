"use strict";
/* Copyright (c) 2024-2025 Richard Rodger, MIT License */
var __createBinding = (this && this.__createBinding) || (Object.create ? (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    var desc = Object.getOwnPropertyDescriptor(m, k);
    if (!desc || ("get" in desc ? !m.__esModule : desc.writable || desc.configurable)) {
      desc = { enumerable: true, get: function() { return m[k]; } };
    }
    Object.defineProperty(o, k2, desc);
}) : (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    o[k2] = m[k];
}));
var __setModuleDefault = (this && this.__setModuleDefault) || (Object.create ? (function(o, v) {
    Object.defineProperty(o, "default", { enumerable: true, value: v });
}) : function(o, v) {
    o["default"] = v;
});
var __importStar = (this && this.__importStar) || (function () {
    var ownKeys = function(o) {
        ownKeys = Object.getOwnPropertyNames || function (o) {
            var ar = [];
            for (var k in o) if (Object.prototype.hasOwnProperty.call(o, k)) ar[ar.length] = k;
            return ar;
        };
        return ownKeys(o);
    };
    return function (mod) {
        if (mod && mod.__esModule) return mod;
        var result = {};
        if (mod != null) for (var k = ownKeys(mod), i = 0; i < k.length; i++) if (k[i] !== "default") __createBinding(result, mod, k[i]);
        __setModuleDefault(result, mod);
        return result;
    };
})();
var __exportStar = (this && this.__exportStar) || function(m, exports) {
    for (var p in m) if (p !== "default" && !Object.prototype.hasOwnProperty.call(exports, p)) __createBinding(exports, m, p);
};
var __importDefault = (this && this.__importDefault) || function (mod) {
    return (mod && mod.__esModule) ? mod : { "default": mod };
};
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeErrorsValues = exports.ReadmeErrorsGraphql = exports.ReadmeErrors = exports.ReadmeQuick = exports.ReadmeInstall = exports.AgentGuideFeature = exports.AgentGuide = exports.AgentGuideTop = exports.ReadmeTop = exports.Readme = exports.TEST_CONTROL_EXCLUDE = exports.TestControl = exports.Test = exports.Feature = exports.Entity = exports.Changelog = exports.npmTrustScript = exports.PublishWorkflow = exports.Security = exports.VERSION_EXCLUDE = exports.LICENSE_EXCLUDE = exports.TargetVersion = exports.TargetLicense = exports.License = exports.Deploy = exports.Main = exports.List = exports.Slot = exports.Line = exports.Inject = exports.Fragment = exports.Copy = exports.Content = exports.File = exports.Folder = exports.Project = exports.omap = exports.deep = exports.indent = exports.template = exports.getx = exports.get = exports.vmap = exports.cmap = exports.kebabify = exports.camelify = exports.snakify = exports.each = exports.names = exports.cmp = void 0;
exports.opRequestBody = exports.opRawBody = exports.codecsUsed = exports.codecTier = exports.codecSuite = exports.codecExcludes = exports.atTier = exports.CODEC_TIERS = exports.CODEC_DIR = exports.CODECS = exports.fieldsComment = exports.bodyNote = exports.RAW_BODY = exports.pointCredentials = exports.definitionPlan = exports.hasLiveScenarios = exports.boundedFacts = exports.pointFacts = exports.liveHint = exports.resolvedFor = exports.registerComponent = exports.FeatureHook = exports.fileMethods = exports.fileEntities = exports.ReadmeEntityFiles = exports.ReadmeRefFiles = exports.ReadmeRefOptions = exports.ReadmeRefValues = exports.ReadmeRefServers = exports.ReadmeRefFieldUse = exports.pathLabel = exports.graphqlRow = exports.graphqlApi = exports.ReadmeRefGraphql = exports.ReadmeRefFeatures = exports.ReadmeRefEvents = exports.ReadmeHowtoGraphql = exports.ReadmeEntityActions = exports.ReadmeRefActions = exports.ReadmeRef = exports.explainState = exports.explainFeatureClass = exports.explainDirect = exports.ReadmeExplanation = exports.ReadmeHowto = exports.ReadmeEntity = exports.ReadmeOptions = exports.ReadmeModel = exports.ReadmeIntro = exports.errorsDirectLead = void 0;
exports.canonKey = exports.requiredOptions = exports.entitySpecMap = exports.featureOptionSpec = exports.optionTable = exports.optionSpec = exports.validateSeeds = exports.entitySpecs = exports.entityOpSpec = exports.entityDataSpec = exports.canonToSpec = exports.liveDirectDiscovery = exports.graphqlDirectSkip = exports.primaryPoint = exports.ownPointFirst = exports.pointIsGraphql = exports.pointPathKey = exports.pointTerminalParam = exports.pointPlaceholders = exports.pointSlash = exports.pointParts = exports.pointSegments = exports.optionalDeps = exports.collectDeps = exports.getMatchEntries = exports.flowSteps = exports.hasParamAncestors = exports.paramAncestors = exports.entityRelationName = exports.buildIdNames = exports.SdkGenError = exports.rawStringLiteral = exports.clean = exports.configPlaced = exports.configOptions = exports.configDefinition = exports.configReprSetting = exports.configRepr = exports.isConfigData = exports.CONFIG_REPR_VALUES = exports.CONFIG_DATA_THRESHOLD = exports.isHttpBasicAuth = exports.isAuthSuppressed = exports.credentialPlacement = exports.resolveAuthName = exports.resolveAuthIn = exports.resolveAuthPrefix = exports.isAuthActive = exports.requirePath = exports.Jostraca = void 0;
exports.warnUnsignedDigests = exports.unsignedDigests = exports.warnUngeneratedOps = exports.ungeneratedOps = exports.entityTypeCollisions = exports.entityMatchOpen = exports.entityMatchFiles = exports.entityMatchItems = exports.entityClassName = exports.pickExampleEntity = exports.entityPrimaryOp = exports.introOps = exports.entityOps = exports.entityRecordIdField = exports.entityDataIdField = exports.entityIdField = exports.opTypeShape = exports.opRequestShape = exports.directRoute = exports.entityPath = exports.cleanSkips = exports.modelCodecs = exports.slotMedia = exports.sendsData = exports.entitySlots = exports.actionUses = exports.entityActions = exports.opActions = exports.ownPoint = exports.opNeedsHandle = exports.opNeedsAction = exports.invalidRequest = exports.routeDirectPath = exports.routeCall = exports.routeParams = exports.fileContentDigest = exports.entitySession = exports.activeArgs = exports.pointSelect = exports.opReadsRecord = exports.opReachableAt = exports.opReachable = exports.opTypeParams = exports.opParams = exports.opTypeName = exports.OP_SUFFIX = exports.canonScalarKey = exports.targetWording = exports.targetLanguage = exports.JSON_LANG = void 0;
exports.liveEntity = exports.liveFlowRoutes = exports.flowRemoveChecked = exports.flowOwnIdParams = exports.flowLoadReadsRecord = exports.flowLoadRoute = exports.liveStepExamples = exports.liveRouteExamples = exports.directPoint = exports.liveQueryExamples = exports.liveArgs = exports.liveExampleIds = exports.liveIdKey = exports.liveUnrouted = exports.liveLoadComparesId = exports.liveRepeatsId = exports.liveIdentity = exports.liveFlowNeeds = exports.liveStrictNote = exports.liveStrict = exports.serverVarEnv = exports.hasServerVariables = exports.clientOptions = exports.serverVariables = exports.MCP_WRITE_OPS = exports.MCP_READ_OPS = exports.mcpTools = exports.entityCacheField = exports.typeNames = exports.safeNames = exports.omittedMembers = exports.memberNames = exports.matchTypeNames = exports.constructorNames = exports.entityNames = exports.entityOpPhrase = exports.entityItemsPhrase = exports.fact = exports.infoSecurity = exports.deriveSecurity = exports.applyFacts = exports.cdTarget = exports.readerDir = exports.envLocalAt = exports.guardModel = exports.leftWrites = exports.guardFlowSteps = exports.guardModelNames = exports.entityCollection = exports.deriveEntityNames = void 0;
exports.featureTags = exports.serverVariableOption = exports.credentialIds = exports.optionVariables = exports.optionMap = exports.clientPairs = exports.optionPairs = exports.optionPath = exports.optionLines = exports.optionDocs = exports.featureDocs = exports.activationNote = exports.targetFeatures = exports.featureApplies = exports.stationLibrary = exports.copiedFiles = exports.pluginExcludesFor = exports.pluginExcludes = exports.inactiveFeatureExcludes = exports.srcFeatureExcludes = exports.fullsetExcludes = exports.featureExcludes = exports.findFeatureSources = exports.availableFeatures = exports.featureOf = exports.sessionMatchItems = exports.slotArgsItems = exports.slotMatchItems = exports.fileExampleText = exports.fileCallItems = exports.matchExampleItems = exports.sendsId = exports.requestExampleItems = exports.requiredItems = exports.ownFetchLoad = exports.exampleValue = exports.entityName = exports.mockExample = exports.introCall = exports.idLiteral = exports.liveExcludedSummary = exports.liveExcludedLines = exports.liveDirectGetOnly = exports.liveGates = exports.liveFlowPlan = exports.liveGetOnlyReason = exports.liveGetOnly = exports.liveStepId = exports.liveFlowSteps = exports.LIVE_GETONLY_ENV = void 0;
exports.npmScriptTestSome = exports.npmScriptEnv = exports.npmScriptRm = exports.consumedTarget = exports.alongsideNote = exports.seriesList = exports.modelText = exports.GENERATOR_URL = exports.SECURITY_EMAIL = exports.PUBLISHER_URL = exports.PUBLISHER = exports.originName = exports.apiName = exports.repoInfo = exports.packageVersion = exports.envToken = exports.envName = exports.contributorList = exports.authorInfo = exports.securityContact = exports.isDefaultPublisher = exports.publisherInfo = exports.keywords = exports.nonAffiliation = exports.tomlString = exports.pkgDescription = exports.vendorCommand = exports.registryName = exports.isPublished = exports.registryNote = exports.registryState = exports.installCommand = exports.sdkName = exports.hasPackageName = exports.prefixLeadingDigit = exports.validateManifest = exports.readManifest = exports.manifestPath = exports.MANIFEST = exports.definitionNames = exports.definitionFolder = exports.definitionPath = exports.TAGS = exports.unknownTags = void 0;
exports.SdkGen = SdkGen;
exports.projectConst = projectConst;
const node_fs_1 = __importDefault(require("node:fs"));
const node_path_1 = __importDefault(require("node:path"));
const util_1 = require("@voxgig/util");
const JostracaModule = __importStar(require("jostraca"));
const aontu_1 = require("aontu");
const util_2 = require("@voxgig/util");
const utility_1 = require("./utility");
Object.defineProperty(exports, "SdkGenError", { enumerable: true, get: function () { return utility_1.SdkGenError; } });
Object.defineProperty(exports, "requirePath", { enumerable: true, get: function () { return utility_1.requirePath; } });
Object.defineProperty(exports, "isAuthActive", { enumerable: true, get: function () { return utility_1.isAuthActive; } });
Object.defineProperty(exports, "resolveAuthPrefix", { enumerable: true, get: function () { return utility_1.resolveAuthPrefix; } });
Object.defineProperty(exports, "resolveAuthIn", { enumerable: true, get: function () { return utility_1.resolveAuthIn; } });
Object.defineProperty(exports, "resolveAuthName", { enumerable: true, get: function () { return utility_1.resolveAuthName; } });
Object.defineProperty(exports, "credentialPlacement", { enumerable: true, get: function () { return utility_1.credentialPlacement; } });
Object.defineProperty(exports, "isAuthSuppressed", { enumerable: true, get: function () { return utility_1.isAuthSuppressed; } });
Object.defineProperty(exports, "isHttpBasicAuth", { enumerable: true, get: function () { return utility_1.isHttpBasicAuth; } });
Object.defineProperty(exports, "CONFIG_DATA_THRESHOLD", { enumerable: true, get: function () { return utility_1.CONFIG_DATA_THRESHOLD; } });
Object.defineProperty(exports, "CONFIG_REPR_VALUES", { enumerable: true, get: function () { return utility_1.CONFIG_REPR_VALUES; } });
Object.defineProperty(exports, "isConfigData", { enumerable: true, get: function () { return utility_1.isConfigData; } });
Object.defineProperty(exports, "configRepr", { enumerable: true, get: function () { return utility_1.configRepr; } });
Object.defineProperty(exports, "configReprSetting", { enumerable: true, get: function () { return utility_1.configReprSetting; } });
Object.defineProperty(exports, "configDefinition", { enumerable: true, get: function () { return utility_1.configDefinition; } });
Object.defineProperty(exports, "configOptions", { enumerable: true, get: function () { return utility_1.configOptions; } });
Object.defineProperty(exports, "configPlaced", { enumerable: true, get: function () { return utility_1.configPlaced; } });
Object.defineProperty(exports, "clean", { enumerable: true, get: function () { return utility_1.clean; } });
Object.defineProperty(exports, "rawStringLiteral", { enumerable: true, get: function () { return utility_1.rawStringLiteral; } });
const Main_1 = require("./cmp/Main");
Object.defineProperty(exports, "Main", { enumerable: true, get: function () { return Main_1.Main; } });
const applicability_1 = require("./helpers/applicability");
Object.defineProperty(exports, "featureApplies", { enumerable: true, get: function () { return applicability_1.featureApplies; } });
Object.defineProperty(exports, "targetFeatures", { enumerable: true, get: function () { return applicability_1.targetFeatures; } });
Object.defineProperty(exports, "featureTags", { enumerable: true, get: function () { return applicability_1.featureTags; } });
Object.defineProperty(exports, "unknownTags", { enumerable: true, get: function () { return applicability_1.unknownTags; } });
Object.defineProperty(exports, "TAGS", { enumerable: true, get: function () { return applicability_1.TAGS; } });
const ExternalTarget_1 = require("./cmp/ExternalTarget");
const placement_1 = require("./helpers/placement");
const targetguard_1 = require("./helpers/targetguard");
const apidef_1 = require("@voxgig/apidef");
const Deploy_1 = require("./cmp/Deploy");
Object.defineProperty(exports, "Deploy", { enumerable: true, get: function () { return Deploy_1.Deploy; } });
const Entity_1 = require("./cmp/Entity");
Object.defineProperty(exports, "Entity", { enumerable: true, get: function () { return Entity_1.Entity; } });
const Feature_1 = require("./cmp/Feature");
Object.defineProperty(exports, "Feature", { enumerable: true, get: function () { return Feature_1.Feature; } });
const Readme_1 = require("./cmp/Readme");
Object.defineProperty(exports, "Readme", { enumerable: true, get: function () { return Readme_1.Readme; } });
const ReadmeTop_1 = require("./cmp/ReadmeTop");
Object.defineProperty(exports, "ReadmeTop", { enumerable: true, get: function () { return ReadmeTop_1.ReadmeTop; } });
const AgentGuideTop_1 = require("./cmp/AgentGuideTop");
Object.defineProperty(exports, "AgentGuideTop", { enumerable: true, get: function () { return AgentGuideTop_1.AgentGuideTop; } });
const AgentGuide_1 = require("./cmp/AgentGuide");
Object.defineProperty(exports, "AgentGuide", { enumerable: true, get: function () { return AgentGuide_1.AgentGuide; } });
const AgentGuideFeature_1 = require("./cmp/AgentGuideFeature");
Object.defineProperty(exports, "AgentGuideFeature", { enumerable: true, get: function () { return AgentGuideFeature_1.AgentGuideFeature; } });
const License_1 = require("./cmp/License");
Object.defineProperty(exports, "License", { enumerable: true, get: function () { return License_1.License; } });
Object.defineProperty(exports, "TargetLicense", { enumerable: true, get: function () { return License_1.TargetLicense; } });
Object.defineProperty(exports, "TargetVersion", { enumerable: true, get: function () { return License_1.TargetVersion; } });
Object.defineProperty(exports, "LICENSE_EXCLUDE", { enumerable: true, get: function () { return License_1.LICENSE_EXCLUDE; } });
Object.defineProperty(exports, "VERSION_EXCLUDE", { enumerable: true, get: function () { return License_1.VERSION_EXCLUDE; } });
const Security_1 = require("./cmp/Security");
Object.defineProperty(exports, "Security", { enumerable: true, get: function () { return Security_1.Security; } });
const PublishWorkflow_1 = require("./cmp/PublishWorkflow");
Object.defineProperty(exports, "PublishWorkflow", { enumerable: true, get: function () { return PublishWorkflow_1.PublishWorkflow; } });
const npm_trust_1 = require("./admin/npm-trust");
Object.defineProperty(exports, "npmTrustScript", { enumerable: true, get: function () { return npm_trust_1.npmTrustScript; } });
const Changelog_1 = require("./cmp/Changelog");
Object.defineProperty(exports, "Changelog", { enumerable: true, get: function () { return Changelog_1.Changelog; } });
const Test_1 = require("./cmp/Test");
Object.defineProperty(exports, "Test", { enumerable: true, get: function () { return Test_1.Test; } });
const TestControl_1 = require("./cmp/TestControl");
Object.defineProperty(exports, "TestControl", { enumerable: true, get: function () { return TestControl_1.TestControl; } });
Object.defineProperty(exports, "TEST_CONTROL_EXCLUDE", { enumerable: true, get: function () { return TestControl_1.TEST_CONTROL_EXCLUDE; } });
const ReadmeInstall_1 = require("./cmp/ReadmeInstall");
Object.defineProperty(exports, "ReadmeInstall", { enumerable: true, get: function () { return ReadmeInstall_1.ReadmeInstall; } });
const ReadmeQuick_1 = require("./cmp/ReadmeQuick");
Object.defineProperty(exports, "ReadmeQuick", { enumerable: true, get: function () { return ReadmeQuick_1.ReadmeQuick; } });
const ReadmeErrors_1 = require("./cmp/ReadmeErrors");
Object.defineProperty(exports, "ReadmeErrors", { enumerable: true, get: function () { return ReadmeErrors_1.ReadmeErrors; } });
Object.defineProperty(exports, "ReadmeErrorsGraphql", { enumerable: true, get: function () { return ReadmeErrors_1.ReadmeErrorsGraphql; } });
Object.defineProperty(exports, "ReadmeErrorsValues", { enumerable: true, get: function () { return ReadmeErrors_1.ReadmeErrorsValues; } });
Object.defineProperty(exports, "errorsDirectLead", { enumerable: true, get: function () { return ReadmeErrors_1.errorsDirectLead; } });
const ReadmeIntro_1 = require("./cmp/ReadmeIntro");
Object.defineProperty(exports, "ReadmeIntro", { enumerable: true, get: function () { return ReadmeIntro_1.ReadmeIntro; } });
const ReadmeModel_1 = require("./cmp/ReadmeModel");
Object.defineProperty(exports, "ReadmeModel", { enumerable: true, get: function () { return ReadmeModel_1.ReadmeModel; } });
const ReadmeOptions_1 = require("./cmp/ReadmeOptions");
Object.defineProperty(exports, "ReadmeOptions", { enumerable: true, get: function () { return ReadmeOptions_1.ReadmeOptions; } });
const ReadmeEntity_1 = require("./cmp/ReadmeEntity");
Object.defineProperty(exports, "ReadmeEntity", { enumerable: true, get: function () { return ReadmeEntity_1.ReadmeEntity; } });
const ReadmeHowto_1 = require("./cmp/ReadmeHowto");
Object.defineProperty(exports, "ReadmeHowto", { enumerable: true, get: function () { return ReadmeHowto_1.ReadmeHowto; } });
const ReadmeExplanation_1 = require("./cmp/ReadmeExplanation");
Object.defineProperty(exports, "ReadmeExplanation", { enumerable: true, get: function () { return ReadmeExplanation_1.ReadmeExplanation; } });
Object.defineProperty(exports, "explainDirect", { enumerable: true, get: function () { return ReadmeExplanation_1.explainDirect; } });
Object.defineProperty(exports, "explainFeatureClass", { enumerable: true, get: function () { return ReadmeExplanation_1.explainFeatureClass; } });
Object.defineProperty(exports, "explainState", { enumerable: true, get: function () { return ReadmeExplanation_1.explainState; } });
const ReadmeRef_1 = require("./cmp/ReadmeRef");
Object.defineProperty(exports, "ReadmeRef", { enumerable: true, get: function () { return ReadmeRef_1.ReadmeRef; } });
const ReadmeRefActions_1 = require("./cmp/ReadmeRefActions");
Object.defineProperty(exports, "ReadmeRefActions", { enumerable: true, get: function () { return ReadmeRefActions_1.ReadmeRefActions; } });
Object.defineProperty(exports, "ReadmeEntityActions", { enumerable: true, get: function () { return ReadmeRefActions_1.ReadmeEntityActions; } });
const ReadmeRefEvents_1 = require("./cmp/ReadmeRefEvents");
Object.defineProperty(exports, "ReadmeRefEvents", { enumerable: true, get: function () { return ReadmeRefEvents_1.ReadmeRefEvents; } });
const ReadmeGraphql_1 = require("./cmp/ReadmeGraphql");
Object.defineProperty(exports, "ReadmeHowtoGraphql", { enumerable: true, get: function () { return ReadmeGraphql_1.ReadmeHowtoGraphql; } });
Object.defineProperty(exports, "ReadmeRefGraphql", { enumerable: true, get: function () { return ReadmeGraphql_1.ReadmeRefGraphql; } });
Object.defineProperty(exports, "graphqlApi", { enumerable: true, get: function () { return ReadmeGraphql_1.graphqlApi; } });
Object.defineProperty(exports, "graphqlRow", { enumerable: true, get: function () { return ReadmeGraphql_1.graphqlRow; } });
Object.defineProperty(exports, "pathLabel", { enumerable: true, get: function () { return ReadmeGraphql_1.pathLabel; } });
const ReadmeRefFeatures_1 = require("./cmp/ReadmeRefFeatures");
Object.defineProperty(exports, "ReadmeRefFeatures", { enumerable: true, get: function () { return ReadmeRefFeatures_1.ReadmeRefFeatures; } });
const ReadmeRefFieldUse_1 = require("./cmp/ReadmeRefFieldUse");
Object.defineProperty(exports, "ReadmeRefFieldUse", { enumerable: true, get: function () { return ReadmeRefFieldUse_1.ReadmeRefFieldUse; } });
const ReadmeRefServers_1 = require("./cmp/ReadmeRefServers");
Object.defineProperty(exports, "ReadmeRefServers", { enumerable: true, get: function () { return ReadmeRefServers_1.ReadmeRefServers; } });
const ReadmeRefValues_1 = require("./cmp/ReadmeRefValues");
Object.defineProperty(exports, "ReadmeRefValues", { enumerable: true, get: function () { return ReadmeRefValues_1.ReadmeRefValues; } });
const ReadmeRefOptions_1 = require("./cmp/ReadmeRefOptions");
Object.defineProperty(exports, "ReadmeRefOptions", { enumerable: true, get: function () { return ReadmeRefOptions_1.ReadmeRefOptions; } });
Object.defineProperty(exports, "optionDocs", { enumerable: true, get: function () { return ReadmeRefOptions_1.optionDocs; } });
const ReadmeFiles_1 = require("./cmp/ReadmeFiles");
Object.defineProperty(exports, "ReadmeRefFiles", { enumerable: true, get: function () { return ReadmeFiles_1.ReadmeRefFiles; } });
Object.defineProperty(exports, "ReadmeEntityFiles", { enumerable: true, get: function () { return ReadmeFiles_1.ReadmeEntityFiles; } });
Object.defineProperty(exports, "fileEntities", { enumerable: true, get: function () { return ReadmeFiles_1.fileEntities; } });
Object.defineProperty(exports, "fileMethods", { enumerable: true, get: function () { return ReadmeFiles_1.fileMethods; } });
const FeatureDocs_1 = require("./cmp/FeatureDocs");
Object.defineProperty(exports, "activationNote", { enumerable: true, get: function () { return FeatureDocs_1.activationNote; } });
Object.defineProperty(exports, "featureDocs", { enumerable: true, get: function () { return FeatureDocs_1.featureDocs; } });
const FeatureHook_1 = require("./cmp/FeatureHook");
Object.defineProperty(exports, "FeatureHook", { enumerable: true, get: function () { return FeatureHook_1.FeatureHook; } });
const Registered_1 = require("./cmp/Registered");
Object.defineProperty(exports, "registerComponent", { enumerable: true, get: function () { return Registered_1.registerComponent; } });
const resolved_1 = require("./helpers/resolved");
Object.defineProperty(exports, "resolvedFor", { enumerable: true, get: function () { return resolved_1.resolvedFor; } });
Object.defineProperty(exports, "liveHint", { enumerable: true, get: function () { return resolved_1.liveHint; } });
Object.defineProperty(exports, "pointFacts", { enumerable: true, get: function () { return resolved_1.pointFacts; } });
Object.defineProperty(exports, "boundedFacts", { enumerable: true, get: function () { return resolved_1.boundedFacts; } });
Object.defineProperty(exports, "hasLiveScenarios", { enumerable: true, get: function () { return resolved_1.hasLiveScenarios; } });
const definitionPlan_1 = require("./helpers/definitionPlan");
Object.defineProperty(exports, "definitionPlan", { enumerable: true, get: function () { return definitionPlan_1.definitionPlan; } });
Object.defineProperty(exports, "pointCredentials", { enumerable: true, get: function () { return definitionPlan_1.pointCredentials; } });
const media_1 = require("./helpers/media");
Object.defineProperty(exports, "RAW_BODY", { enumerable: true, get: function () { return media_1.RAW_BODY; } });
Object.defineProperty(exports, "bodyNote", { enumerable: true, get: function () { return media_1.bodyNote; } });
Object.defineProperty(exports, "fieldsComment", { enumerable: true, get: function () { return media_1.fieldsComment; } });
Object.defineProperty(exports, "opRawBody", { enumerable: true, get: function () { return media_1.opRawBody; } });
Object.defineProperty(exports, "opRequestBody", { enumerable: true, get: function () { return media_1.opRequestBody; } });
const codec_1 = require("./helpers/codec");
Object.defineProperty(exports, "CODECS", { enumerable: true, get: function () { return codec_1.CODECS; } });
Object.defineProperty(exports, "CODEC_DIR", { enumerable: true, get: function () { return codec_1.CODEC_DIR; } });
Object.defineProperty(exports, "CODEC_TIERS", { enumerable: true, get: function () { return codec_1.CODEC_TIERS; } });
Object.defineProperty(exports, "atTier", { enumerable: true, get: function () { return codec_1.atTier; } });
Object.defineProperty(exports, "codecExcludes", { enumerable: true, get: function () { return codec_1.codecExcludes; } });
Object.defineProperty(exports, "codecSuite", { enumerable: true, get: function () { return codec_1.codecSuite; } });
Object.defineProperty(exports, "codecTier", { enumerable: true, get: function () { return codec_1.codecTier; } });
Object.defineProperty(exports, "codecsUsed", { enumerable: true, get: function () { return codec_1.codecsUsed; } });
const copied_1 = require("./helpers/copied");
Object.defineProperty(exports, "copiedFiles", { enumerable: true, get: function () { return copied_1.copiedFiles; } });
const buildIdNames_1 = require("./helpers/buildIdNames");
Object.defineProperty(exports, "buildIdNames", { enumerable: true, get: function () { return buildIdNames_1.buildIdNames; } });
Object.defineProperty(exports, "entityRelationName", { enumerable: true, get: function () { return buildIdNames_1.entityRelationName; } });
Object.defineProperty(exports, "flowSteps", { enumerable: true, get: function () { return buildIdNames_1.flowSteps; } });
const ancestors_1 = require("./helpers/ancestors");
Object.defineProperty(exports, "paramAncestors", { enumerable: true, get: function () { return ancestors_1.paramAncestors; } });
Object.defineProperty(exports, "hasParamAncestors", { enumerable: true, get: function () { return ancestors_1.hasParamAncestors; } });
const getMatchEntries_1 = require("./helpers/getMatchEntries");
Object.defineProperty(exports, "getMatchEntries", { enumerable: true, get: function () { return getMatchEntries_1.getMatchEntries; } });
const collectDeps_1 = require("./helpers/collectDeps");
Object.defineProperty(exports, "collectDeps", { enumerable: true, get: function () { return collectDeps_1.collectDeps; } });
Object.defineProperty(exports, "optionalDeps", { enumerable: true, get: function () { return collectDeps_1.optionalDeps; } });
const modelNames_1 = require("./helpers/modelNames");
Object.defineProperty(exports, "guardModelNames", { enumerable: true, get: function () { return modelNames_1.guardModelNames; } });
const security_1 = require("./helpers/security");
Object.defineProperty(exports, "deriveSecurity", { enumerable: true, get: function () { return security_1.deriveSecurity; } });
Object.defineProperty(exports, "infoSecurity", { enumerable: true, get: function () { return security_1.infoSecurity; } });
const flowGuard_1 = require("./helpers/flowGuard");
Object.defineProperty(exports, "guardFlowSteps", { enumerable: true, get: function () { return flowGuard_1.guardFlowSteps; } });
Object.defineProperty(exports, "leftWrites", { enumerable: true, get: function () { return flowGuard_1.leftWrites; } });
const guardModel_1 = require("./helpers/guardModel");
Object.defineProperty(exports, "guardModel", { enumerable: true, get: function () { return guardModel_1.guardModel; } });
const readerdir_1 = require("./helpers/readerdir");
Object.defineProperty(exports, "cdTarget", { enumerable: true, get: function () { return readerdir_1.cdTarget; } });
Object.defineProperty(exports, "envLocalAt", { enumerable: true, get: function () { return readerdir_1.envLocalAt; } });
Object.defineProperty(exports, "readerDir", { enumerable: true, get: function () { return readerdir_1.readerDir; } });
const facts_1 = require("./helpers/facts");
Object.defineProperty(exports, "applyFacts", { enumerable: true, get: function () { return facts_1.applyFacts; } });
Object.defineProperty(exports, "fact", { enumerable: true, get: function () { return facts_1.fact; } });
Object.defineProperty(exports, "unsignedDigests", { enumerable: true, get: function () { return facts_1.unsignedDigests; } });
Object.defineProperty(exports, "warnUnsignedDigests", { enumerable: true, get: function () { return facts_1.warnUnsignedDigests; } });
const doccheck_1 = require("./helpers/doccheck");
const targetrun_1 = require("./helpers/targetrun");
const generated_1 = require("./helpers/generated");
const component_1 = require("./helpers/component");
const canonType_1 = require("./helpers/canonType");
Object.defineProperty(exports, "canonKey", { enumerable: true, get: function () { return canonType_1.canonKey; } });
Object.defineProperty(exports, "canonScalarKey", { enumerable: true, get: function () { return canonType_1.canonScalarKey; } });
const language_1 = require("./helpers/language");
Object.defineProperty(exports, "JSON_LANG", { enumerable: true, get: function () { return language_1.JSON_LANG; } });
const targetLanguage_1 = require("./helpers/targetLanguage");
Object.defineProperty(exports, "targetLanguage", { enumerable: true, get: function () { return targetLanguage_1.targetLanguage; } });
Object.defineProperty(exports, "targetWording", { enumerable: true, get: function () { return targetLanguage_1.targetWording; } });
const canonSpec_1 = require("./helpers/canonSpec");
Object.defineProperty(exports, "canonToSpec", { enumerable: true, get: function () { return canonSpec_1.canonToSpec; } });
Object.defineProperty(exports, "entityDataSpec", { enumerable: true, get: function () { return canonSpec_1.entityDataSpec; } });
Object.defineProperty(exports, "entityOpSpec", { enumerable: true, get: function () { return canonSpec_1.entityOpSpec; } });
Object.defineProperty(exports, "entitySpecs", { enumerable: true, get: function () { return canonSpec_1.entitySpecs; } });
Object.defineProperty(exports, "validateSeeds", { enumerable: true, get: function () { return canonSpec_1.validateSeeds; } });
const optspec_1 = require("./helpers/optspec");
Object.defineProperty(exports, "optionSpec", { enumerable: true, get: function () { return optspec_1.optionSpec; } });
Object.defineProperty(exports, "optionTable", { enumerable: true, get: function () { return optspec_1.optionTable; } });
Object.defineProperty(exports, "featureOptionSpec", { enumerable: true, get: function () { return optspec_1.featureOptionSpec; } });
Object.defineProperty(exports, "entitySpecMap", { enumerable: true, get: function () { return optspec_1.entitySpecMap; } });
Object.defineProperty(exports, "requiredOptions", { enumerable: true, get: function () { return optspec_1.requiredOptions; } });
const fileFlow_1 = require("./helpers/fileFlow");
Object.defineProperty(exports, "fileContentDigest", { enumerable: true, get: function () { return fileFlow_1.fileContentDigest; } });
const opShape_1 = require("./helpers/opShape");
Object.defineProperty(exports, "OP_SUFFIX", { enumerable: true, get: function () { return opShape_1.OP_SUFFIX; } });
Object.defineProperty(exports, "opTypeName", { enumerable: true, get: function () { return opShape_1.opTypeName; } });
Object.defineProperty(exports, "opParams", { enumerable: true, get: function () { return opShape_1.opParams; } });
Object.defineProperty(exports, "opTypeParams", { enumerable: true, get: function () { return opShape_1.opTypeParams; } });
Object.defineProperty(exports, "activeArgs", { enumerable: true, get: function () { return opShape_1.activeArgs; } });
Object.defineProperty(exports, "entitySession", { enumerable: true, get: function () { return opShape_1.entitySession; } });
Object.defineProperty(exports, "opReachable", { enumerable: true, get: function () { return opShape_1.opReachable; } });
Object.defineProperty(exports, "opReachableAt", { enumerable: true, get: function () { return opShape_1.opReachableAt; } });
Object.defineProperty(exports, "opReadsRecord", { enumerable: true, get: function () { return opShape_1.opReadsRecord; } });
Object.defineProperty(exports, "opNeedsAction", { enumerable: true, get: function () { return opShape_1.opNeedsAction; } });
Object.defineProperty(exports, "opNeedsHandle", { enumerable: true, get: function () { return opShape_1.opNeedsHandle; } });
Object.defineProperty(exports, "ownPoint", { enumerable: true, get: function () { return opShape_1.ownPoint; } });
Object.defineProperty(exports, "opActions", { enumerable: true, get: function () { return opShape_1.opActions; } });
Object.defineProperty(exports, "actionUses", { enumerable: true, get: function () { return opShape_1.actionUses; } });
Object.defineProperty(exports, "entityActions", { enumerable: true, get: function () { return opShape_1.entityActions; } });
Object.defineProperty(exports, "entitySlots", { enumerable: true, get: function () { return opShape_1.entitySlots; } });
Object.defineProperty(exports, "sendsData", { enumerable: true, get: function () { return opShape_1.sendsData; } });
Object.defineProperty(exports, "slotMedia", { enumerable: true, get: function () { return opShape_1.slotMedia; } });
Object.defineProperty(exports, "modelCodecs", { enumerable: true, get: function () { return opShape_1.modelCodecs; } });
Object.defineProperty(exports, "cleanSkips", { enumerable: true, get: function () { return opShape_1.cleanSkips; } });
Object.defineProperty(exports, "entityPath", { enumerable: true, get: function () { return opShape_1.entityPath; } });
Object.defineProperty(exports, "directRoute", { enumerable: true, get: function () { return opShape_1.directRoute; } });
Object.defineProperty(exports, "opRequestShape", { enumerable: true, get: function () { return opShape_1.opRequestShape; } });
Object.defineProperty(exports, "opTypeShape", { enumerable: true, get: function () { return opShape_1.opTypeShape; } });
Object.defineProperty(exports, "entityIdField", { enumerable: true, get: function () { return opShape_1.entityIdField; } });
Object.defineProperty(exports, "entityDataIdField", { enumerable: true, get: function () { return opShape_1.entityDataIdField; } });
Object.defineProperty(exports, "entityRecordIdField", { enumerable: true, get: function () { return opShape_1.entityRecordIdField; } });
Object.defineProperty(exports, "entityOps", { enumerable: true, get: function () { return opShape_1.entityOps; } });
Object.defineProperty(exports, "introOps", { enumerable: true, get: function () { return opShape_1.introOps; } });
Object.defineProperty(exports, "invalidRequest", { enumerable: true, get: function () { return opShape_1.invalidRequest; } });
Object.defineProperty(exports, "entityPrimaryOp", { enumerable: true, get: function () { return opShape_1.entityPrimaryOp; } });
Object.defineProperty(exports, "pickExampleEntity", { enumerable: true, get: function () { return opShape_1.pickExampleEntity; } });
Object.defineProperty(exports, "entityClassName", { enumerable: true, get: function () { return opShape_1.entityClassName; } });
Object.defineProperty(exports, "entityMatchItems", { enumerable: true, get: function () { return opShape_1.entityMatchItems; } });
Object.defineProperty(exports, "entityMatchFiles", { enumerable: true, get: function () { return opShape_1.entityMatchFiles; } });
Object.defineProperty(exports, "entityMatchOpen", { enumerable: true, get: function () { return opShape_1.entityMatchOpen; } });
Object.defineProperty(exports, "entityTypeCollisions", { enumerable: true, get: function () { return opShape_1.entityTypeCollisions; } });
Object.defineProperty(exports, "ungeneratedOps", { enumerable: true, get: function () { return opShape_1.ungeneratedOps; } });
Object.defineProperty(exports, "warnUngeneratedOps", { enumerable: true, get: function () { return opShape_1.warnUngeneratedOps; } });
Object.defineProperty(exports, "deriveEntityNames", { enumerable: true, get: function () { return opShape_1.deriveEntityNames; } });
Object.defineProperty(exports, "entityCollection", { enumerable: true, get: function () { return opShape_1.entityCollection; } });
Object.defineProperty(exports, "routeParams", { enumerable: true, get: function () { return opShape_1.routeParams; } });
Object.defineProperty(exports, "routeCall", { enumerable: true, get: function () { return opShape_1.routeCall; } });
Object.defineProperty(exports, "routeDirectPath", { enumerable: true, get: function () { return opShape_1.routeDirectPath; } });
const naming_1 = require("./helpers/naming");
Object.defineProperty(exports, "constructorNames", { enumerable: true, get: function () { return naming_1.constructorNames; } });
Object.defineProperty(exports, "entityItemsPhrase", { enumerable: true, get: function () { return naming_1.entityItemsPhrase; } });
Object.defineProperty(exports, "entityOpPhrase", { enumerable: true, get: function () { return naming_1.entityOpPhrase; } });
Object.defineProperty(exports, "entityCacheField", { enumerable: true, get: function () { return naming_1.entityCacheField; } });
Object.defineProperty(exports, "entityNames", { enumerable: true, get: function () { return naming_1.entityNames; } });
Object.defineProperty(exports, "matchTypeNames", { enumerable: true, get: function () { return naming_1.matchTypeNames; } });
Object.defineProperty(exports, "memberNames", { enumerable: true, get: function () { return naming_1.memberNames; } });
Object.defineProperty(exports, "prefixLeadingDigit", { enumerable: true, get: function () { return naming_1.prefixLeadingDigit; } });
Object.defineProperty(exports, "safeNames", { enumerable: true, get: function () { return naming_1.safeNames; } });
Object.defineProperty(exports, "typeNames", { enumerable: true, get: function () { return naming_1.typeNames; } });
const omitted_1 = require("./helpers/omitted");
Object.defineProperty(exports, "omittedMembers", { enumerable: true, get: function () { return omitted_1.omittedMembers; } });
const serverVars_1 = require("./helpers/serverVars");
Object.defineProperty(exports, "serverVariables", { enumerable: true, get: function () { return serverVars_1.serverVariables; } });
Object.defineProperty(exports, "hasServerVariables", { enumerable: true, get: function () { return serverVars_1.hasServerVariables; } });
Object.defineProperty(exports, "serverVarEnv", { enumerable: true, get: function () { return serverVars_1.serverVarEnv; } });
const clientOptions_1 = require("./helpers/clientOptions");
Object.defineProperty(exports, "clientOptions", { enumerable: true, get: function () { return clientOptions_1.clientOptions; } });
const optionkey_1 = require("./helpers/optionkey");
Object.defineProperty(exports, "clientPairs", { enumerable: true, get: function () { return optionkey_1.clientPairs; } });
Object.defineProperty(exports, "credentialIds", { enumerable: true, get: function () { return optionkey_1.credentialIds; } });
Object.defineProperty(exports, "optionLines", { enumerable: true, get: function () { return optionkey_1.optionLines; } });
Object.defineProperty(exports, "optionMap", { enumerable: true, get: function () { return optionkey_1.optionMap; } });
Object.defineProperty(exports, "optionPairs", { enumerable: true, get: function () { return optionkey_1.optionPairs; } });
Object.defineProperty(exports, "optionPath", { enumerable: true, get: function () { return optionkey_1.optionPath; } });
Object.defineProperty(exports, "optionVariables", { enumerable: true, get: function () { return optionkey_1.optionVariables; } });
Object.defineProperty(exports, "serverVariableOption", { enumerable: true, get: function () { return optionkey_1.serverVariableOption; } });
const mcpTools_1 = require("./helpers/mcpTools");
Object.defineProperty(exports, "mcpTools", { enumerable: true, get: function () { return mcpTools_1.mcpTools; } });
Object.defineProperty(exports, "MCP_READ_OPS", { enumerable: true, get: function () { return mcpTools_1.MCP_READ_OPS; } });
Object.defineProperty(exports, "MCP_WRITE_OPS", { enumerable: true, get: function () { return mcpTools_1.MCP_WRITE_OPS; } });
const consumer_1 = require("./helpers/consumer");
Object.defineProperty(exports, "consumedTarget", { enumerable: true, get: function () { return consumer_1.consumedTarget; } });
const opExample_1 = require("./helpers/opExample");
Object.defineProperty(exports, "idLiteral", { enumerable: true, get: function () { return opExample_1.idLiteral; } });
Object.defineProperty(exports, "introCall", { enumerable: true, get: function () { return opExample_1.introCall; } });
Object.defineProperty(exports, "mockExample", { enumerable: true, get: function () { return opExample_1.mockExample; } });
Object.defineProperty(exports, "requiredItems", { enumerable: true, get: function () { return opExample_1.requiredItems; } });
Object.defineProperty(exports, "requestExampleItems", { enumerable: true, get: function () { return opExample_1.requestExampleItems; } });
Object.defineProperty(exports, "sendsId", { enumerable: true, get: function () { return opExample_1.sendsId; } });
Object.defineProperty(exports, "matchExampleItems", { enumerable: true, get: function () { return opExample_1.matchExampleItems; } });
Object.defineProperty(exports, "fileCallItems", { enumerable: true, get: function () { return opExample_1.fileCallItems; } });
Object.defineProperty(exports, "slotMatchItems", { enumerable: true, get: function () { return opExample_1.slotMatchItems; } });
Object.defineProperty(exports, "slotArgsItems", { enumerable: true, get: function () { return opExample_1.slotArgsItems; } });
Object.defineProperty(exports, "sessionMatchItems", { enumerable: true, get: function () { return opExample_1.sessionMatchItems; } });
Object.defineProperty(exports, "fileExampleText", { enumerable: true, get: function () { return opExample_1.fileExampleText; } });
const exampleCall_1 = require("./helpers/exampleCall");
Object.defineProperty(exports, "entityName", { enumerable: true, get: function () { return exampleCall_1.entityName; } });
Object.defineProperty(exports, "exampleValue", { enumerable: true, get: function () { return exampleCall_1.exampleValue; } });
Object.defineProperty(exports, "ownFetchLoad", { enumerable: true, get: function () { return exampleCall_1.ownFetchLoad; } });
const testPolicy_1 = require("./helpers/testPolicy");
Object.defineProperty(exports, "liveStrict", { enumerable: true, get: function () { return testPolicy_1.liveStrict; } });
Object.defineProperty(exports, "liveStrictNote", { enumerable: true, get: function () { return testPolicy_1.liveStrictNote; } });
Object.defineProperty(exports, "liveFlowNeeds", { enumerable: true, get: function () { return testPolicy_1.liveFlowNeeds; } });
Object.defineProperty(exports, "liveIdentity", { enumerable: true, get: function () { return testPolicy_1.liveIdentity; } });
Object.defineProperty(exports, "liveRepeatsId", { enumerable: true, get: function () { return testPolicy_1.liveRepeatsId; } });
Object.defineProperty(exports, "liveLoadComparesId", { enumerable: true, get: function () { return testPolicy_1.liveLoadComparesId; } });
Object.defineProperty(exports, "liveUnrouted", { enumerable: true, get: function () { return testPolicy_1.liveUnrouted; } });
Object.defineProperty(exports, "liveIdKey", { enumerable: true, get: function () { return testPolicy_1.liveIdKey; } });
Object.defineProperty(exports, "liveExampleIds", { enumerable: true, get: function () { return testPolicy_1.liveExampleIds; } });
Object.defineProperty(exports, "liveArgs", { enumerable: true, get: function () { return testPolicy_1.liveArgs; } });
Object.defineProperty(exports, "liveQueryExamples", { enumerable: true, get: function () { return testPolicy_1.liveQueryExamples; } });
Object.defineProperty(exports, "liveRouteExamples", { enumerable: true, get: function () { return testPolicy_1.liveRouteExamples; } });
Object.defineProperty(exports, "liveStepExamples", { enumerable: true, get: function () { return testPolicy_1.liveStepExamples; } });
Object.defineProperty(exports, "directPoint", { enumerable: true, get: function () { return testPolicy_1.directPoint; } });
Object.defineProperty(exports, "flowLoadRoute", { enumerable: true, get: function () { return testPolicy_1.flowLoadRoute; } });
Object.defineProperty(exports, "flowLoadReadsRecord", { enumerable: true, get: function () { return testPolicy_1.flowLoadReadsRecord; } });
Object.defineProperty(exports, "flowOwnIdParams", { enumerable: true, get: function () { return testPolicy_1.flowOwnIdParams; } });
Object.defineProperty(exports, "flowRemoveChecked", { enumerable: true, get: function () { return testPolicy_1.flowRemoveChecked; } });
Object.defineProperty(exports, "liveFlowRoutes", { enumerable: true, get: function () { return testPolicy_1.liveFlowRoutes; } });
Object.defineProperty(exports, "liveEntity", { enumerable: true, get: function () { return testPolicy_1.liveEntity; } });
Object.defineProperty(exports, "LIVE_GETONLY_ENV", { enumerable: true, get: function () { return testPolicy_1.LIVE_GETONLY_ENV; } });
Object.defineProperty(exports, "liveFlowSteps", { enumerable: true, get: function () { return testPolicy_1.liveFlowSteps; } });
Object.defineProperty(exports, "liveStepId", { enumerable: true, get: function () { return testPolicy_1.liveStepId; } });
Object.defineProperty(exports, "liveGetOnly", { enumerable: true, get: function () { return testPolicy_1.liveGetOnly; } });
Object.defineProperty(exports, "liveGetOnlyReason", { enumerable: true, get: function () { return testPolicy_1.liveGetOnlyReason; } });
Object.defineProperty(exports, "liveFlowPlan", { enumerable: true, get: function () { return testPolicy_1.liveFlowPlan; } });
Object.defineProperty(exports, "liveGates", { enumerable: true, get: function () { return testPolicy_1.liveGates; } });
Object.defineProperty(exports, "liveDirectGetOnly", { enumerable: true, get: function () { return testPolicy_1.liveDirectGetOnly; } });
Object.defineProperty(exports, "liveExcludedLines", { enumerable: true, get: function () { return testPolicy_1.liveExcludedLines; } });
Object.defineProperty(exports, "liveExcludedSummary", { enumerable: true, get: function () { return testPolicy_1.liveExcludedSummary; } });
const sentArg_1 = require("./helpers/sentArg");
Object.defineProperty(exports, "pointSelect", { enumerable: true, get: function () { return sentArg_1.pointSelect; } });
const pointPath_1 = require("./helpers/pointPath");
Object.defineProperty(exports, "pointSegments", { enumerable: true, get: function () { return pointPath_1.pointSegments; } });
Object.defineProperty(exports, "pointParts", { enumerable: true, get: function () { return pointPath_1.pointParts; } });
Object.defineProperty(exports, "pointSlash", { enumerable: true, get: function () { return pointPath_1.pointSlash; } });
Object.defineProperty(exports, "pointPlaceholders", { enumerable: true, get: function () { return pointPath_1.pointPlaceholders; } });
Object.defineProperty(exports, "pointTerminalParam", { enumerable: true, get: function () { return pointPath_1.pointTerminalParam; } });
Object.defineProperty(exports, "pointPathKey", { enumerable: true, get: function () { return pointPath_1.pointPathKey; } });
const graphqlPoint_1 = require("./helpers/graphqlPoint");
Object.defineProperty(exports, "pointIsGraphql", { enumerable: true, get: function () { return graphqlPoint_1.pointIsGraphql; } });
Object.defineProperty(exports, "ownPointFirst", { enumerable: true, get: function () { return graphqlPoint_1.ownPointFirst; } });
Object.defineProperty(exports, "primaryPoint", { enumerable: true, get: function () { return graphqlPoint_1.primaryPoint; } });
Object.defineProperty(exports, "graphqlDirectSkip", { enumerable: true, get: function () { return graphqlPoint_1.graphqlDirectSkip; } });
const liveDiscovery_1 = require("./helpers/liveDiscovery");
Object.defineProperty(exports, "liveDirectDiscovery", { enumerable: true, get: function () { return liveDiscovery_1.liveDirectDiscovery; } });
const featureSource_1 = require("./helpers/featureSource");
Object.defineProperty(exports, "featureOf", { enumerable: true, get: function () { return featureSource_1.featureOf; } });
Object.defineProperty(exports, "availableFeatures", { enumerable: true, get: function () { return featureSource_1.availableFeatures; } });
Object.defineProperty(exports, "findFeatureSources", { enumerable: true, get: function () { return featureSource_1.findFeatureSources; } });
Object.defineProperty(exports, "featureExcludes", { enumerable: true, get: function () { return featureSource_1.featureExcludes; } });
Object.defineProperty(exports, "fullsetExcludes", { enumerable: true, get: function () { return featureSource_1.fullsetExcludes; } });
Object.defineProperty(exports, "srcFeatureExcludes", { enumerable: true, get: function () { return featureSource_1.srcFeatureExcludes; } });
Object.defineProperty(exports, "inactiveFeatureExcludes", { enumerable: true, get: function () { return featureSource_1.inactiveFeatureExcludes; } });
Object.defineProperty(exports, "pluginExcludes", { enumerable: true, get: function () { return featureSource_1.pluginExcludes; } });
Object.defineProperty(exports, "pluginExcludesFor", { enumerable: true, get: function () { return featureSource_1.pluginExcludesFor; } });
const station_1 = require("./helpers/station");
Object.defineProperty(exports, "stationLibrary", { enumerable: true, get: function () { return station_1.stationLibrary; } });
const definition_1 = require("./helpers/definition");
Object.defineProperty(exports, "definitionPath", { enumerable: true, get: function () { return definition_1.definitionPath; } });
Object.defineProperty(exports, "definitionFolder", { enumerable: true, get: function () { return definition_1.definitionFolder; } });
Object.defineProperty(exports, "definitionNames", { enumerable: true, get: function () { return definition_1.definitionNames; } });
const junk_1 = require("./helpers/junk");
const manifest_1 = require("./helpers/manifest");
Object.defineProperty(exports, "MANIFEST", { enumerable: true, get: function () { return manifest_1.MANIFEST; } });
Object.defineProperty(exports, "manifestPath", { enumerable: true, get: function () { return manifest_1.manifestPath; } });
Object.defineProperty(exports, "readManifest", { enumerable: true, get: function () { return manifest_1.readManifest; } });
Object.defineProperty(exports, "validateManifest", { enumerable: true, get: function () { return manifest_1.validateManifest; } });
const packageMeta_1 = require("./helpers/packageMeta");
Object.defineProperty(exports, "hasPackageName", { enumerable: true, get: function () { return packageMeta_1.hasPackageName; } });
Object.defineProperty(exports, "sdkName", { enumerable: true, get: function () { return packageMeta_1.sdkName; } });
Object.defineProperty(exports, "installCommand", { enumerable: true, get: function () { return packageMeta_1.installCommand; } });
Object.defineProperty(exports, "registryState", { enumerable: true, get: function () { return packageMeta_1.registryState; } });
Object.defineProperty(exports, "registryNote", { enumerable: true, get: function () { return packageMeta_1.registryNote; } });
Object.defineProperty(exports, "isPublished", { enumerable: true, get: function () { return packageMeta_1.isPublished; } });
Object.defineProperty(exports, "registryName", { enumerable: true, get: function () { return packageMeta_1.registryName; } });
Object.defineProperty(exports, "vendorCommand", { enumerable: true, get: function () { return packageMeta_1.vendorCommand; } });
Object.defineProperty(exports, "pkgDescription", { enumerable: true, get: function () { return packageMeta_1.pkgDescription; } });
Object.defineProperty(exports, "tomlString", { enumerable: true, get: function () { return packageMeta_1.tomlString; } });
Object.defineProperty(exports, "nonAffiliation", { enumerable: true, get: function () { return packageMeta_1.nonAffiliation; } });
Object.defineProperty(exports, "keywords", { enumerable: true, get: function () { return packageMeta_1.keywords; } });
Object.defineProperty(exports, "publisherInfo", { enumerable: true, get: function () { return packageMeta_1.publisherInfo; } });
Object.defineProperty(exports, "isDefaultPublisher", { enumerable: true, get: function () { return packageMeta_1.isDefaultPublisher; } });
Object.defineProperty(exports, "securityContact", { enumerable: true, get: function () { return packageMeta_1.securityContact; } });
Object.defineProperty(exports, "authorInfo", { enumerable: true, get: function () { return packageMeta_1.authorInfo; } });
Object.defineProperty(exports, "contributorList", { enumerable: true, get: function () { return packageMeta_1.contributorList; } });
Object.defineProperty(exports, "envName", { enumerable: true, get: function () { return packageMeta_1.envName; } });
Object.defineProperty(exports, "envToken", { enumerable: true, get: function () { return packageMeta_1.envToken; } });
Object.defineProperty(exports, "packageVersion", { enumerable: true, get: function () { return packageMeta_1.packageVersion; } });
Object.defineProperty(exports, "repoInfo", { enumerable: true, get: function () { return packageMeta_1.repoInfo; } });
Object.defineProperty(exports, "apiName", { enumerable: true, get: function () { return packageMeta_1.apiName; } });
Object.defineProperty(exports, "originName", { enumerable: true, get: function () { return packageMeta_1.originName; } });
Object.defineProperty(exports, "PUBLISHER", { enumerable: true, get: function () { return packageMeta_1.PUBLISHER; } });
Object.defineProperty(exports, "PUBLISHER_URL", { enumerable: true, get: function () { return packageMeta_1.PUBLISHER_URL; } });
Object.defineProperty(exports, "SECURITY_EMAIL", { enumerable: true, get: function () { return packageMeta_1.SECURITY_EMAIL; } });
Object.defineProperty(exports, "GENERATOR_URL", { enumerable: true, get: function () { return packageMeta_1.GENERATOR_URL; } });
const text_1 = require("./helpers/text");
Object.defineProperty(exports, "modelText", { enumerable: true, get: function () { return text_1.modelText; } });
Object.defineProperty(exports, "seriesList", { enumerable: true, get: function () { return text_1.seriesList; } });
const alongside_1 = require("./helpers/alongside");
Object.defineProperty(exports, "alongsideNote", { enumerable: true, get: function () { return alongside_1.alongsideNote; } });
const npmScripts_1 = require("./helpers/npmScripts");
Object.defineProperty(exports, "npmScriptRm", { enumerable: true, get: function () { return npmScripts_1.npmScriptRm; } });
Object.defineProperty(exports, "npmScriptEnv", { enumerable: true, get: function () { return npmScripts_1.npmScriptEnv; } });
Object.defineProperty(exports, "npmScriptTestSome", { enumerable: true, get: function () { return npmScripts_1.npmScriptTestSome; } });
const target_1 = require("./action/target");
const feature_1 = require("./action/feature");
const doctor_1 = require("./action/doctor");
const package_1 = require("./action/package");
const check_1 = require("./action/check");
const edition_1 = require("./action/edition");
// The verbs, built from the kind registry — see action/dispatch.
const dispatch_1 = require("./action/dispatch");
const kind_1 = require("./action/kind");
const resolve_1 = require("./action/resolve");
const { Jostraca } = JostracaModule;
exports.Jostraca = Jostraca;
// Keeps the define phase's tree, whose File nodes name what a run claims.
const TreeRoot = JostracaModule.cmp(function TreeRoot(props) {
    props.holder.root = props.ctx$.root;
});
function keepingTree(define, holder) {
    return async () => {
        await define();
        TreeRoot({ holder });
    };
}
// The `const` block every action's model carries, and so what an add
// substitutes into the copies it writes.
function projectConst(model) {
    const projectconst = { name: model.name };
    (0, exports.names)(projectconst, model.name);
    projectconst.year = new Date().getFullYear();
    return projectconst;
}
function modelError(path, cause, rooterrs) {
    const detail = String(cause?.msg ?? cause?.message ?? cause ?? '').trim();
    const err = new utility_1.SdkGenError('Model Error: ' + path + '\n' + detail);
    err.cause$ = [cause];
    err.rooterrs$ = rooterrs;
    // A syntax error is the user's typo, and there is nothing for them to do
    // with a stack. `why` lives on the structured entries rather than the
    // thrown wrapper, so it is read from the first of them.
    if ('syntax' === (cause?.why ?? rooterrs?.[0]?.why)) {
        err.uxmsg$ = true;
    }
    return err;
}
function SdkGen(opts) {
    const fs = opts.fs || node_fs_1.default;
    const folder = opts.folder || '../';
    const now = opts.now || (() => Date.now());
    let aontu = null;
    const jopts = {
        now,
        control: {
            dryrun: opts.dryrun
        },
        existing: {
            txt: {
                write: true,
                merge: false
            }
        },
        // No copied tree carries a maintainer's `.DS_Store` or `__pycache__` into
        // an SDK. Set here AND per call (see helpers/junk) — the actions run on
        // whatever instance their caller supplies, so neither placement covers
        // every path on its own.
        cmp: (0, junk_1.copyOpts)()
    };
    const jostraca = Jostraca(jopts);
    const pino = (0, util_1.prettyPino)('sdkgen', opts);
    const log = pino.child({ cmp: 'sdkgen' });
    async function generate(spec) {
        const start = Date.now();
        const { model, config } = spec;
        log.info({ point: 'generate-start', start, note: opts.dryrun ? '** DRY RUN **' : '' });
        log.debug({ point: 'generate-spec', spec });
        // BEFORE ANYTHING READS A NAME: the consumer's own Root.ts re-derives the
        // names per target, so only a correction made to the model itself
        // survives. A flow step whose call the runtime would refuse is switched
        // off too. See helpers/modelNames and helpers/flowGuard.
        (0, security_1.deriveSecurity)(model);
        (0, guardModel_1.guardModel)(model, log);
        // Reloaded before the targets are bound, so the binding holds the language
        // modules the reloaded components import.
        let Root = spec.root;
        if (null == Root && null != config?.root) {
            clear(config.root);
            const rootModule = require(config.root);
            Root = rootModule.Root;
        }
        (0, targetLanguage_1.bindTargets)(model, folder);
        (0, facts_1.applyFacts)(model);
        // A target that would generate an SDK broken at build or run time is a
        // named error, so no document is gated on its state; see helpers/targetguard.
        (0, targetguard_1.refuseBrokenTargets)(model);
        (0, opShape_1.warnUngeneratedOps)(model, log, (0, resolve_1.targetOrigins)(model));
        (0, facts_1.warnUnsignedDigests)(model, log);
        (0, facts_1.warnServerSets)(model, log);
        (0, facts_1.warnDroppedSets)(model, log);
        (0, facts_1.warnSetFeatures)(model, log);
        (0, facts_1.warnCredentialNames)(model, log);
        (0, facts_1.warnUnusedCredentials)(model, log);
        (0, optspec_1.warnFeatureDefaults)(model, log);
        (0, optspec_1.warnIdleRequired)(model, log);
        (0, flowGuard_1.warnLeftWrites)(model, log);
        const jopts = {
            fs: () => fs,
            folder,
            log: log.child({ cmp: 'jostraca' }),
            // apidef publishes the resolved definition on the model build's
            // context; jostraca merges `meta` into every component's ctx$, and
            // docgen is handed these same options.
            meta: { spec, apidef: (0, apidef_1.resolvedSpec)(spec.buildctx) },
            debug: opts.debug,
            existing: opts.existing,
            // Per-call, for the same reason the actions pass it: jostraca applies
            // OptionsShape to `generate`'s own options first, so its
            // `control.dryrun: false` default wins over the instance-level flag.
            control: {
                dryrun: !!opts.dryrun
            },
            // Per-call for the same reason as `control` above: an option the
            // instance carries is not reliably the one a generate sees.
            cmp: (0, junk_1.copyOpts)(),
        };
        const root = node_path_1.default.resolve(folder);
        // Generation renders from the copies in `.sdk`, not from the installed
        // generator, so an outdated copy would otherwise be used without a word.
        await warnCopies(root, model);
        const externalOverride = resolveExternalOverride(opts, log, Object.keys(model?.main?.[apidef_1.KIT]?.target || {}));
        // Snapshot the decision before preflight. In particular, do not check a
        // missing optional destination once for safety and AGAIN before writing:
        // if it appeared between those checks, the pass could write into content
        // that was never ownership-validated.
        const external = externalItems(model, root, ['target'], externalOverride)
            .map((ext) => ({ ...ext, skip: externalSkipReason(ext, fs) }));
        checkExternalFolders(external, root, fs);
        (0, facts_1.refuseRootPlan)(model, external.map((ext) => ext.name));
        // A run override moves a target for this run only, so the committed files
        // keep describing the declared layout: the Root keeps the target, and the
        // components that write the target's own files skip it.
        const declaredOut = external.filter((ext) => '' !== String(model.main[apidef_1.KIT][ext.kind]?.[ext.name]?.output?.path ?? ''));
        const relocated = external.filter((ext) => !declaredOut.includes(ext)).map((ext) => ext.name);
        warnStale(fs, log, root, external.filter((ext) => relocated.includes(ext.name)));
        const rootModel = 0 === declaredOut.length ? model : withoutExternal(model, declaredOut);
        const merged = await (0, targetrun_1.generateByTarget)({
            jostraca, jopts: { ...jopts, meta: { ...jopts.meta, relocated } },
            define: () => Root({ model: rootModel }),
            targets: Object.keys(rootModel.main?.[apidef_1.KIT]?.target ?? {}).sort()
                .filter((name) => false !== rootModel.main[apidef_1.KIT].target[name]?.active),
            folder, fs, dryrun: !!opts.dryrun,
            callsites: [true, 'debug', 'trace'].includes(opts.debug),
            each: (jres) => (0, util_2.showChanges)(jopts.log, 'generate-result', jres, node_path_1.default.dirname(process.cwd())),
        });
        for (const f of (0, doccheck_1.inputFindings)(merged.docs, folder, (path) => fs.existsSync(path), !!opts.dryrun)) {
            log.warn({ point: f.point, file: f.file, line: f.line, note: f.note });
        }
        (0, generated_1.pruneGenerated)({
            fs, log, project: root, out: root, jres: merged.jres, claims: merged.claims,
            dryrun: !!opts.dryrun, keep: relocated.map((name) => name + '/'),
        });
        // Docgen owns editions, destinations, templates, text QA and deployment.
        if (model?.main?.[apidef_1.KIT]?.doc?.active !== false && Object.values(model?.main?.[apidef_1.KIT]?.doc?.edition ?? {})
            .some((item) => item.active !== false)) {
            const docgenPath = require.resolve('@voxgig/docgen', {
                paths: [node_path_1.default.join(root, '.sdk')],
            });
            await require(docgenPath).generate({ ...jopts, folder: root, model });
        }
        for (const ext of external) {
            const gone = false === ext.target.output?.create && !fs.existsSync(ext.folder);
            if (null != ext.skip || gone) {
                log[ext.active ? 'warn' : 'info']({
                    point: 'generate-external-skip', target: ext.name, folder: ext.folder,
                    note: ext.skip ?? (ext.name + ' output folder disappeared after ' +
                        'preflight and output.create=false, not generated')
                });
                continue;
            }
            log.info({
                point: 'generate-external', target: ext.name, folder: ext.folder,
                note: ext.name + ' -> ' + ext.folder
            });
            const sdkrelpath = externalSdkRel(ext, root, log);
            const etree = {};
            const eres = await jostraca.generate({ ...jopts, folder: ext.folder }, keepingTree(() => (0, ExternalTarget_1.ExternalTarget)({
                model, target: ext.target, cmpfolder: folder,
                // How to walk BACK to the SDK project from the destination. An
                // item generating out of tree usually sits beside the SDK in a
                // known layout, and its own docs, scripts and live tests need to
                // name that path.
                sdkrelpath,
            }), etree));
            (0, util_2.showChanges)(jopts.log, 'generate-result', eres, node_path_1.default.dirname(process.cwd()));
            checkDocs(etree.root, ext.folder);
            (0, generated_1.pruneGenerated)({
                fs, log, project: root, out: ext.folder, jres: eres,
                claims: (0, generated_1.claimedFiles)(etree.root, ext.folder),
                dryrun: !!opts.dryrun,
            });
        }
        log.info({ point: 'generate-end' });
        return { ok: true, name: 'sdkgen' };
    }
    // A warning, never a failure: the text that breaks a link or a table may be
    // the spec's, which the project cannot edit.
    function checkDocs(tree, out) {
        for (const f of (0, doccheck_1.docFindings)(tree, out, (path) => fs.existsSync(path), !!opts.dryrun)) {
            log.warn({ point: f.point, file: f.file, line: f.line, note: f.note });
        }
    }
    // A warning, never a failure: a difference may be a deliberate edit, and a
    // check that cannot run must not stop a build.
    async function warnCopies(root, model) {
        const sdk = node_path_1.default.join(root, '.sdk');
        try {
            if (!fs.existsSync(node_path_1.default.join(sdk, 'model'))) {
                return;
            }
            // Compared with the values an add substituted. Generation derives its
            // own `const` later, in the project's Root.
            const lines = await (0, doctor_1.copyCheck)({
                fs: () => fs, log, folder: sdk,
                model: { ...model, const: projectConst(model) },
                url: '', jostraca, opts: { dryrun: !!opts.dryrun }, flags: {},
            });
            for (const note of lines) {
                log.warn({ point: 'generate-copies', note });
            }
        }
        catch (err) {
            log.debug({ point: 'generate-copies-unchecked', err: err?.message });
        }
    }
    async function action(args, flags) {
        const actname = args[0];
        const actionFunc = dispatch_1.ACTION_MAP[actname];
        if (null == actionFunc) {
            throw new utility_1.SdkGenError('Unknown action: ' + actname +
                ' (expected: ' + (0, dispatch_1.actionNames)().join(', ') + ')');
        }
        const ctx = resolveActionContext(flags, (0, dispatch_1.needsModel)(args));
        return await actionFunc(args, ctx);
    }
    function resolveActionContext(flags, wantmodel) {
        const { model, url } = resolveModel(false !== wantmodel);
        const ctx = {
            fs: () => fs,
            log,
            folder: '.', // The `generate` folder,
            model,
            url,
            jostraca,
            opts,
            flags: flags ?? {},
        };
        return ctx;
    }
    function resolveModel(wanted) {
        const path = './model/sdk.aontu';
        const errs = [];
        // A verb that does not act on a project (see `needsModel`) is run where
        // there is no project model, so its absence is not an error there. Its
        // PRESENCE still is compiled — an author checking a package from inside a
        // project should get the same model every other verb gets.
        if (!wanted && !fs.existsSync(path)) {
            return { model: { main: {} }, url: path };
        }
        (0, definition_1.assertMigrated)(fs, [
            path, ...Object.keys(kind_1.KINDS).map((kind) => (0, definition_1.indexPath)('.', kind))
        ]);
        if (null == aontu) {
            aontu = new aontu_1.Aontu();
        }
        const aopts = { path, errs };
        const src = fs.readFileSync(path, 'utf8');
        let model;
        try {
            model = aontu.generate(src, aopts);
        }
        catch (aerr) {
            if (true !== aerr?.aontu) {
                throw aerr;
            }
            // The structured errors are reachable after all — the thrown error
            // carries the accessor the empty array was standing in for.
            throw modelError(path, aerr, 'function' === typeof aerr.errs ? aerr.errs() : []);
        }
        if (0 < errs.length) {
            throw modelError(path, errs[0], errs);
        }
        model.const = projectConst(model);
        // The model a generate prepares, without the notices, which belong to it.
        (0, guardModel_1.guardModel)(model);
        (0, facts_1.applyFacts)(model);
        return {
            model,
            url: path,
        };
    }
    const target = {
        add: async (targets) => {
            const ctx = resolveActionContext();
            return (0, target_1.target_add)(targets, ctx);
        }
    };
    const feature = {
        add: async (features) => {
            const ctx = resolveActionContext();
            return (0, feature_1.feature_add)(features, ctx);
        }
    };
    // The third kind. sdkgen ships no docs items, so every ref here is a path
    // into a package — see action/docs.
    const edition = {
        add: async (items) => {
            const ctx = resolveActionContext();
            return (0, edition_1.edition_add)(items, ctx);
        }
    };
    // The whole-package verbs. `flags` mirrors the CLI's `--only` / `--alias`,
    // for the same reason they are `action`'s second parameter rather than
    // constructor options: they are arguments to one call.
    const packages = {
        add: async (refs, flags) => {
            const ctx = resolveActionContext(flags);
            return (0, package_1.package_add)(refs, ctx);
        },
        list: async () => {
            const ctx = resolveActionContext();
            return (0, package_1.action_package)(['package', 'list'], ctx);
        },
        update: async (names, flags) => {
            const ctx = resolveActionContext(flags);
            return (0, package_1.package_update)(names, ctx);
        },
        // Validate a package being AUTHORED — see action/check. The only verb
        // here that does not need a project model, because it does not act on a
        // project; `false` says so to `resolveActionContext`.
        check: async (refs) => {
            const ctx = resolveActionContext(undefined, false);
            return (0, check_1.cmd_package_check)(['package', 'check', ...(refs ?? [])], ctx);
        },
    };
    // Has this project's `.sdk/` drifted from the scaffold? See action/doctor.
    const check = async () => {
        const ctx = resolveActionContext();
        return (0, doctor_1.doctor)(ctx);
    };
    return {
        pino: pino,
        generate,
        action,
        check,
        edition,
        target,
        feature,
        // `package` is a reserved word in a strict-mode object shorthand, so the
        // local binding is `packages` and the PUBLIC name matches the CLI verb.
        package: packages,
    };
}
SdkGen.makeBuild = async function (opts) {
    let sdkgen = undefined;
    const config = {
        root: opts.root,
        def: opts.def || 'no-def',
        kind: 'openapi-3',
        model: opts.model ? (opts.model.folder + '/api.aontu') : 'no-model',
        meta: opts.meta || {},
    };
    let made = undefined;
    return async function build(model, build, ctx) {
        // The model build's fs and dry-run flag, so a dry run writes nothing,
        // unless makeBuild was given its own: an explicit false stays false.
        const fs = opts.fs ?? build.fs;
        const dryrun = !!(opts.dryrun ?? (build.dryrun || build.spec?.dryrun));
        if (null == sdkgen || made?.fs !== fs || made?.dryrun !== dryrun) {
            made = { fs, dryrun };
            sdkgen = SdkGen({
                ...opts,
                fs,
                dryrun,
                pino: build.log,
                debug: build.spec?.debug,
            });
        }
        return await sdkgen.generate({ model, build, config, buildctx: ctx });
    };
};
function resolveExternalOverride(opts, log, targets) {
    const { override, named } = (0, placement_1.readOverride)(opts.external, process.env.SDKGEN_EXTERNAL, targets);
    // LOUDLY. Generation writing somewhere other than the model says is
    // exactly the thing whose only previous trace was one INFO line naming a
    // resolved folder, and that cost a silent green run that emitted nothing.
    if (0 < named.length) {
        log.info({
            point: 'external-override',
            items: named.join(','),
            note: 'SDKGEN_EXTERNAL overrides the output of: ' + named.join(', '),
        });
    }
    return override;
}
// SDK targets can generate into separately owned repositories. Documentation
// editions are confined to this SDK repository and are handled by docgen.
function externalItems(model, folder, kinds, override) {
    return kinds.flatMap((kind) => {
        const items = model?.main?.[apidef_1.KIT]?.[kind] || {};
        return Object.keys(items).sort()
            .map((name) => {
            // Overrides are keyed by installed target name.
            const ov = override[name] || {};
            // A copy, so the override never writes back into the model: the
            // in-tree pass still reads it, and `target add` round-trips it to disk.
            const output = (0, placement_1.runOutput)(items[name]?.output, ov);
            return { kind, name, target: { ...items[name], output }, ov };
        })
            // AFTER the override, so it can send an item out of tree that the
            // model generates in tree. The machinery needs nothing else for that:
            // withoutExternal takes it out of the in-tree pass by kind:name, and
            // every destination guard below runs on it either way.
            .filter((t) => {
            const path = t.target.output.path;
            return null != path && '' !== path;
        })
            .map((t) => ({
            kind: t.kind,
            name: t.name,
            target: t.target,
            folder: node_path_1.default.resolve(folder, String(t.target.output.path)),
            enclosing: true === t.ov.enclosing,
            active: false !== t.target.active,
        }));
    });
}
// A target this run writes elsewhere leaves its earlier in-tree output as it was.
function warnStale(fs, log, root, moved) {
    for (const ext of moved) {
        const folder = node_path_1.default.join(root, ext.name);
        if (fs.existsSync(folder)) {
            log.warn({
                point: 'generate-external-stale', target: ext.name, folder,
                note: ext.name + '/ holds an earlier in-tree generation, and this run writes ' +
                    ext.name + ' to ' + ext.folder + ': the in-tree copy is left as it was, and is stale'
            });
        }
    }
}
function externalSkipReason(ext, fs) {
    if (!ext.active) {
        return ext.name + ' inactive, not generated';
    }
    if (false === ext.target.output?.create && !fs.existsSync(ext.folder)) {
        return ext.name + ' output folder does not exist and ' +
            'output.create=false, not generated';
    }
    return null;
}
// The `.jostraca` bookkeeping tree (meta log + a duplicate of the last
// generated output) that jostraca leaves at an output root. It is the only
// on-disk evidence that this toolchain has generated into a directory
// before, so it doubles as the OWNERSHIP MARKER: a destination carrying one
// has been generated into already, whoever set it up.
const EXTERNAL_MARKER = '.jostraca';
function checkExternalFolders(external, root, fs) {
    const claimed = {};
    for (const ext of external) {
        if (!ext.active)
            continue;
        const label = ext.kind.charAt(0).toUpperCase() + ext.kind.slice(1);
        const where = label + ' "' + ext.name + '" has output path "' +
            ext.target.output.path + '", which resolves to: ' + ext.folder +
            '\n  (SDK project: ' + root + ')';
        if (true === ext.target.output.root) {
            throw new utility_1.SdkGenError(label + ' "' + ext.name + '" declares both `output: path` and ' +
                '`output: root: true`.\n  ' + where +
                '\n  `path` generates it into another repository and `root` at the ' +
                'root of this one. Keep one.');
        }
        if (ext.folder === root || folderContains(root, ext.folder)) {
            throw new utility_1.SdkGenError('External output path is inside the SDK project.\n  ' + where +
                '\n  An item generating into the SDK project must leave `output: ' +
                'path` unset — it is then generated in-tree, as <sdk-project>/' +
                ext.name + '/.');
        }
        if (folderContains(ext.folder, root) && !ext.enclosing) {
            throw new utility_1.SdkGenError('External output path contains the SDK project.\n  ' + where +
                '\n  Generation would write this package over the directory holding ' +
                'the SDK project itself.' +
                '\n  If that is deliberate — the SDK is checked out INSIDE its own ' +
                'output folder, and regenerates it — say so at generate time with ' +
                '`enclosing: true` in the ' + ext.name + ' entry of SDKGEN_EXTERNAL ' +
                'or the `external` build option. It cannot be set in the model.');
        }
        // ACROSS KINDS, not within one: `docs` and `target` are separate
        // namespaces, so an item of each may legitimately be called `api` — and
        // pointing both at one folder is the mistake this catches.
        if (null != claimed[ext.folder]) {
            throw new utility_1.SdkGenError('External output path is already claimed by ' +
                claimed[ext.folder] + '.\n  ' + where +
                '\n  Two items generating into the same folder overwrite each ' +
                'other, in whatever order the passes run.');
        }
        claimed[ext.folder] = ext.kind + ' "' + ext.name + '"';
        if (!fs.existsSync(ext.folder))
            continue;
        if (!fs.statSync(ext.folder).isDirectory()) {
            throw new utility_1.SdkGenError('External output path is not a folder.\n  ' + where);
        }
        if (true === ext.target.output.adopt)
            continue;
        if (ext.enclosing)
            continue;
        const entries = fs.readdirSync(ext.folder)
            .map((entry) => String(entry));
        if (entries.includes(EXTERNAL_MARKER))
            continue;
        const content = entries.filter((entry) => !(0, junk_1.isNoise)(entry));
        if (0 < content.length) {
            throw new utility_1.SdkGenError('External target output folder already holds content this generator ' +
                'did not write.\n  ' + where +
                '\n  Found: ' + content.slice(0, 8).join(', ') +
                (8 < content.length ? ', ...' : '') +
                '\n  Generation OVERWRITES, so this would replace that content. ' +
                'Check the path;\n  if the folder is right, declare it: `main: kit: ' +
                'target: \'' + ext.name + '\': output: adopt: true`.');
        }
    }
}
// Is `path` inside `folder`? Both must already be resolved. Path.relative
// rather than a string prefix, so that a sibling whose name merely STARTS
// with the folder's ('/x/sdk' vs '/x/sdk-provider') is not read as nested.
function folderContains(folder, path) {
    const rel = node_path_1.default.relative(folder, path);
    return '' !== rel && !rel.startsWith('..' + node_path_1.default.sep) && '..' !== rel &&
        !node_path_1.default.isAbsolute(rel);
}
function externalSdkRel(ext, root, log) {
    const declared = String(ext.target.output?.sdkrel || '');
    if ('' !== declared)
        return declared;
    const derived = node_path_1.default.relative(ext.folder, root).split(node_path_1.default.sep).join('/');
    // Every segment that is not '..' is a real directory name on the way back
    // down to the SDK project. The LAST is the project's own folder; any
    // earlier one is a directory ABOVE it, which nothing in the model declares.
    const named = derived.split('/').filter((seg) => '..' !== seg);
    if (ext.enclosing) {
        return derived;
    }
    if (1 < named.length) {
        log.warn({
            point: 'external-sdkrel-derived', target: ext.name, sdkrel: derived,
            note: ext.name + ': path back to the SDK project derived as \'' +
                derived + '\', which names ' + (named.length - 1) +
                ' directory(s) above the SDK project that the model does not ' +
                'declare — this machine\'s layout will be committed to the ' +
                'generated files. Declare `output: sdkrel` instead.'
        });
    }
    return derived;
}
function withoutExternal(model, external) {
    const drop = new Set(external.map((e) => e.kind + ':' + e.name));
    const kit = { ...model.main[apidef_1.KIT] };
    for (const kind of new Set(external.map((e) => e.kind))) {
        const items = model?.main?.[apidef_1.KIT]?.[kind] || {};
        const kept = {};
        for (const name of Object.keys(items)) {
            if (!drop.has(kind + ':' + name)) {
                kept[name] = items[name];
            }
        }
        kit[kind] = kept;
    }
    if (Array.isArray(kit.fact?.active)) {
        kit.fact = { ...kit.fact, active: kit.fact.active.filter((name) => !drop.has('target:' + name)) };
    }
    return {
        ...model,
        main: { ...model.main, [apidef_1.KIT]: kit },
    };
}
// Adapted from https://github.com/sindresorhus/import-fresh - Thanks!
function clear(path) {
    if (null == path) {
        return;
    }
    let filePath = require.resolve(path);
    if (require.cache[filePath]) {
        const children = require.cache[filePath].children.map(child => child.id);
        // Delete module from cache
        delete require.cache[filePath];
        for (const id of children) {
            clear(id);
        }
    }
    if (require.cache[filePath] && require.cache[filePath].parent) {
        let i = require.cache[filePath].parent.children.length;
        while (i--) {
            if (require.cache[filePath].parent.children[i].id === filePath) {
                require.cache[filePath].parent.children.splice(i, 1);
            }
        }
    }
}
__exportStar(require("./legacy"), exports);
exports.cmp = component_1.cmp;
exports.names = JostracaModule.names;
exports.each = JostracaModule.each;
exports.snakify = JostracaModule.snakify;
exports.camelify = JostracaModule.camelify;
exports.kebabify = JostracaModule.kebabify;
exports.cmap = JostracaModule.cmap;
exports.vmap = JostracaModule.vmap;
exports.get = JostracaModule.get;
exports.getx = JostracaModule.getx;
exports.template = JostracaModule.template;
exports.indent = JostracaModule.indent;
exports.deep = JostracaModule.deep;
exports.omap = JostracaModule.omap;
exports.Project = JostracaModule.Project;
exports.Folder = JostracaModule.Folder;
exports.File = JostracaModule.File;
exports.Content = JostracaModule.Content;
exports.Copy = JostracaModule.Copy;
exports.Fragment = JostracaModule.Fragment;
exports.Inject = JostracaModule.Inject;
exports.Line = JostracaModule.Line;
exports.Slot = JostracaModule.Slot;
exports.List = JostracaModule.List;
//# sourceMappingURL=sdkgen.js.map