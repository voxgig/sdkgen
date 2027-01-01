package KOTLINPACKAGE.feature.binary.plugin.digest

import java.security.MessageDigest
import java.util.Base64
import java.util.HexFormat

import KOTLINPACKAGE.feature.BinaryFeature

// Digest field algorithm names, as the platform's hash names. MD5 is not one.
private val ALGORITHMS = mapOf("sha-256" to "SHA-256", "sha-512" to "SHA-512")

// The hashes that an upload in parts states, by their names in the model. SHA-1
// and MD5 are for an API that asks for one, and verify no file.
private val CHECKSUMS = mapOf("md5" to "MD5", "sha1" to "SHA-1", "sha256" to "SHA-256",
  "sha512" to "SHA-512")

/** The binary feature's digest plugin: SHA-256 and SHA-512, never MD5, verify a file. */
class DigestPlugin : BinaryFeature.Digests {

  override val name: String = "digest"

  override fun hasher(algorithm: String): BinaryFeature.Hasher {
    val hash = MessageDigest.getInstance(ALGORITHMS.getValue(algorithm))
    return object : BinaryFeature.Hasher {
      override fun update(buf: ByteArray, off: Int, len: Int) = hash.update(buf, off, len)

      override fun digest(): String = Base64.getEncoder().encodeToString(hash.digest())
    }
  }

  override fun checksum(name: String): BinaryFeature.Checksum {
    val hash = MessageDigest.getInstance(CHECKSUMS.getValue(name))
    return object : BinaryFeature.Checksum {
      override fun update(buf: ByteArray, off: Int, len: Int) = hash.update(buf, off, len)

      override fun digest(hex: Boolean): String {
        val sum = (hash.clone() as MessageDigest).digest()
        return if (hex) HexFormat.of().formatHex(sum) else Base64.getEncoder().encodeToString(sum)
      }
    }
  }
}

val binaryDigest: BinaryFeature.Digests = DigestPlugin()
