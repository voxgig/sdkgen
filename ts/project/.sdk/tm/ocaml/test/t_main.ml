(* Test entry point: prints the pass/fail summary and exits non-zero on any
 * failure. Linked LAST so every test module's top-level registrations have
 * already run. *)

(* Every client the suites made shares this config, so whatever wrote into
 * it while they ran shows here. *)
let () =
  Testutil.test "construction.shared config after every test" (fun () ->
      Testutil.check "the shared config differs from a fresh one"
        (Testutil.veq (Sdk_config.shared_config ()) (Sdk_config.make_config ())))

let () = Testutil.summary ()
