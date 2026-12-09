"use strict";
/* Copyright (c) 2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.fileContentDigest = fileContentDigest;
const node_crypto_1 = require("node:crypto");
// The SHA-256, as hex, of the content a file flow step describes. A generated
// test compares what it read with this, computed here from the model by the
// rule apidef states, so a target whose own rule drifts fails its flow even
// where its write and its read would agree with each other.
function fileContentDigest(content, size, seed) {
    const n = 'text' === content ? 96 : 256;
    const ks = Array.from({ length: size }, (_, i) => (seed + 7 * Math.floor(i / 2)) % n);
    const bytes = 'text' === content ?
        Buffer.from(ks.map((k) => 95 === k ? '\n' : String.fromCharCode(32 + k)).join(''), 'latin1') :
        Buffer.from(ks);
    return (0, node_crypto_1.createHash)('sha256').update(bytes).digest('hex');
}
//# sourceMappingURL=fileFlow.js.map