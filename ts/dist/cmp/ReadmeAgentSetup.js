"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeAgentSetup = void 0;
exports.agentPrompt = agentPrompt;
exports.hasDirect = hasDirect;
exports.hasEntityOp = hasEntityOp;
exports.returnsEntity = returnsEntity;
exports.setupItems = setupItems;
exports.titles = titles;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const types_1 = require("../types");
const facts_1 = require("../helpers/facts");
const utility_1 = require("../utility");
const packageMeta_1 = require("../helpers/packageMeta");
const opShape_1 = require("../helpers/opShape");
const text_1 = require("../helpers/text");
// Targets whose operations return their result as a plain value: lean has no
// entity layer, so there is no instance to return.
const VALUE_RESULT_ORIGINS = ['lean'];
// Targets whose client has no direct or prepare method: every lean call is an
// entity operation.
const DIRECTLESS_ORIGINS = ['lean'];
// Each target's test-mode constructor, as its README's test mode section writes it.
const TEST_CLIENT = {
    ts: (N) => N + 'SDK.test()',
    js: (N) => N + 'SDK.test()',
    py: (N) => N + 'SDK.test()',
    rb: (N) => N + 'SDK.test',
    php: (N) => N + 'SDK::test()',
    perl: (N) => N + 'SDK->test()',
    lua: () => 'sdk.test()',
    go: () => 'sdk.Test()',
    java: (N) => N + 'SDK.testSDK(null, null)',
    kotlin: (N) => N + 'SDK.testSDK(null, null)',
    scala: (N) => N + 'SDK.testSDK(null, null)',
    swift: (N) => N + 'SDK.testSDK(nil, nil)',
    csharp: (N) => N + 'SDK.TestSDK(null, null)',
    rust: () => 'test_sdk(Value::Noval, Value::Noval)',
    c: () => 'test_sdk(NULL, NULL)',
    cpp: (N) => N + 'SDK::testSDK()',
    zig: () => 'sdk.test_sdk(h.vnull(), h.vnull())',
    elixir: (N) => N + '.test()',
    clojure: () => '(api/test-sdk nil nil)',
    ocaml: () => 'Sdk_client.test ()',
};
// A target installs by its command, or from the release tag when none installs it.
function installCommandOf(model, name) {
    const cmd = (0, packageMeta_1.installCommand)(model, name);
    return '' !== cmd && ((0, packageMeta_1.isPublished)(model, name) || 'go' === (0, packageMeta_1.originName)(model, name)) ? cmd : '';
}
function installStep(model, name, tags) {
    const cmd = installCommandOf(model, name);
    return '' !== cmd ? 'install it with `' + cmd + '`' : 'install it from the release tag' + tags;
}
function testClient(model, name) {
    const client = TEST_CLIENT[(0, packageMeta_1.originName)(model, name)];
    return null == client ? 'its test-mode constructor, as its README shows'
        : '`' + client(model.const.Name) + '`';
}
function cap(s) {
    return s.charAt(0).toUpperCase() + s.slice(1);
}
function returnsEntity(model, name) {
    return !VALUE_RESULT_ORIGINS.includes((0, packageMeta_1.originName)(model, name));
}
function hasDirect(model, name) {
    return !DIRECTLESS_ORIGINS.includes((0, packageMeta_1.originName)(model, name));
}
// Whether an active entity carries an operation a test can call.
function hasEntityOp(model) {
    const entity = (0, types_1.getModelPath)(model, `main.${types_1.KIT}.entity`) || {};
    return (0, jostraca_1.each)(entity).some((e) => e && e.active !== false && 0 < (0, opShape_1.entityOps)(e).length);
}
function titles(targets) {
    return (0, text_1.seriesList)(targets.map((t) => String((0, facts_1.fact)(t, 'title'))));
}
// What an entity operation returns, in the targets named.
function resultSentence(model, targets) {
    const values = targets.filter((t) => !returnsEntity(model, t.name));
    return 0 === values.length ? 'Entity operations return the entity, not plain data.'
        : values.length === targets.length
            ? 'Entity operations return their result as a plain value, not an entity instance.'
            : 'Entity operations return the entity, not plain data, except in ' +
                (0, text_1.seriesList)(values.map((t) => String((0, facts_1.fact)(t, 'title')))) +
                ', where they return the result as a plain value.';
}
// Per target: its title, install step and test client, as the prompt and the skill state them.
function setupItems(model, targets, tags) {
    return targets.map((t) => ({
        title: (0, facts_1.fact)(t, 'title'),
        install: installStep(model, t.name, tags),
        client: testClient(model, t.name),
    }));
}
// A prompt a reader pastes into a coding agent, to set the SDK up in their own project.
function agentPrompt(model, targets) {
    const api = (0, facts_1.fact)(model.main[types_1.KIT], 'apiName').inline;
    const one = 1 === targets.length;
    const tagsUrl = (0, packageMeta_1.repoInfo)(model).tagsUrl;
    const tagged = targets.filter((t) => '' === installCommandOf(model, t.name));
    const lines = one
        ? [`Add the ${api} SDK for ${(0, facts_1.fact)(targets[0], 'title')} to this project.`,
            cap(installStep(model, targets[0].name, ' at ' + tagsUrl)) +
                `. Its test client is ${testClient(model, targets[0].name)}.`]
        : [`Add the ${api} SDK to this project, in the project's own language:`,
            ...targets.map((t) => `- ${(0, facts_1.fact)(t, 'title')}: ${installStep(model, t.name, '')}; ` +
                `the test client is ${testClient(model, t.name)}.`),
            ...(0 < tagged.length ? [`The release tags are at ${tagsUrl}.`] : [])];
    const live = (0, utility_1.isAuthActive)(model)
        ? 'Then show me how to build the live client with my API key.'
        : 'Then show me how to build the live client.';
    const first = 'Write one test that builds the test client, which answers from an ' +
        'in-memory mock with no network or credentials, ';
    const directless = targets.filter((t) => !hasDirect(model, t.name));
    const test = hasEntityOp(model)
        ? first + 'calls one entity operation and checks the result. ' +
            resultSentence(model, targets) + ' Run the test until it passes.'
        : directless.length === targets.length
            ? first + 'and checks that it is constructed: with no entity operation and no direct ' +
                'method, the SDK has no route to call. Run the test until it passes.'
            : first + "calls one route through the client's direct method and checks the result. " +
                (0 < directless.length ? 'In ' + titles(directless) + ', which ' +
                    (1 === directless.length ? 'has' : 'have') + ' no direct method, ' +
                    'the test checks only that the client is constructed. ' : '') +
                'Run the test until it passes.';
    return `\`\`\`text
${lines.join('\n')}
${(0, text_1.wrapText)(test)}
${live}
\`\`\`
`;
}
const ReadmeAgentSetup = (0, component_1.cmp)(function ReadmeAgentSetup(props) {
    const { targets } = props;
    const { model } = props.ctx$;
    if (0 === targets.length)
        return;
    (0, jostraca_1.Content)(`
## Set up with a coding agent

To add this SDK to a project with a coding agent, paste this prompt into
the agent in that project:

${agentPrompt(model, targets)}
`);
});
exports.ReadmeAgentSetup = ReadmeAgentSetup;
//# sourceMappingURL=ReadmeAgentSetup.js.map