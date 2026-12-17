// VENDORED: @voxgig/sekreto sdk-20261216-1154-0 (java/src/com/voxgig/sekreto/Refuse.java)
// Source: https://github.com/voxgig/sekreto @ 42ade41e66683dafdc0527339b9e89ae98f60c16  [tag: sdk-20261216-1154-0]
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
