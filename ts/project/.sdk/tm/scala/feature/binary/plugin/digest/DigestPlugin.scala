package SCALAPACKAGE.feature.binary

import java.security.MessageDigest
import java.util.{Base64, HexFormat}
import SCALAPACKAGE.feature.{BinaryChecksum, BinaryDigestPlugin, BinaryHasher}

object DigestPlugin extends BinaryDigestPlugin {

  val name: String = "digest"

  // Digest field algorithm names, as the platform's hash names. MD5 is not one.
  private val Algorithms = Map("sha-256" -> "SHA-256", "sha-512" -> "SHA-512")

  // The hashes that an upload in parts states, by their names in the model. SHA-1
  // and MD5 are for an API that asks for one, and verify no file.
  private val Checksums = Map("md5" -> "MD5", "sha1" -> "SHA-1", "sha256" -> "SHA-256", "sha512" -> "SHA-512")

  def hasher(algorithm: String): BinaryHasher = new BinaryHasher {
    private val md = MessageDigest.getInstance(Algorithms(algorithm))
    def update(buf: Array[Byte], off: Int, len: Int): Unit = md.update(buf, off, len)
    def digest(): String = Base64.getEncoder.encodeToString(md.digest())
  }

  def checksum(name: String): BinaryChecksum = new BinaryChecksum {
    private val md = MessageDigest.getInstance(Checksums(name))
    def update(buf: Array[Byte], off: Int, len: Int): Unit = md.update(buf, off, len)
    def digest(hex: Boolean): String = {
      val sum = md.clone().asInstanceOf[MessageDigest].digest()
      if (hex) HexFormat.of().formatHex(sum) else Base64.getEncoder.encodeToString(sum)
    }
  }
}
