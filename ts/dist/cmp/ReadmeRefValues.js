"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeRefValues = void 0;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const types_1 = require("../types");
const facts_1 = require("../helpers/facts");
const opShape_1 = require("../helpers/opShape");
const ReadmeAgentSetup_1 = require("./ReadmeAgentSetup");
// What goes out for a value of a type the language has beyond JSON's own.
// `forms` pairs such a type with its JSON form, `formless` names one that has
// none, `map` what the language calls one, `direct` the raw call and `names`
// what it takes its headers from, all in the target's words.
const ReadmeRefValues = (0, component_1.cmp)(function ReadmeRefValues(props) {
    const { ctx$, target, forms, map = 'a map', formless, direct, names, body } = props;
    const { model } = ctx$;
    const entity = (0, types_1.getModelPath)(model, `main.${types_1.KIT}.entity`, { required: false }) || {};
    const raw = (0, ReadmeAgentSetup_1.hasDirect)(model, target.name);
    if (!raw && !(0, jostraca_1.each)(entity).some((ent) => 0 < (0, opShape_1.entityOps)(ent).length)) {
        return;
    }
    const deep = (0, facts_1.fact)(model.main[types_1.KIT], 'deepObject');
    const declared = [
        ...(deep.query ? ['a query parameter'] : []),
        ...(deep.field ? ['a field of a form or a multipart body'] : []),
    ].join(' or ');
    (0, jostraca_1.Content)(`
### Values a call takes

Besides values of JSON's own types, a call takes the ones below, as an
argument, as a field or inside one, and sends each in its JSON form:

| You pass | What goes out |
| --- | --- |
${forms.map(([type, form]) => `| ${type} | ${form} |`).join('\n')}

In a path or a header, a list goes out as its items with commas between them,
and ${map} as its names and values in turn. A list or ${map} inside another
goes out as its JSON text, such as \`{"a":1}\`, in a query and a cookie too.
${'' === declared ? '' : `
Where the API declares
${declared} as a \`deepObject\`,
its value goes out in brackets instead: ${map} as \`name[key]=value\`, at any
depth, and a list as \`name[]=value\` for each of its items, or as
\`name[0]=value\`, by their positions, where one of them is a list or ${map}.${!deep.query ? '' : `
In a query, a list of plain values directly under one of the names goes out as
one value, with commas: \`name[key]=a,b\`.`}
`}
A body that holds a value without a JSON form is not sent, for example
${formless}. The call fails with the code
\`request_body_encode\`, and the error names the place of the value. A value
without a text, such as a function, fails a call with the code
\`request_param_encode\` where a path, a query, a header or a cookie would
hold it.
${raw ? `
${direct} takes its headers, its query and its path parameters from
${names}.
It takes the query as text too. One of these three in another type fails the
call with the code \`request_args_invalid\`.${null == body ? '' : ' ' + body}
` : ''}
`);
});
exports.ReadmeRefValues = ReadmeRefValues;
//# sourceMappingURL=ReadmeRefValues.js.map