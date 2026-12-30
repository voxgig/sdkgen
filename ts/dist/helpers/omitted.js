"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.omittedMembers = omittedMembers;
// The members a target's type module leaves out for their names, of which `why` says what
// is wrong. Each is logged at debug, as its type's comment names it, and one line counts them.
function omittedMembers(log, target, why) {
    let count = 0;
    return {
        skip: (typeName, name) => {
            count++;
            log?.debug?.({
                point: 'entity-types-skip-field', target, typeName, field: name,
                note: `${target}: "${name}" of ${typeName} is not in the typed model: ${why}`,
            });
        },
        report: () => {
            if (0 < count) {
                log?.info?.({
                    point: 'entity-types-skipped', target, count,
                    note: `${target}: ${count} member(s) are not in the typed model: ${why}. A comment on ` +
                        'each type names its own, and a call still takes and returns them',
                });
            }
        },
    };
}
//# sourceMappingURL=omitted.js.map