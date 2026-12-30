"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeRefGraphql = exports.ReadmeHowtoGraphql = exports.OWN_DOCUMENT_HREF = exports.OWN_DOCUMENT = void 0;
exports.documentExample = documentExample;
exports.graphqlApi = graphqlApi;
exports.graphqlRow = graphqlRow;
exports.pathLabel = pathLabel;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const facts_1 = require("../helpers/facts");
const targetLanguage_1 = require("../helpers/targetLanguage");
const types_1 = require("../types");
const OWN_DOCUMENT = 'Send a GraphQL document of your own';
exports.OWN_DOCUMENT = OWN_DOCUMENT;
const OWN_DOCUMENT_HREF = '#' + OWN_DOCUMENT.toLowerCase().replace(/ /g, '-');
exports.OWN_DOCUMENT_HREF = OWN_DOCUMENT_HREF;
// The documents of a GraphQL API show its raw request where others show `direct()`, whose
// path and method such an API has no use for.
function graphqlApi(model) {
    return 'graphql' === (0, facts_1.fact)(model.main[types_1.KIT], 'definitionKind');
}
// What a document calls the place an entity's own endpoint has in the API.
function pathLabel(model) {
    return graphqlApi(model) ? 'GraphQL field' : 'API path';
}
// A target's example with the document that the model gives a page to show.
function documentExample(model, target, raw) {
    return raw.example({ ...(0, facts_1.fact)(model.main[types_1.KIT], 'document'), Name: model.const.Name, model, target });
}
const ReadmeHowtoGraphql = (0, component_1.cmp)(function ReadmeHowtoGraphql(props) {
    const { ctx$, target } = props;
    const raw = (0, targetLanguage_1.targetWording)(ctx$, target).graphql;
    if (null == raw) {
        return;
    }
    (0, jostraca_1.Content)(`### ${OWN_DOCUMENT}

For another selection of fields, or a field of the schema that no entity
covers:

${documentExample(ctx$.model, target, raw)}The result's \`data\` is the server's whole answer, which holds the fields of
the document under \`data\`.

`);
});
exports.ReadmeHowtoGraphql = ReadmeHowtoGraphql;
// The line of the raw request in a target's table of client methods.
function graphqlRow(model, target) {
    const raw = (0, targetLanguage_1.wordingFor)(model, target.name).graphql;
    if (null == raw || !graphqlApi(model)) {
        return '';
    }
    const [name, signature] = raw.row(model.const.Name);
    return `
| \`${name}\` | \`${signature}\` | Send a GraphQL document of your own. Its result reads as that of \`${raw.direct}\`. |`;
}
const ReadmeRefGraphql = (0, component_1.cmp)(function ReadmeRefGraphql(props) {
    const { ctx$, target } = props;
    const { model } = ctx$;
    const raw = (0, targetLanguage_1.targetWording)(ctx$, target).graphql;
    if (null == raw || !graphqlApi(model)) {
        return;
    }
    const [query, variables, ctrl] = raw.types;
    (0, jostraca_1.Content)(`#### \`${raw.signature(model.const.Name)}\`

Send a GraphQL document of your own to the API, with the headers and the
credential of the client. It reaches what the entity operations leave out,
such as another selection of fields.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`query\` | \`${query}\` | The document: a query or a mutation. |
| \`variables\` | \`${variables}\` | The values of the document's variables, by name. |
| \`ctrl\` | \`${ctrl}\` | Control options, as \`${raw.direct}\` takes them. |

**Returns:** what \`${raw.direct}\` returns. Its \`data\` is the server's whole answer,
which holds the fields of the document under \`data\`. Where the answer has an
\`errors\` list, \`ok\` is false, \`err\` is ${raw.err ??
        `the first error as the SDK's own, with a\ncode for its kind`}, and \`graphql\` is the list.

`);
});
exports.ReadmeRefGraphql = ReadmeRefGraphql;
//# sourceMappingURL=ReadmeGraphql.js.map