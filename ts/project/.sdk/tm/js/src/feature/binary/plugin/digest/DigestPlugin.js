const { createHash } = require('node:crypto')


// Digest field algorithm names, as the platform's hash names. MD5 is not one.
const ALGORITHMS = {
  'sha-256': 'sha256',
  'sha-512': 'sha512',
}


// A hash fed chunk by chunk, read once as base64.
function hasher(algorithm) {
  const hash = createHash(ALGORITHMS[algorithm])
  return {
    update: (chunk) => { hash.update(chunk) },
    digest: () => hash.digest('base64'),
  }
}


const binaryDigest = {
  name: 'digest',
  hasher,
}


module.exports = {
  binaryDigest,
}