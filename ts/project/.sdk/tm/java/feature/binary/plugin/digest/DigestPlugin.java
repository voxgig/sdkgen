package JAVAPACKAGE.feature.binary.plugin.digest;

import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Base64;
import java.util.Map;

import JAVAPACKAGE.feature.BinaryFeature;

/** The binary feature's digest plugin: SHA-256 and SHA-512, never MD5. */
public final class DigestPlugin implements BinaryFeature.Digests {

  public static final DigestPlugin PLUGIN = new DigestPlugin();

  // Digest field algorithm names, as the platform's hash names.
  private static final Map<String, String> ALGORITHMS =
      Map.of("sha-256", "SHA-256", "sha-512", "SHA-512");

  private DigestPlugin() {}

  @Override
  public String name() {
    return "digest";
  }

  @Override
  public BinaryFeature.Hasher hasher(String algorithm) {
    MessageDigest hash;
    try {
      hash = MessageDigest.getInstance(ALGORITHMS.get(algorithm));
    }
    catch (NoSuchAlgorithmException err) {
      throw new IllegalStateException(err);
    }
    return new BinaryFeature.Hasher() {
      public void update(byte[] buf, int off, int len) {
        hash.update(buf, off, len);
      }

      public String digest() {
        return Base64.getEncoder().encodeToString(hash.digest());
      }
    };
  }
}
