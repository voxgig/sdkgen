import { createHash } from 'node:crypto'


// Digest field algorithm names, as the platform's hash names. MD5 is not one.
const ALGORITHMS: Record<string, string> = {
  'sha-256': 'sha256',
  'sha-512': 'sha512',
}


// A hash fed chunk by chunk, read once as base64.
function hasher(algorithm: string) {
  const hash = createHash(ALGORITHMS[algorithm])
  return {
    update: (chunk: Uint8Array) => { hash.update(chunk) },
    digest: (): string => hash.digest('base64'),
  }
}


// A hash that an upload in parts states, by its name in the model. SHA-1 and MD5
// are for an API that asks for one, and verify no file.
function checksum(name: string) {
  const hash = createHash(name)
  return {
    update: (chunk: Uint8Array) => { hash.update(chunk) },
    digest: (hex = false): string => hash.copy().digest(hex ? 'hex' : 'base64'),
  }
}


const binaryDigest = {
  name: 'digest',
  hasher,
  checksum,
}


export {
  binaryDigest,
}
