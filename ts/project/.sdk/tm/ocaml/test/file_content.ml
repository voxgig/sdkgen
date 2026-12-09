(* ProjectName SDK test support: the content a file flow's steps move, the
 * rule apidef's flows and every target share. k = (seed + 7 * floor(i / 2))
 * mod n; bytes: n = 256, byte k; text: n = 96, the character 32 + k, or a
 * line feed where k = 95. A string is the byte carrier for both. *)

let file_content (content : string) (size : int) (seed : int) : string =
  let n = if content = "text" then 96 else 256 in
  String.init size (fun i ->
      let k = (seed + 7 * (i / 2)) mod n in
      if content = "text" then (if k = 95 then '\n' else Char.chr (32 + k)) else Char.chr k)

let hex (s : string) : string =
  String.concat "" (List.init (String.length s) (fun i -> Printf.sprintf "%02x" (Char.code s.[i])))

(* The digest a read is compared with, beside the literal the generator
 * computed. *)
let sha256_hex (s : string) : string = hex (Sdk_sha2.digest "sha-256" s)
