;; ProjectName SDK raw codec: a success body the model declares raw.
(ns sdk.codec.raw
  (:refer-clojure :exclude [read])
  (:require [voxgig.struct :as vs]
            [sdk.core :as core]))

;; Text into the record under `$body`, and as the result's text; bytes only
;; into a binary handle's read, never into the record.
(defn read [ctx]
  (let [response (core/oget ctx :response)
        result (core/oget ctx :result)
        transfer (core/oget (core/oget ctx :ctrl) :transfer)
        take (when (vs/ismap transfer) (vs/getprop transfer "receive"))]
    (cond
      ;; The binary feature's sink copy, when a transfer of its own asks.
      (fn? take)
      (let [err (take ctx response)]
        (when (some? err) (core/oset! result :err err)))

      (true? (vs/getprop (vs/getprop (core/oget ctx :point) "response") "binary"))
      (do (core/oset! result :body nil)
          (when (and (vs/ismap transfer) (= "read" (vs/getprop transfer "direction")))
            ;; The rules the binary feature holds a file to, by the same functions.
            (let [[bs err] (try (core/answered-status ctx response)
                                (core/answered-file ctx (core/oget response :headers) true)
                                (core/read-bounded ctx response (core/buffer-max ctx) "binary_too_large" true)
                                (catch clojure.lang.ExceptionInfo e
                                  (core/cancel-body response)
                                  [nil (or (core/ex->sdk e) (throw e))]))]
              (if err (core/oset! result :err err) (.put ^java.util.Map transfer "bytes" bs)))))

      :else
      (let [[text err] (core/read-text ctx response)]
        (if err
          (core/oset! result :err err)
          (do (core/oset! result :body (core/text-record text))
              (core/oset! result :text text)))))
    result))
