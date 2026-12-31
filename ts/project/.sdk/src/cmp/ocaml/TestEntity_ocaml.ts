
import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import {
  Content,
  File,
  cmp,
  entitySlots,
  fileContentDigest,
  flowSteps,
  invalidRequest,
  leftWrites,
  opReachable,
  opReadsRecord,
} from '@voxgig/sdkgen'

import { ocamlString } from './utility_ocaml'
import { ocamlAccessor } from './Language_ocaml'


// Generated per-entity test: the accessor yields an entity with the right
// name, and (test mode) the present read ops round-trip through the full
// pipeline against seeded mock data (list returns the seeded record; load by
// id returns it). Mirrors the intent of the rust/go TestEntity flow, but
// self-contained (inline seed, no external fixture).
const TestEntity = cmp(function TestEntity(props: any) {
  const { target, entity } = props
  const { model } = props.ctx$
  const fileflow = getModelPath(model, `main.${KIT}.flow.File${nom(entity, 'Name')}Flow`, { required: false })

  const fn = ocamlAccessor(entity.name)
  const hasList = opReachable(entity.op?.list, [])
  // A plain load on a route that answers bytes is refused before it is sent.
  const ownBytes = entitySlots(entity).some((slot: any) => '' === slot.name && null != slot.read)
  const hasLoad = opReachable(entity.op?.load, ['id']) && !ownBytes
  const hasId = null != entity.id
  const id = entity.name + '01'

  File({ name: entity.name + '_entity_test.' + target.ext }, () => {

    Content(`(* Generated ${entity.name} entity test. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Testutil

let () =
  test "${ocamlString(entity.name)}.entity_instance" (fun () ->
      let client = Sdk_client.test () in
      let ent = Sdk_client.${fn} client Noval in
      check_str "name" ent.e_name "${ocamlString(entity.name)}")
`)

    // Seeded test-mode round-trip: the test feature builds an in-memory mock
    // from options.entity, so a seeded record is loadable/listable.
    if (hasList || hasLoad) {
      Content(`
let () =
  test "${ocamlString(entity.name)}.seeded_ops" (fun () ->
      let record = jo [("id", Str "${ocamlString(id)}")] in
      let seed = jo [("${ocamlString(entity.name)}",
                      jo [("${ocamlString(id)}", record)])] in
      let client = Sdk_client.test_with (jo [("entity", seed)]) Noval in
      let ent = Sdk_client.${fn} client Noval in
      ignore ent;
`)
      if (hasList) {
        Content(`      (* The op resolves to one ENTITY per record; the record is reached
         with e_data_get. *)
      let listed = ent.e_list (empty_map ()) Noval in
      check_int "list size" (List.length listed) 1;
      List.iter (fun en -> check "list entry data is a map" (ismap (en.e_data_get ()))) listed;
`)
      }
      if (hasLoad) {
        Content(`      let loaded = ent.e_load (jo [("id", Str "${ocamlString(id)}")]) Noval in
      let loaded_data = loaded.e_data_get () in
      check "load data is a map" (ismap loaded_data);
`)
        if (hasId && opReadsRecord(entity.op?.load, ['id'])) {
          Content(`      check_vstr "load id" (getp loaded_data "id") "${ocamlString(id)}";
`)
        }
      }
      Content(`      ())
`)
    }

    if (hasList) {
      Content(`
let () =
  test "${ocamlString(entity.name)}.stream" (fun () ->
      let mk_seed () =
        jo [("${ocamlString(entity.name)}",
             jo [("S1", jo [("id", Str "S1"); ("name", Str "a")]);
                 ("S2", jo [("id", Str "S2"); ("name", Str "b")]);
                 ("S3", jo [("id", Str "S3"); ("name", Str "c")])])] in
      let has_streaming =
        not (is_nullish (getp (getp (Sdk_config.make_config ()) "feature") "streaming")) in

      (* Fallback (no streaming feature): materialised items. *)
      let client = Sdk_client.test_with (jo [("entity", mk_seed ())]) Noval in
      let ent = Sdk_client.${fn} client Noval in
      let items = List.of_seq (ent.e_stream "list" (empty_map ()) Noval) in
      check_int "stream fallback count" (List.length items) 3;
      check "stream yields record maps" (ismap (List.hd items));

      (* signal cancels iteration between yields. *)
      let client2 = Sdk_client.test_with (jo [("entity", mk_seed ())]) Noval in
      let ent2 = Sdk_client.${fn} client2 Noval in
      let n = ref 0 in
      let sig_ = vfunc0 (fun () -> incr n; Bool (!n >= 2)) in
      let items2 = List.of_seq (ent2.e_stream "list" (empty_map ()) (jo [("signal", sig_)])) in
      check_int "stream signal stops after first" (List.length items2) 1;

      if has_streaming then begin
        (* Streaming feature active: yields from the streaming iterator. *)
        let sfeat = jo [("feature", jo [("streaming", jo [("active", Bool true)])])] in
        let sclient = Sdk_client.test_with (jo [("entity", mk_seed ())]) (at_path sfeat) in
        let sent = Sdk_client.${fn} sclient Noval in
        check_int "stream (streaming active) count"
          (List.length (List.of_seq (sent.e_stream "list" (empty_map ()) Noval))) 3;

        (* chunk.size groups items into batches: 3 items / 2 -> 2 batches. *)
        let cfeat = jo [("feature", jo [("streaming",
                          jo [("active", Bool true); ("chunk", jo [("size", Num 2.)])])])] in
        let cclient = Sdk_client.test_with (jo [("entity", mk_seed ())]) (at_path cfeat) in
        let cent = Sdk_client.${fn} cclient Noval in
        check_int "stream chunk.size batch count"
          (List.length (List.of_seq (cent.e_stream "list" (empty_map ()) Noval))) 2
      end)
`)

      // Failure paths: the stream, the caller's ctrl, and a raising hook.
      Content(`
let () =
  test "${ocamlString(entity.name)}.stream_error" (fun () ->
      let offline = jo [("net", jo [("offline", Bool true)])] in
      let ent = Sdk_client.${fn} (Sdk_client.test_with offline Noval) Noval in
      let err = (try ignore (List.of_seq (ent.e_stream "list" (empty_map ()) Noval)); None
                 with e -> Some e) in
      check "the transport failure raises from the stream"
        (match err with
         | Some (Sdk_error_exc er) -> Sdk_runtime.substr_contains er.err_msg "offline"
         | _ -> false);
      let quiet = jo [("ctrl", jo [("throw", Bool false)])] in
      let ent2 = Sdk_client.${fn} (Sdk_client.test_with offline Noval) Noval in
      check_int "throw false ends the stream quietly"
        (List.length (List.of_seq (ent2.e_stream "list" (empty_map ()) quiet))) 0;
      if Harness.has_feature "rbac" then begin
        let denied = Sdk_client.test_with Noval
            (at_path (jo [("feature", jo [("rbac", jo [("active", Bool true);
              ("rules", jo [("${ocamlString(entity.name)}.list", Str "nobody")])])])])) in
        let dent = Sdk_client.${fn} denied Noval in
        let derr = (try ignore (List.of_seq (dent.e_stream "list" (empty_map ()) Noval)); None
                    with e -> Some e) in
        check_str "the rbac denial raises from the stream"
          (match derr with Some (Sdk_error_exc er) -> er.err_code | _ -> "<no SDK error>") "rbac_denied"
      end)

let () =
  test "${ocamlString(entity.name)}.stream_ctrl" (fun () ->
      let explain = empty_map () in
      let ctrl = jo [("explain", explain)] in
      let ent = Sdk_client.${fn} (Sdk_client.test ()) Noval in
      ignore (List.of_seq (ent.e_stream "list" (empty_map ()) (jo [("ctrl", ctrl)])));
      check "the stream left the caller's ctrl its own" (keysof ctrl = ["explain"]);
      check "the caller's explain record is its own" (getp ctrl "explain" == explain);
      check "the caller's explain record is filled" (List.length (keysof explain) > 0))

let () =
  test "${ocamlString(entity.name)}.unexpected" (fun () ->
      let seen = ref 0 in
      let hook : feature =
        { f_name = "failhook"; f_version = "0.0.1"; f_active = true; f_options = Noval;
          f_init = (fun _ _ -> ());
          f_hook = (fun name _ ->
              match name with
              | "PreSpec" -> failwith "${ocamlString(entity.name)} hook failed"
              | "PreUnexpected" -> incr seen
              | _ -> ()) } in
      let client = Sdk_client.test () in
      client.cl_features <- client.cl_features @ [hook];
      let ent = Sdk_client.${fn} client Noval in
      let err = (try ignore (ent.e_list (empty_map ()) Noval); None with e -> Some e) in
      check "the hook's failure is raised"
        (match err with Some (Failure m) -> Sdk_runtime.substr_contains m "hook failed" | _ -> false);
      check "PreUnexpected fired" (!seen > 0);
      let fired = !seen in
      check_int "throw false resolves to nothing"
        (List.length (ent.e_list (empty_map ()) (jo [("throw", Bool false)]))) 0;
      check "PreUnexpected fired under throw false" (!seen > fired))
`)
    }

    // A session entity's append is its driver's: it has no file flow.
    if (fileflow && true === fileflow.active && 'file' === fileflow.kind &&
      (null == (entity as any).session || false === (entity as any).session.active)) {
      Content(fileFlowTest(entity, fileflow))
    }

    const bad = invalidRequest(entity)
    if (null != bad) {
      const args = Object.entries(bad.args)
        .map(([k, v]) => '("' + ocamlString(k) + '", ' + ocamlValue(v) + ')').join('; ')
      Content(`
let () =
  test "${ocamlString(entity.name)}.validate" (fun () ->
      if Harness.has_feature "validate" then begin
        let client = Sdk_client.test_with Noval
            (at_path (jo [("feature", jo [("validate", jo [("active", Bool true)])])])) in
        let ent = Sdk_client.${fn} client Noval in
        let err = (try ignore (ent.e_${bad.op} (jo [${args}]) Noval); None with e -> Some e) in
        check_str "validate refuses an invalid request"
          (match err with Some (Sdk_error_exc er) -> er.err_code | _ -> "<no SDK error>") "validate_failed"
      end)
`)
    }
  })
})


