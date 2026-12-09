package SCALAPACKAGE.feature.binary

import java.security.MessageDigest
import java.util.Base64
import SCALAPACKAGE.feature.{BinaryDigestPlugin, BinaryHasher}

object DigestPlugin extends BinaryDigestPlugin {

  val name: String = "digest"

  // Digest field algorithm names, as the platform's hash names. MD5 is not one.
  private val Algorithms = Map("sha-256" -> "SHA-256", "sha-512" -> "SHA-512")

  // A hash fed chunk by chunk, read once as base64.
  def hasher(algorithm: String): BinaryHasher = new BinaryHasher {
    private val md = MessageDigest.getInstance(Algorithms(algorithm))
    def update(chunk: Array[Byte]): Unit = md.update(chunk)
    def digest(): String = Base64.getEncoder.encodeToString(md.digest())
  }
}
