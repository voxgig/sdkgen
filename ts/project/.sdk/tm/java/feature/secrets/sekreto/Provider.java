// VENDORED: @voxgig/sekreto sdk-20261209-1102-0 (java/src/com/voxgig/sekreto/Provider.java)
// Source: https://github.com/voxgig/sekreto @ ece11f20498efe001b027ae87a4b02250c66c964  [tag: sdk-20261209-1102-0]
// License: MIT (c) voxgig - see repository LICENSE. Do not edit: resync from upstream.
// A source of secrets.
//
// A provider answers one question: "do you have this secret?" It returns
// the value, or null to mean "ask the next one". Nothing else about a
// provider is visible to the caller - which is the point: an app reads
// `api.token` and never learns whether it came from the environment, a
// .env file, HashiCorp Vault or a boru vault.

package JAVAPACKAGE.feature.secrets.sekreto;

public interface Provider {

  /** The value, or null if this provider does not have it. */
  String lookup(String name);

  /** A short description, shown by `Sekreto.sources()`. */
  String describe();
}