// The file flow apidef writes beside the basic flow, as one named case in
// this target's shape: its entity tests are a case per concern with no
// shared fixture setup and no live mode, so every step runs offline against
// the test feature's byte store and a text body is left to a live run. A write
// that is switched off is named.
function fileFlowTest(entity: any, flow: any): string {
  const fn = ocamlAccessor(entity.name)
  const idField = entity.id?.field || 'id'
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  // Test mode keeps a file under a record that is there: a create that sends the entity's own makes none.
  const created = steps.some((step: any) => 'create' === step.o &&
    !(step.f || []).some((file: any) => 'slot' === file.via))
  const str = (v: any) => '"' + ocamlString(String(v)) + '"'
  const content = (file: any) => `File_content.file_content ${str(file.content)} ${Number(file.size)} ${Number(file.seed)}`
  // No fixture fills the record here, so the create gives the fields that its writes require.
  const binding = (step: any) => Object.entries({ ...('create' === step.o ? flow.asked : {}), ...step.m })
    .filter(([k]) => !k.endsWith('$'))
  const lines: string[] = []

  // A step that names no record addresses the entity's one record: the created one, or `lone`.
  const lone = entity.name + '01'
  const seeds: Record<string, Record<string, any>> = {}
  for (const step of created ? [] : steps) {
    const m: Record<string, any> = { id: lone, ...Object.fromEntries(binding(step)) }
    seeds[String(m.id)] = { ...(seeds[String(m.id)] || {}), ...m, [idField]: m.id }
  }

  for (const step of steps) {
    const files: any[] = step.f || []
    const pairs = binding(step)
    const match = '[' + pairs.map(([k, v]) => '(' + str(k) + ', ' +
      ('id' === k && created ? 'getp record ' + str(idField) : 'Str ' + str(v)) + ')').join('; ') + ']'
    const sel = (file: any) => '' === (file.action ?? '') ? '' : '; ("$action", Str ' + str(file.action) + ')'
    const slot = (file: any) => '' === (file.action ?? '') ? 'None' : 'Some ' + str(file.action)
    lines.push(`      (* ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''} *)`)

    if ('create' === step.o) {
      const sources = files.filter((f) => 'text' !== f.content).map((f) =>
        '(' + str('field' === f.via ? f.field : '$body') + ', Sdk_binary.bytes (' + content(f) + '))').join('; ')
      const actions = files.filter((f) => '' !== (f.action ?? '')).map((f) => '("$action", Str ' + str(f.action) + ')')
      lines.push(`      record := (Sdk_client.${fn} client Noval).e_create ~sources:[${sources}]
          (jo (${match} @ [${actions.join('; ')}])) Noval |> (fun e -> e.e_data_get ());
      check "identity" (not (is_nullish (getp !record ${str(idField)})));
      own := getp !record "id" :: !own;
      moved := !moved + ${files.length};`)
      continue
    }
    if ('remove' === step.o) {
      lines.push(`      ignore ((at ${match}).e_remove (jo ${match}) Noval);`)
      continue
    }
    for (const file of files) {
      const op = 'patch' === step.o ? 'e_patch' : 'e_update'
      if ('text' === file.content) {
        lines.push('      incr offline;')
        continue
      }
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`      ignore (((at ${match}).e_binary (${slot(file)})).bh_put (Sdk_binary.bytes (${content(file)})));`)
      }
      else if ('put' === file.dir) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`      ignore ((at ${match}).${op} ~sources:[(${str(key)}, Sdk_binary.bytes (${content(file)}))]
          (jo (${match}${sel(file)})) Noval);`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`      seed ${true === file.first ? '[]' : match} ${str(file.action ?? '')};`)
        }
        lines.push(`      let got = ((at ${match}).e_binary (${slot(file)})).bh_bytes () in`)
        lines.push(null == file.size ? '      check "content arrives" (0 < String.length got);' :
          `      check "content" (got = ${content(file)});
      check_str "digest" (File_content.sha256_hex got) ${str(fileContentDigest(file.content, file.size, file.seed))};`)
      }
      else {
        lines.push('      incr offline;')
        continue
      }
      lines.push('      incr moved;')
    }
  }

  const seeded = Object.entries(seeds).map(([id, m]) => '(' + str(id) + ', jo [' +
    Object.entries(m).map(([k, v]) => '(' + str(k) + ', Str ' + str(v) + ')').join('; ') + '])').join('; ')
  return `
let () =
  test "${ocamlString(entity.name)}.file" (fun () ->
      (* Where the project starts rbac or validate: this caller holds every permission, and its new record names no id. *)
      let client = Sdk_client.test_with (jo [("entity", jo [(${str(entity.name)}, jo [${seeded}])])])
          (at_path (jo [("feature", jo [("rbac", jo [("permissions", ja [Str "*"])]);
                                        ("validate", jo [("active", Bool false)])])])) in
      let record = ref (empty_map ()) in
      let own = ref [${Object.keys(seeds).map((id) => 'Str ' + str(id)).join('; ')}] in
      let moved = ref 0 and offline = ref 0 in
      (* Each step addresses its record afresh: a read of text replaces an entity's data. *)
      let at pairs =
        let ent = Sdk_client.${fn} client Noval in
        let data = clone !record in
        List.iter (fun (k, v) -> setp data k v) pairs;
        ent.e_data_set data;
        ent.e_match_set (jo pairs);
        ent in
      (* A read of content the flow did not write reads what the mock is seeded
         with, under the record it names, or with no id under each there is. *)
      let seed pairs slot =
        let ids = match List.assoc_opt "id" pairs with Some id -> [id] | None -> !own in
        let held = List.filter_map (function
            | Str id -> Some (id, jo [((if slot = "" then "$body" else slot),
                                       Str (File_content.file_content "bytes" 64 0))])
            | _ -> None) ids in
        Sdk_features.test_seed_slots client (jo [(${str(entity.name)}, jo held)]) in
      ignore seed; ignore at;
${lines.join('\n').replace(/getp record /g, 'getp !record ')}
${leftWrites(flow).map((text) => '      print_endline ' + str('file: ' + flow.name + ' ' + text) + ';\n').join('')}      print_endline ("file: ${ocamlString(flow.name)} moved " ^ string_of_int !moved ^ " transfer(s), " ^
                     string_of_int !offline ^ " left to a live run"))
`
}


function ocamlValue(v: any): string {
  return 'number' === typeof v ? 'Num ' + v + '.' :
    'boolean' === typeof v ? 'Bool ' + v : 'Str "' + ocamlString(String(v)) + '"'
}


export {
  TestEntity
}
