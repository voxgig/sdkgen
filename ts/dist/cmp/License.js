"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.VERSION_EXCLUDE = exports.LICENSE_EXCLUDE = exports.TargetVersion = exports.TargetLicense = exports.License = void 0;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const packageMeta_1 = require("../helpers/packageMeta");
// Root MIT LICENSE for the generated SDK repo. The copyright holder is the
// publisher (`main.kit.publisher`, Voxgig unless the model names another):
// this is an unofficial, generated SDK, so it is NOT attributed to the
// upstream API owner.
//
// THE LICENSE FILE IS THE MIT TEXT AND NOTHING ELSE. The non-affiliation note
// used to be appended after a rule, so that the licence file itself carried
// the disclosure. The cost of that was invisible from inside the repo and
// obvious from outside it: GitHub's licence detection matches the file against
// known licence texts, and the extra paragraph made every generated repo in
// the fleet report `NOASSERTION` / "Other" in its sidebar and API. An SDK
// offered to a prospect as "MIT licensed" that GitHub labels "Other" argues
// against itself.
//
// The disclosure is not lost. It leads the README, and it now has its own
// NOTICE file, which is the conventional home for exactly this and is not
// parsed as a licence.
function licenseText(model) {
    const year = (model.const && model.const.year) || new Date().getFullYear();
    return `MIT License

Copyright (c) ${year} ${(0, packageMeta_1.publisherInfo)(model).name}

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
`;
}
const License = (0, component_1.cmp)(function License(props) {
    const { ctx$ } = props;
    const { model } = ctx$;
    (0, jostraca_1.File)({ name: 'LICENSE' }, () => {
        (0, jostraca_1.Content)(licenseText(model));
    });
    (0, jostraca_1.File)({ name: 'NOTICE' }, () => {
        (0, jostraca_1.Content)(`${(0, packageMeta_1.nonAffiliation)(model)}
`);
    });
});
exports.License = License;
// A port's own LICENSE and VERSION, written at every generate: a template copied
// at add would keep the year and the version it was copied with.
const TargetLicense = (0, component_1.cmp)(function TargetLicense(props) {
    (0, jostraca_1.File)({ name: 'LICENSE' }, () => {
        (0, jostraca_1.Content)(licenseText(props.ctx$.model));
    });
});
exports.TargetLicense = TargetLicense;
const TargetVersion = (0, component_1.cmp)(function TargetVersion(props) {
    const { target, ctx$ } = props;
    (0, jostraca_1.File)({ name: 'VERSION' }, () => {
        (0, jostraca_1.Content)((0, packageMeta_1.packageVersion)(ctx$.model, target.name) + '\n');
    });
});
exports.TargetVersion = TargetVersion;
// For the port's template Copy: a copy left in `.sdk/tm` would win over these.
const LICENSE_EXCLUDE = /^LICENSE$/;
exports.LICENSE_EXCLUDE = LICENSE_EXCLUDE;
const VERSION_EXCLUDE = /^VERSION$/;
exports.VERSION_EXCLUDE = VERSION_EXCLUDE;
//# sourceMappingURL=License.js.map