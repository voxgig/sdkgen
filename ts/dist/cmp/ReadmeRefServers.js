"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeRefServers = void 0;
const jostraca_1 = require("jostraca");
const apidef_1 = require("@voxgig/apidef");
const component_1 = require("../helpers/component");
const facts_1 = require("../helpers/facts");
// The servers a caller chooses between by name. One server leaves no choice.
const ReadmeRefServers = (0, component_1.cmp)(function ReadmeRefServers(props) {
    const { model } = props.ctx$;
    const servers = (0, facts_1.fact)(model.main[apidef_1.KIT], 'servers');
    if (servers.length < 2) {
        return;
    }
    const cell = (text) => '`' + String(text).replace(/\|/g, '\\|') + '`';
    (0, jostraca_1.Content)(`
### Servers

The API declares these servers. Pass a name from the table as the \`server\`
option to send each request to that server's URL. A \`base\` option wins over
it, and with neither the client uses the first server.

| Name | URL |
| --- | --- |
${servers.map((s) => '| ' + cell(s.name) + ' | ' + cell(s.url) + ' |').join('\n')}

`);
});
exports.ReadmeRefServers = ReadmeRefServers;
//# sourceMappingURL=ReadmeRefServers.js.map