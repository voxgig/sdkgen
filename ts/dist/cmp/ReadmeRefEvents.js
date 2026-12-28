"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeRefEvents = void 0;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const types_1 = require("../types");
const opShape_1 = require("../helpers/opShape");
const optionkey_1 = require("../helpers/optionkey");
const ReadmeAgentSetup_1 = require("./ReadmeAgentSetup");
// What a call gives when the server answers it with an event stream. `data`
// and `direct` are the target's own words for an entity's data and the call.
const ReadmeRefEvents = (0, component_1.cmp)(function ReadmeRefEvents(props) {
    const { ctx$, target, data, direct } = props;
    const { model } = ctx$;
    const entity = (0, types_1.getModelPath)(model, `main.${types_1.KIT}.entity`, { required: false }) || {};
    const ops = new Set((0, jostraca_1.each)(entity).flatMap((ent) => (0, opShape_1.entityOps)(ent)));
    const listed = ops.delete('list');
    const text = 0 < ops.size;
    const raw = (0, ReadmeAgentSetup_1.hasDirect)(model, target.name);
    const limit = (0, optionkey_1.optionPath)(model, 'limit.buffer');
    const transport = (0, optionkey_1.optionPath)(model, 'system.fetch');
    if (!text && !raw) {
        return;
    }
    (0, jostraca_1.Content)(`
### Event streams

A server can answer a call with an event stream, a body of the type
\`text/event-stream\`, where the API declares JSON. The call returns when the
server has ended the stream.${text ? `
An operation's entity then holds the text in its data, under \`$body\`: read it
from ${data}.${null == limit ? '' : `
A text longer than the \`${limit}\` option fails the operation with the code
\`response_too_large\`.`}` : ''}${listed ? `
A \`list\` fails with the code \`response_content_type\`, because a stream is no
list of records.` : ''}${raw ? `
${direct} gives the text as its \`data\`.` : ''}
A body that is one JSON value is read as JSON, whatever its type says.${null == transport ? '' : `
To read the events one by one, give the client a transport of your own through
the \`${transport}\` option.`}

`);
});
exports.ReadmeRefEvents = ReadmeRefEvents;
//# sourceMappingURL=ReadmeRefEvents.js.map