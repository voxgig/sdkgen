"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.OPTION_CONTRACT = void 0;
exports.optionContract = optionContract;
exports.optionContractNote = optionContractNote;
exports.optionContractProblem = optionContractProblem;
const applicability_1 = require("./applicability");
const resolve_1 = require("../action/resolve");
// The option table this release generates, named by the major release that
// defines it: a target declares the table it reads as `provides: { option: N }`.
const OPTION_CONTRACT = 5;
exports.OPTION_CONTRACT = OPTION_CONTRACT;
// The table a target declares it reads; an alias that declares no `provides`
// reads as its origin.
function optionContract(target) {
    const own = target?.provides;
    if (null != own && 'object' === typeof own && 0 < Object.keys(own).length) {
        return own.option;
    }
    const origin = target?.origname;
    return 'string' === typeof origin && '' !== origin && origin !== target?.name &&
        (0, resolve_1.resolvesBundled)(target, target.name) ? (0, applicability_1.shippedOption)(origin) : own?.option;
}
// What a declaration other than this release's table says; '' for this release's.
function optionContractProblem(declared) {
    return OPTION_CONTRACT === declared ? '' : true === declared ?
        'reads the option table of sdkgen 4 (`provides: { option: true }`)' :
        'number' === typeof declared ?
            'declares the option table of sdkgen ' + declared + ' (`provides: { option: ' + declared +
                ' }`), which this release does not generate' :
            'does not declare that it reads its options through the option table ' +
                '(`provides: { option: ' + OPTION_CONTRACT + ' }`)';
}
// Why a target that does not read this release's table is refused, and how to
// fix it; '' for one that does.
function optionContractNote(name, target) {
    const what = optionContractProblem(optionContract(target));
    if ('' === what) {
        return '';
    }
    const pkg = 'string' === typeof target?.package ? target.package : '';
    const bundled = (0, resolve_1.resolvesBundled)(target, name);
    const resync = !bundled && '' !== pkg ?
        'resync it from a release of `' + pkg + '` written for sdkgen ' + OPTION_CONTRACT +
            ' (`voxgig-sdkgen package update ' + pkg + '`), or ' :
        bundled && (0, applicability_1.shipsTarget)(target?.origname || name) ?
            'resync it from this release (`voxgig-sdkgen target add ' + name + '`), or ' : '';
    return 'Target "' + name + '" ' + what + ', and this release generates the table of sdkgen ' +
        OPTION_CONTRACT + '. To generate it, ' + resync + 'port it to the table and declare ' +
        '`provides: { option: ' + OPTION_CONTRACT + ' }`: the 5.0.0 section of the upgrade ' +
        'guide (docs/how-to/upgrade-the-generator.md) lists what changed.';
}
//# sourceMappingURL=optioncontract.js.map