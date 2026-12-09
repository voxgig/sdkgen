// VENDORED: @voxgig/sekreto sdk-20261209-1102-0 (java/src/com/voxgig/sekreto/Refuse.java)
// Source: https://github.com/voxgig/sekreto @ ece11f20498efe001b027ae87a4b02250c66c964  [tag: sdk-20261209-1102-0]
// License: MIT (c) voxgig - see repository LICENSE. Do not edit: resync from upstream.
package JAVAPACKAGE.feature.secrets.sekreto;

/**
 * Asked before each HTTP request a plugin sends, with the method and the
 * full URL. Null lets the request go; an exception refuses it, and is
 * thrown as it is before anything is opened.
 */
@FunctionalInterface
public interface Refuse {
  RuntimeException refuse(String method, String url);
}
