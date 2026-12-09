(* Minimal test harness (no third-party deps): each test case is registered
 * and run at module-init time via `test`, recording pass/fail; a final
 * summary module prints counts and exits non-zero on any failure. *)

open Voxgig_struct
open Sdk_types

let npass = ref 0
let nfail = ref 0
let failures : string list ref = ref []

let fail_msg (e : exn) : string =
  match e with
  | Sdk_error_exc er -> er.err_msg
  | Failure m -> m
  | e -> Printexc.to_string e

let test (name : string) (f : unit -> unit) : unit =
  try f (); incr npass
  with e -> incr nfail; failures := (name ^ " :: " ^ fail_msg e) :: !failures

let check (name : string) (cond : bool) : unit =
  if not cond then failwith name

let check_int (name : string) (got : int) (expected : int) : unit =
  if got <> expected then failwith (Printf.sprintf "%s: expected %d, got %d" name expected got)

let check_str (name : string) (got : string) (expected : string) : unit =
  if got <> expected then failwith (Printf.sprintf "%s: expected %S, got %S" name expected got)

(* value equality that tolerates Func (physical) instead of raising *)
let rec veq (a : value) (b : value) : bool =
  match a, b with
  | Noval, Noval | Null, Null -> true
  | Bool x, Bool y -> x = y
  | Num x, Num y -> x = y
  | Str x, Str y -> x = y
  | List x, List y -> List.length !x = List.length !y && List.for_all2 veq !x !y
  | Map x, Map y ->
    List.length x.entries = List.length y.entries
    && List.for_all (fun (k, v) -> match omap_get y k with Some w -> veq v w | None -> false) x.entries
  | Func _, Func _ -> a == b
  | _ -> false

(* Whether a client of these options would sign: its scheme is one the hmac
 * feature signs with. *)
let signs (opts : value) : bool =
  let scope = empty_map () in
  List.iter (fun key -> match getprop_raw opts key with
      | Noval -> ()
      | v -> Sdk_helpers.setp scope key v) ["auth"; "server"; "base"];
  let schemes = match Sdk_helpers.getp (Sdk_config.make_config ()) "schemes" with List r -> !r | _ -> [] in
  let name = Sdk_helpers.getpath_s (Sdk_client.test_with Noval scope).cl_options "auth.scheme" in
  match List.find_opt (fun s -> veq (Sdk_helpers.getp s "name") name) schemes with
  | Some s -> Sdk_helpers.getp s "kind" = Str "hmac"
  | None -> false

(* A test of where the credential goes needs a scheme that places one. Where a
 * client of these options would sign, they are pinned to the first declared
 * scheme placing a key where the primary does; None where there is none. *)
let unkeyed =
  "a client of these options signs, and this SDK declares no scheme placing a \
   credential where its primary does"

let keyed (opts : value) : value option =
  let given = match opts with Map _ -> clone opts | _ -> empty_map () in
  if not (signs given) then Some given else
  let config = Sdk_config.make_config () in
  let schemes = match Sdk_helpers.getp config "schemes" with List r -> !r | _ -> [] in
  let placement (auth : value) : string =
    match Sdk_helpers.getp auth "in" with Str s when s <> "" -> s | _ -> "header" in
  let signing (s : value) : bool = Sdk_helpers.getp s "kind" = Str "hmac" in
  let primary = placement (Sdk_helpers.getpath_s config "options.auth") in
  match List.find_opt (fun s ->
      not (signing s) && placement (Sdk_helpers.getp s "auth") = primary) schemes with
  | None -> None
  | Some s ->
    let auth = match Sdk_helpers.getp given "auth" with Map _ as a -> a | _ -> empty_map () in
    Sdk_helpers.setp auth "scheme" (Sdk_helpers.getp s "name");
    Sdk_helpers.setp given "auth" auth;
    Some given

(* A client that would sign is refused while the signer is off, so where this
 * SDK carries the signer these options switch it on, as a caller would. *)
let signed (opts : value) : value =
  let given = match opts with Map _ -> clone opts | _ -> empty_map () in
  let carried = match Sdk_helpers.getp (Sdk_config.make_config ()) "feature" with
    | Map _ as fm -> not (is_nullish (Sdk_helpers.getp fm "hmac"))
    | _ -> false in
  if not carried || not (signs given) then given else begin
    let feature = match Sdk_helpers.getp given "feature" with Map _ as f -> f | _ -> empty_map () in
    let hmac = match Sdk_helpers.getp feature "hmac" with Map _ as h -> h | _ -> empty_map () in
    Sdk_helpers.setp hmac "active" (Bool true);
    Sdk_helpers.setp feature "hmac" hmac;
    Sdk_helpers.setp given "feature" feature;
    given
  end

let check_vnum (name : string) (v : value) (n : float) : unit =
  match v with Num x when x = n -> () | _ -> failwith (name ^ ": expected Num " ^ string_of_float n ^ ", got " ^ stringify v)

let check_vstr (name : string) (v : value) (s : string) : unit =
  match v with Str x when x = s -> () | _ -> failwith (name ^ ": expected Str " ^ s ^ ", got " ^ stringify v)

let check_vbool (name : string) (v : value) (b : bool) : unit =
  match v with Bool x when x = b -> () | _ -> failwith (name ^ ": expected Bool " ^ string_of_bool b ^ ", got " ^ stringify v)

let summary () : unit =
  List.iter (fun m -> print_endline ("FAIL " ^ m)) (List.rev !failures);
  Printf.printf "\nSDK PASS %d  FAIL %d\n" !npass !nfail;
  if !nfail > 0 then exit 1
