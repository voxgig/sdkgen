(* A client built with no credential, outside test mode, as this SDK's config
 * describes it: created, with its one request carrying none, unless the
 * project requires the credential, when construction is refused. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Testutil

(* A base of its own, so the client takes the first scheme, not a server's. *)
let keyless_base = "https://keyless.example.test"

let text (v : value) : string = match v with Str s -> s | _ -> ""

(* A value that begins with the word basic or bearer, in any case. *)
let prefixed (value : string) : bool =
  List.exists (fun word ->
      let n = String.length word in
      String.length value >= n
      && String.lowercase_ascii (String.sub value 0 n) = word
      && (String.length value = n
          || (match value.[n] with 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> false | _ -> true)))
    ["basic"; "bearer"]

let query_has (url : string) (name : string) : bool =
  match String.index_opt url '?' with
  | None -> false
  | Some q ->
    String.split_on_char '&' (String.sub url (q + 1) (String.length url - q - 1))
    |> List.exists (fun pair -> List.hd (String.split_on_char '=' pair) = name)

let () =
  test "construction.keyless" (fun () ->
      let config = Sdk_config.make_config () in
      let options = getp config "options" in
      let scheme = match getp config "schemes" with
        | List r when !r <> [] -> List.hd !r | _ -> Noval in
      let credential = match getp scheme "credential" with
        | List _ as l -> l | _ -> getp config "credential" in
      let auth = match getp scheme "auth" with Map _ as m -> m | _ -> getp options "auth" in
      if text (getp scheme "kind") = "hmac" then
        print_endline "keyless: skipped, the first scheme signs, which the hmac feature does"
      else if text (getp options "apikey") <> "" || text (getp options "secret") <> "" then
        print_endline "keyless: skipped, this SDK's config sets a credential"
      else begin
        let sent = ref [] in
        let fetch = Func (fun _ args _ _ ->
            let headers = getp (getelem args (Num 1.)) "headers" in
            sent := !sent @ [(text (getelem args (Num 0.)),
                              List.map (fun k -> (String.lowercase_ascii k, text (getp headers k))) (keysof headers))];
            jo [("status", Num 200.); ("statusText", Str "OK");
                ("headers", jo [("content-type", Str "application/json")]);
                ("json", json_thunk (empty_map ()))]) in
        let opts () = jo [("base", Str keyless_base); ("system", jo [("fetch", fetch)])] in
        let names = match credential with List r -> List.map text !r | _ -> [] in
        if names <> [] then begin
          (match Sdk_client.make (opts ()) with
           | _ -> failwith "keyless: a client built without its credential was created"
           | exception Sdk_error_exc e ->
             check_str "keyless: the refusal" e.err_code "auth_required";
             List.iter (fun name ->
                 check ("keyless: the refusal names " ^ name) (substr_contains e.err_msg name))
               (names @ ["(\"auth\", Null)"]));
          check_int "keyless: a refused client sends nothing" (List.length !sent) 0;
          print_endline ("keyless: refused without " ^ String.concat ", " names)
        end
        else begin
          let client = Sdk_client.make (opts ()) in
          let res = Sdk_client.direct client (jo [("path", Str "/keyless"); ("method", Str "GET")]) in
          check ("keyless: the request failed: " ^ stringify res) (getp res "ok" = Bool true);
          check_int "keyless: one request" (List.length !sent) 1;
          let (url, headers) = List.hd !sent in
          let name = text (getp auth "name") in
          let where = match text (getp auth "in") with "" -> "header" | w -> w in
          List.iter (fun (header, value) ->
              check ("keyless: the header " ^ header ^ " was sent")
                (not (header = "authorization" || header = "cookie"
                      || (where = "header" && name <> "" && header = String.lowercase_ascii name)));
              check ("keyless: the header " ^ header ^ " carries a credential") (not (prefixed value)))
            headers;
          if where = "query" && name <> "" then
            check ("keyless: the credential parameter was sent: " ^ url) (not (query_has url name));
          print_endline "keyless: sent 1 request, no credential"
        end
      end)
