package JAVAPACKAGE.feature.binary.plugin.digest;

import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Base64;
import java.util.HexFormat;
import java.util.Map;

import JAVAPACKAGE.feature.BinaryFeature;

/** The binary feature's digest plugin: SHA-256 and SHA-512, never MD5, verify a file. */
public final class DigestPlugin implements BinaryFeature.Digests {

  public static final DigestPlugin PLUGIN = new DigestPlugin();

  // Digest field algorithm names, as the platform's hash names.
  private static final Map<String, String> ALGORITHMS =
      Map.of("sha-256", "SHA-256", "sha-512", "SHA-512");

  // The hashes that an upload in parts states, by their names in the model. SHA-1 and
  // MD5 are for an API that asks for one, and verify no file.
  private static final Map<String, String> CHECKSUMS =
      Map.of("md5", "MD5", "sha1", "SHA-1", "sha256", "SHA-256", "sha512", "SHA-512");

  private DigestPlugin() {}

  private static MessageDigest hash(String name) {
    try {
      return MessageDigest.getInstance(name);
    }
    catch (NoSuchAlgorithmException err) {
      throw new IllegalStateException(err);
    }
  }

  @Override
  public String name() {
    return "digest";
  }

  @Override
  public BinaryFeature.Hasher hasher(String algorithm) {
    MessageDigest hash = hash(ALGORITHMS.get(algorithm));
    return new BinaryFeature.Hasher() {
      public void update(byte[] buf, int off, int len) {
        hash.update(buf, off, len);
      }

      public String digest() {
        return Base64.getEncoder().encodeToString(hash.digest());
      }
    };
  }

  @Override
  public BinaryFeature.Checksum checksum(String name) {
    MessageDigest hash = hash(CHECKSUMS.get(name));
    return new BinaryFeature.Checksum() {
      public void update(byte[] buf, int off, int len) {
        hash.update(buf, off, len);
      }

      public String digest(boolean hex) {
        try {
          byte[] sum = ((MessageDigest) hash.clone()).digest();
          return hex ? HexFormat.of().formatHex(sum) : Base64.getEncoder().encodeToString(sum);
        }
        catch (CloneNotSupportedException err) {
          throw new IllegalStateException(err);
        }
      }
    };
  }
}
