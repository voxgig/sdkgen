// ProjectName SDK binary feature plugin: digest - SHA-256 and SHA-512, fed
// chunk by chunk and read once as base64. MD5 is not one. Foundation has no
// SHA-2 on every platform the package builds for, so the hashes are here
// (FIPS 180-4).

import Foundation

extension BinaryPlugin {
  public static let digest: BinaryPlugin = {
    var plugin = BinaryPlugin(name: "digest")
    plugin.hasher = { algorithm in
      if algorithm == "sha-512" {
        let state = Sha512()
        return (update: { chunk in state.update(chunk) }, digest: { state.finish() })
      }
      let state = Sha256()
      return (update: { chunk in state.update(chunk) }, digest: { state.finish() })
    }
    return plugin
  }()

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

  final class Sha512 {
    private static let k: [UInt64] = [
        0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc,
        0x3956c25bf348b538, 0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118,
        0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2,
        0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694,
        0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65,
        0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
        0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4,
        0xc6e00bf33da88fc2, 0xd5a79147930aa725, 0x06ca6351e003826f, 0x142929670a0e6e70,
        0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df,
        0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b,
        0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30,
        0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
        0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8,
        0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3,
        0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
        0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b,
        0xca273eceea26619c, 0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178,
        0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
        0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c,
        0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
    ]

    private var h: [UInt64] = [
        0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
        0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179,
    ]
    private var pending: [UInt8] = []
    private var length: UInt64 = 0

    func update(_ chunk: Data) {
      pending.append(contentsOf: chunk)
      length = length &+ UInt64(chunk.count)
      var at = 0
      while 128 <= pending.count - at {
        block(at)
        at += 128
      }
      if 0 < at {
        pending.removeFirst(at)
      }
    }

    func finish() -> String {
      let bits: UInt64 = length &* 8
      pending.append(0x80)
      while pending.count % 128 != 112 {
        pending.append(0)
      }
      for _ in 0..<8 {
        pending.append(0)
      }
      for shift in stride(from: 56, through: 0, by: -8) {
        pending.append(UInt8(truncatingIfNeeded: bits >> UInt64(shift)))
      }
      var at = 0
      while at < pending.count {
        block(at)
        at += 128
      }
      pending = []
      var out: [UInt8] = []
      for word in h {
        for shift in stride(from: 56, through: 0, by: -8) {
          out.append(UInt8(truncatingIfNeeded: word >> UInt64(shift)))
        }
      }
      return Data(out).base64EncodedString()
    }

    private static func rotr(_ x: UInt64, _ n: UInt64) -> UInt64 {
      return (x >> n) | (x << (64 - n))
    }

    private func block(_ at: Int) {
      var w = [UInt64](repeating: 0, count: 80)
      for i in 0..<16 {
        var word: UInt64 = 0
        for j in 0..<8 {
          word = (word << 8) | UInt64(pending[at + 8 * i + j])
        }
        w[i] = word
      }
      for i in 16..<80 {
        let a: UInt64 = w[i - 15]
        let b: UInt64 = w[i - 2]
        let s0: UInt64 = Sha512.rotr(a, 1) ^ Sha512.rotr(a, 8) ^ (a >> 7)
        let s1: UInt64 = Sha512.rotr(b, 19) ^ Sha512.rotr(b, 61) ^ (b >> 6)
        let sum: UInt64 = w[i - 16] &+ s0
        w[i] = sum &+ w[i - 7] &+ s1
      }
      var v: [UInt64] = h
      for i in 0..<80 {
        let e: UInt64 = v[4]
        let a: UInt64 = v[0]
        let big1: UInt64 = Sha512.rotr(e, 14) ^ Sha512.rotr(e, 18) ^ Sha512.rotr(e, 41)
        let choose: UInt64 = (e & v[5]) ^ (~e & v[6])
        let part: UInt64 = v[7] &+ big1 &+ choose
        let t1: UInt64 = part &+ Sha512.k[i] &+ w[i]
        let big0: UInt64 = Sha512.rotr(a, 28) ^ Sha512.rotr(a, 34) ^ Sha512.rotr(a, 39)
        let major: UInt64 = (a & v[1]) ^ (a & v[2]) ^ (v[1] & v[2])
        let t2: UInt64 = big0 &+ major
        v = [t1 &+ t2, a, v[1], v[2], v[3] &+ t1, e, v[5], v[6]]
      }
      for i in 0..<8 {
        h[i] = h[i] &+ v[i]
      }
    }
  }
}
