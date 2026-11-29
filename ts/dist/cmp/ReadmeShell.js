"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeShell = void 0;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const text_1 = require("../helpers/text");
// Names the Makefile recipes the target declares as needing a Unix shell.
const ReadmeShell = (0, component_1.cmp)(function ReadmeShell(props) {
    const { target } = props;
    const unix = Object.values(target?.make?.unix ?? {})
        .filter((name) => 'string' === typeof name);
    if (0 === unix.length)
        return;
    const names = (0, text_1.seriesList)(unix.map((name) => '`' + name + '`'));
    const recipes = 1 === unix.length ? 'recipe runs' : 'recipes run';
    (0, jostraca_1.Content)(`
### On Windows

The Makefile's ${names} ${recipes} Unix shell commands: on Windows, run
${1 === unix.length ? 'it' : 'them'} from Git Bash or WSL. Its other recipes call the toolchain
directly and run from any shell, and each one names the command it runs.
`);
});
exports.ReadmeShell = ReadmeShell;
//# sourceMappingURL=ReadmeShell.js.map