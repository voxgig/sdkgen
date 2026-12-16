"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.legacyWording = legacyWording;
const intro_1 = require("./intro");
const readmeErrors_1 = require("./readmeErrors");
const readmeExplanation_1 = require("./readmeExplanation");
const station_1 = require("./station");
// The rows a target name had while the generator held every target's wording.
function legacyWording(name) {
    const own = (table) => Object.prototype.hasOwnProperty.call(table, name) ? table[name] : undefined;
    return {
        errors: own(readmeErrors_1.LANGS),
        explanation: own(readmeExplanation_1.LANGS),
        station: (0, station_1.legacyStation)(name),
        intro: own(intro_1.INTRO),
    };
}
//# sourceMappingURL=wording.js.map