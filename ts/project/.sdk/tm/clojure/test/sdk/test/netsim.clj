;; ProjectName SDK netsim tests — the test feature's optional "net" block
;; simulates slow/failing/offline conditions over the mock transport, driven
;; through direct() (needs no entity, so runs for every generated SDK).
(ns sdk.test.netsim
  (:require [sdk.core :as core]
            [sdk.client :as client]
            [sdk.testutil :as t]
            [voxgig.struct :as vs]
            [clojure.string :as str]))

(defn- mget [m k] (when (instance? java.util.Map m) (.get ^java.util.Map m k)))

;; A project may start retry for every client, whose next attempt would succeed.
(defn- once [] (t/at-path (vs/jm "feature" (vs/jm "retry" (vs/jm "active" false)))))

(defn run [rec]
  (t/run-check rec "netsim-offline-fails"
    (fn [] (let [sdk (client/test-sdk (vs/jm "net" (vs/jm "offline" true)) nil)
                 res (client/direct sdk (vs/jm "path" "/ping"))]
             (t/is-eq (mget res "ok") false "offline fails")
             (t/is-some (mget res "err") "err present"))))

  (t/run-check rec "netsim-fail-status"
    (fn [] (let [sdk (client/test-sdk (vs/jm "net" (vs/jm "fail" (vs/jm "times" 1 "status" 503))) (once))
                 res (client/direct sdk (vs/jm "path" "/ping"))]
             (t/is-eq (mget res "ok") false "not ok")
             (t/is-eq (mget res "status") 503 "503"))))

  (t/run-check rec "netsim-error-times-conn"
    (fn [] (let [sdk (client/test-sdk (vs/jm "net" (vs/jm "error" (vs/jm "times" 1))) (once))
                 res (client/direct sdk (vs/jm "path" "/ping"))]
             (t/is-eq (mget res "ok") false "not ok")
             (t/is-true (boolean (re-find #"(?i)connection error" (core/err-msg (mget res "err")))) "conn error"))))

  (t/run-check rec "netsim-latency-delays"
    (fn [] (let [delay 60
                 sdk (client/test-sdk (vs/jm "net" (vs/jm "latency" (vs/jm "min" delay "max" delay))) nil)
                 start (System/currentTimeMillis)]
             (client/direct sdk (vs/jm "path" "/ping"))
             (let [elapsed (- (System/currentTimeMillis) start)]
               (t/is-true (>= elapsed (- delay 25)) (str "latency >= " (- delay 25) ", got " elapsed))))))

  (t/run-check rec "netsim-plain-test-sdk-works"
    (fn [] (t/is-some (client/test-sdk nil nil) "sdk created")))

  ;; Faults inside a body: the one function netsim and the net block share.
  (let [answer (fn answer ([] (answer 200 true)) ([status body?]
                                           (cond-> (vs/jm "status" status "headers" (vs/jm))
                                             body? (doto (.put "stream" [(.getBytes "abcde") (.getBytes "fghij")])))))
        transfer (vs/jm "transfer" (vs/jm "slot" "" "direction" "read"))
        read-all (fn [res] (let [out (java.io.ByteArrayOutputStream.)]
                             (try (doseq [^bytes c (vs/getprop res "stream")] (.write out c))
                                  [(String. (.toByteArray out) "ISO-8859-1") nil]
                                  (catch Throwable e [(String. (.toByteArray out) "ISO-8859-1") (:code (core/ex->sdk e))]))))]
    (t/run-check rec "netsim-body-cut"
      (fn [] (let [f (core/body-faults (vs/jm "cut" (vs/jm "after" 4 "times" 1)) nil)]
               (t/is-eq (read-all (f nil (answer) transfer)) ["abcd" "netsim_cut"] "cut")
               (t/is-eq (read-all (f nil (answer) transfer)) ["abcdefghij" nil] "the next call"))))
    (t/run-check rec "netsim-body-corrupt"
      (fn [] (let [f (core/body-faults (vs/jm "corrupt" (vs/jm "at" 6 "times" 2)) nil)
                   flipped (str "abcdef" (char (bit-xor (int \g) 0xff)) "hij")]
               (t/is-eq (read-all (f nil (answer) transfer)) [flipped nil] "first")
               (t/is-eq (read-all (f nil (answer) transfer)) [flipped nil] "second")
               (t/is-eq (read-all (f nil (answer) transfer)) ["abcdefghij" nil] "third"))))
    (t/run-check rec "netsim-body-stall"
      (fn [] (let [slept (atom [])
                   f (core/body-faults (vs/jm "stall" (vs/jm "after" 3 "ms" 250)) (fn [ms] (swap! slept conj ms)))]
               (t/is-eq (read-all (f nil (answer) transfer)) ["abcdefghij" nil] "whole")
               (t/is-eq @slept [250] "slept"))))
    (t/run-check rec "netsim-body-untouched"
      (fn [] (let [f (core/body-faults (vs/jm "cut" (vs/jm "after" 1)) nil)
                   missing (answer 404 true)
                   empty (answer 200 false)]
               (t/is-true (identical? missing (f nil missing transfer)) "a 404 with a body")
               (t/is-true (identical? empty (f nil empty transfer)) "a 200 without one")
               (t/is-eq (read-all (f nil (answer) transfer)) ["a" "netsim_cut"] "nothing was spent"))))
    (t/run-check rec "netsim-body-only-a-transfer"
      (fn [] (let [f (core/body-faults (vs/jm "cut" (vs/jm "after" 2 "times" -1)) nil)
                   plain (answer)]
               (t/is-true (identical? plain (f nil plain (vs/jm))) "no transfer")
               (t/is-eq (read-all (f nil (answer) transfer)) ["ab" "netsim_cut"] "times -1 counts as 1")
               (t/is-eq (read-all (f nil (answer) transfer)) ["abcdefghij" nil] "spent")))))
  (t/run-check rec "netsim-mock-offers-no-text"
    (fn [] (doseq [testopts [nil (vs/jm "net" (vs/jm "fail" (vs/jm "times" 1 "status" 503)))]]
             (let [res (client/direct (client/test-sdk testopts (once)) (vs/jm "path" "/ping"))]
               (t/is-true (not (.containsKey ^java.util.Map res "text"))
                          "a test-mode result has no text")))))
  nil)
