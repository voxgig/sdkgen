"use strict";
var __importDefault = (this && this.__importDefault) || function (mod) {
    return (mod && mod.__esModule) ? mod : { "default": mod };
};
Object.defineProperty(exports, "__esModule", { value: true });
exports.copiedFiles = copiedFiles;
const node_path_1 = __importDefault(require("node:path"));
const junk_1 = require("./junk");
const OFF = /-jostraca-off$/;
// The files a Copy of this folder with this `exclude` writes, by path within it.
function copiedFiles(ctx$, from, exclude = []) {
    const fs = ctx$.fs();
    const files = [];
    const left = (path) => exclude.some((one) => 'string' === typeof one ? one === path : path.search(one) >= 0);
    const walk = (folder) => {
        for (const name of fs.readdirSync(node_path_1.default.join(from, folder)).sort()) {
            const path = '' === folder ? name : folder + '/' + name;
            if ((0, junk_1.isJunk)(name) || OFF.test(name) || left(path))
                continue;
            if (fs.statSync(node_path_1.default.join(from, path)).isDirectory()) {
                walk(path);
            }
            else {
                files.push(path);
            }
        }
    };
    walk('');
    return files;
}
//# sourceMappingURL=copied.js.map