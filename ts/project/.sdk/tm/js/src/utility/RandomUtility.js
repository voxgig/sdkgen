
// The platform's random source as lowercase hex digits, never all zeros.
// Math.random, which a program can replace by a seeded one, stands in only
// where there is none, as in React Native.
/**
 * @param {number} count
 * @returns {string}
 */
function randomHex(count) {
  const buf = new Uint8Array(count)
  const source = globalThis.crypto
  if (source?.getRandomValues) {
    do {
      source.getRandomValues(buf)
    } while (buf.every((b) => 0 === b))
  }
  else {
    buf.forEach((_, i) => buf[i] = 1 + 255 * Math.random())
  }
  return Array.from(buf, (b) => b.toString(16).padStart(2, '0')).join('')
}


module.exports = {
  randomHex,
}
