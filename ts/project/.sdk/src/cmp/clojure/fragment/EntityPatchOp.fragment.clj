; EJECT-START
;; Change part of an existing EntityName (reqdata: only the fields to send).
(defn patch [ent reqdata ctrl]
  (let [ctx (core/make-context
             (vs/jm "opname" "patch" "ctrl" ctrl
                    "match" (deref (:_match ent)) "data" (deref (:_data ent)) "reqdata" reqdata)
             (:_entctx ent))]
    (op-return ent ctx (run-op ctx
            (fn []
              (when-let [result (core/oget ctx :result)]
                (when (core/oget result :resmatch) (reset! (:_match ent) (core/oget result :resmatch)))
                (when (core/oget result :resdata)
                  (reset! (:_data ent)
                          (or (core/to-map (core/oget result :resdata)) (vs/jm))))))))))
; EJECT-END
