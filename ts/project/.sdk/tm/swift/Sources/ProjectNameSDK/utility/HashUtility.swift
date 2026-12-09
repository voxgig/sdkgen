// ProjectName SDK utility: hash - SHA-256 (FIPS 180-4), fed chunk by chunk
// and read once as base64: the digest plugin's, and the fs plugin's running
// hash of a partial, which must not depend on the digest plugin.

import Foundation

// Under BinarySource, which every SDK has: the binary feature may be trimmed.
extension BinarySource {
  final class Sha256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    private var h: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]
    private var pending: [UInt8] = []
    private var length: UInt64 = 0

    func update(_ chunk: Data) {
      pending.append(contentsOf: chunk)
      length = length &+ UInt64(chunk.count)
      var at = 0
      while 64 <= pending.count - at {
        block(at)
        at += 64
      }
      if 0 < at {
        pending.removeFirst(at)
      }
    }

    // The state so far, as a hash of its own: what a partial holds is read
    // without ending the running hash.
    func copy() -> Sha256 {
      let other = Sha256()
      other.h = h
      other.pending = pending
      other.length = length
      return other
    }

    func finish() -> String {
      let bits: UInt64 = length &* 8
      pending.append(0x80)
      while pending.count % 64 != 56 {
        pending.append(0)
      }
      for shift in stride(from: 56, through: 0, by: -8) {
        pending.append(UInt8(truncatingIfNeeded: bits >> UInt64(shift)))
      }
      var at = 0
      while at < pending.count {
        block(at)
        at += 64
      }
      pending = []
      var out: [UInt8] = []
      for word in h {
        for shift in stride(from: 24, through: 0, by: -8) {
          out.append(UInt8(truncatingIfNeeded: word >> UInt32(shift)))
        }
      }
      return Data(out).base64EncodedString()
    }

    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
      return (x >> n) | (x << (32 - n))
    }

    private func block(_ at: Int) {
      var w = [UInt32](repeating: 0, count: 64)
      for i in 0..<16 {
        var word: UInt32 = 0
        for j in 0..<4 {
          word = (word << 8) | UInt32(pending[at + 4 * i + j])
        }
        w[i] = word
      }
      for i in 16..<64 {
        let a: UInt32 = w[i - 15]
        let b: UInt32 = w[i - 2]
        let s0: UInt32 = Sha256.rotr(a, 7) ^ Sha256.rotr(a, 18) ^ (a >> 3)
        let s1: UInt32 = Sha256.rotr(b, 17) ^ Sha256.rotr(b, 19) ^ (b >> 10)
        let sum: UInt32 = w[i - 16] &+ s0
        w[i] = sum &+ w[i - 7] &+ s1
      }
      var v: [UInt32] = h
      for i in 0..<64 {
        let e: UInt32 = v[4]
        let a: UInt32 = v[0]
        let big1: UInt32 = Sha256.rotr(e, 6) ^ Sha256.rotr(e, 11) ^ Sha256.rotr(e, 25)
        let choose: UInt32 = (e & v[5]) ^ (~e & v[6])
        let part: UInt32 = v[7] &+ big1 &+ choose
        let t1: UInt32 = part &+ Sha256.k[i] &+ w[i]
        let big0: UInt32 = Sha256.rotr(a, 2) ^ Sha256.rotr(a, 13) ^ Sha256.rotr(a, 22)
        let major: UInt32 = (a & v[1]) ^ (a & v[2]) ^ (v[1] & v[2])
        let t2: UInt32 = big0 &+ major
        v = [t1 &+ t2, a, v[1], v[2], v[3] &+ t1, e, v[5], v[6]]
      }
      for i in 0..<8 {
        h[i] = h[i] &+ v[i]
      }
    }
  }
}
