(* ProjectName SDK binary feature, digest plugin: SHA-256 and SHA-512
 * hashers for verifying a download and sending Repr-Digest with an upload,
 * from the SDK's own SHA-2 (Sdk_sha2), which the stdlib does not have. *)

open Sdk_types

let plugin () : binary_plugin = Digest_plugin { dg_hasher = Sdk_sha2.hasher }
