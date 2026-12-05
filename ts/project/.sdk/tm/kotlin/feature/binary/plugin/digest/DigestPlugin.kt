package KOTLINPACKAGE.feature.binary.plugin.digest

import java.security.MessageDigest
import java.util.Base64

import KOTLINPACKAGE.feature.BinaryFeature

// Digest field algorithm names, as the platform's hash names. MD5 is not one.
private val ALGORITHMS = mapOf("sha-256" to "SHA-256", "sha-512" to "SHA-512")

/** The binary feature's digest plugin: SHA-256 and SHA-512. */
class DigestPlugin : BinaryFeature.Digests {

  override val name: String = "digest"

  override fun hasher(algorithm: String): BinaryFeature.Hasher {
    val hash = MessageDigest.getInstance(ALGORITHMS.getValue(algorithm))
    return object : BinaryFeature.Hasher {
      override fun update(buf: ByteArray, off: Int, len: Int) = hash.update(buf, off, len)

      override fun digest(): String = Base64.getEncoder().encodeToString(hash.digest())
    }
  }
}

val binaryDigest: BinaryFeature.Digests = DigestPlugin()
