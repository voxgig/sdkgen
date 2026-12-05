(* The content rule against the rows apidef pins in its own fixture: bytes as
 * hex, text as the string itself. *)

open Testutil

let () =
  List.iter (fun (content, size, seed, expected) ->
      test (Printf.sprintf "filecontent.%s %d %d" content size seed) (fun () ->
          let got = File_content.file_content content size seed in
          check_str "content" (if content = "bytes" then File_content.hex got else got) expected))
    [("bytes", 8, 0, "000007070e0e1515"); ("bytes", 6, 250, "fafa01010808"); ("bytes", 1, 9, "09");
     ("bytes", 0, 3, ""); ("text", 6, 0, "  ''.."); ("text", 4, 94, "~~%%"); ("text", 3, 95, "\n\n&")];
  test "filecontent.pairs" (fun () ->
      let has hay needle =
        let n = String.length needle in
        let rec go i = i + n <= String.length hay && (String.sub hay i n = needle || go (i + 1)) in
        go 0 in
      let bytes = File_content.file_content "bytes" 512 1 in
      List.iter (fun p -> check ("pair " ^ String.escaped p) (has bytes p))
        ["\000\000"; "\255\255"; "\r\r"; "\n\n"; "\"\""; "--"];
      let text = File_content.file_content "text" 192 1 in
      List.iter (fun p -> check ("pair " ^ String.escaped p) (has text p)) ["\n\n"; "\"\""; "--"]);
  test "filecontent.digests" (fun () ->
      check_str "bytes 512 1" (File_content.sha256_hex (File_content.file_content "bytes" 512 1))
        "ddd540005ae24dd0c14a6cb6541891da9ea5af577ae4067b498339cf477d0c55";
      check_str "text 192 3" (File_content.sha256_hex (File_content.file_content "text" 192 3))
        "6e5f47a5c04411079936bfbe517637b5090023380d391fe882034a7621b67a5c")
