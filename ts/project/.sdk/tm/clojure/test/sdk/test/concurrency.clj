;; ProjectName SDK concurrency tests - requests in flight at once on one
;; client. Each resolves its operation through the cache the client's root
;; context shares with every request, registers and cleans secrets through
;; the one registry the client holds, and updates the one record each of the
;; client's features keeps.
(ns sdk.test.concurrency
  (:require [sdk.core :as core]
            [sdk.client :as client]
            [sdk.config :as config]
            [sdk.testutil :as t]
            [voxgig.struct :as vs]
            [clojure.java.io :as io]
            [clojure.string :as str])
  (:import [java.util.concurrent ConcurrentLinkedQueue CountDownLatch CyclicBarrier]))

(def ^:private rounds 200)
(def ^:private width 8)
(def ^:private ops 32)
(def ^:private masked "a [redacted] b [redacted] c")

;; Runs body on width threads released together, and returns what they threw.
(defn- at-once [body]
  (let [start (CyclicBarrier. width)
        thrown (ConcurrentLinkedQueue.)
        threads (mapv (fn [n]
                        (doto (Thread. ^Runnable (fn []
                                                   (try
                                                     (.await start)
                                                     (body n)
                                                     (catch Throwable e (.add thrown e)))))
                          (.start)))
                      (range width))]
    (doseq [^Thread thread threads] (.join thread))
    (vec thrown)))

(defn- resolve-op [root k]
  (core/oget (core/make-context (vs/jm "opname" (str "op" k)) root) :op))

(defn- resolutions-share-one-cached-operation []
  (dotimes [round rounds]
    (let [sdk (client/test-sdk nil nil)
          root @(:root-ctx sdk)
          got (vec (repeatedly width #(object-array ops)))
          thrown (at-once (fn [n] (dotimes [k ops] (aset ^objects (got n) k (resolve-op root k)))))]
      (t/is-true (empty? thrown) (str "round " round " threw: " (pr-str thrown)))
      (dotimes [k ops]
        (let [cached (resolve-op root k)]
          (dotimes [n width]
            (t/is-true (identical? cached (aget ^objects (got n) k))
                       (str "round " round ": op" k " resolved to more than one Operation"))))))))

;; A project may start these for every client: a cache would answer some of
;; these requests, and a rate limit would hold them.
(defn- bare []
  (vs/jm "cache" (vs/jm "active" false) "ratelimit" (vs/jm "active" false)))

;; A live client whose transport answers at once.
(defn- live-sdk []
  (client/make-sdk
   (t/at-path
    (vs/jm "auth" (vs/jm "active" false)
           "base" "http://concurrency.test/api"
           "allow" (vs/jm "op" (vs/jt "direct"))
           "feature" (bare)
           "system" (vs/jm "fetch" (fn [_url _fetchdef]
                                     [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm)
                                             "json" (fn [] (vs/jm "ok" true)))
                                      nil]))))))

(defn- added-secret [round n k] (str "ADDED-SECRET-" round "-" n "-" k))

;; Registers thread n's secrets, then counts the thread out of registering.
(defn- register-secrets [clean-add ^CountDownLatch registering round n]
  (try
    (dotimes [k ops] (clean-add (added-secret round n k)))
    (finally (.countDown registering))))

(defn- every-secret-masked [clean round]
  (dotimes [n (quot width 2)]
    (dotimes [k ops]
      (let [added (added-secret round n k)]
        (t/is-eq (clean added) "[redacted]"
                 (str "round " round ": " added " was registered but not masked"))))))

;; Secrets registered on some threads while others clean: every clean masks
;; what was registered before it, the longer secret whole, and no
;; registration is lost.
(defn- registration-keeps-every-secret-masked []
  (dotimes [round (quot rounds 4)]
    (let [sdk (client/test-sdk nil nil)
          root @(:root-ctx sdk)
          clean (fn [v] ((core/uget root :clean) root v))
          clean-add (fn [v] ((core/uget root :clean-add) root v))
          inner (str "INNER-SECRET-" round)
          text (str "a " inner " b OUTER-" inner "-TAIL c")
          _ (clean-add inner)
          _ (clean-add (str "OUTER-" inner "-TAIL"))
          _ (t/is-eq (clean text) masked (str "round " round))
          registering (CountDownLatch. (quot width 2))
          wrong (ConcurrentLinkedQueue.)
          thrown (at-once
                  (fn [n]
                    (if (< n (quot width 2))
                      (register-secrets clean-add registering round n)
                      (loop []
                        (when (pos? (.getCount registering))
                          (let [got (clean text)]
                            (if (= masked got) (recur) (.add wrong got))))))))]
      (t/is-true (empty? thrown) (str "round " round " threw: " (pr-str thrown)))
      (t/is-true (.isEmpty wrong) (str "round " round " cleaned to: " (pr-str (vec wrong))))
      (every-secret-masked clean round))))

;; Requests on one client while secrets register on it: each request copies
;; the client's options, the registry among them.
(defn- requests-survive-registration []
  (dotimes [round (quot rounds 4)]
    (let [sdk (live-sdk)
          root @(:root-ctx sdk)
          clean (fn [v] ((core/uget root :clean) root v))
          clean-add (fn [v] ((core/uget root :clean-add) root v))
          registering (CountDownLatch. (quot width 2))
          failed (ConcurrentLinkedQueue.)
          thrown (at-once
                  (fn [n]
                    (if (< n (quot width 2))
                      (register-secrets clean-add registering round n)
                      (loop []
                        (when (pos? (.getCount registering))
                          (let [res (client/direct sdk (vs/jm "path" (str "p" n)))]
                            (if (true? (vs/getprop res "ok")) (recur) (.add failed res))))))))]
      (t/is-true (empty? thrown) (str "round " round " threw: " (pr-str thrown)))
      (t/is-true (.isEmpty failed) (str "round " round ", a request failed: " (pr-str (vec failed))))
      (every-secret-masked clean round))))

;; What a feature's requests need beside active: its options, the transport's
;; answer (:fail with a 503, :slow after the deadline), the figure in its
;; record that counts each request once, and the option a record is sunk to.
(def ^:private feature-runs
  {"audit" {:count ["_audit" "records"] :sink "sink"}
   "clienttrack" {:count ["_clienttrack" "requests"]}
   "cost" {:count ["_cost" "total" "calls"] :sink "sink"}
   "idempotency" {:options ["methods" (vs/jt "GET")] :count ["_idempotency" "issued"]}
   "log" {:options ["logger" (fn [_record] nil)]}
   "metrics" {:count ["_metrics" "total" "count"]}
   "netsim" {:count ["_netsim" "calls"]}
   "proxy" {:options ["url" "http://proxy.concurrency.test:3128"] :count ["_proxy" "routed"]}
   "ratelimit" {:options ["rate" 1000000]}
   "rbac" {:options ["rules" (vs/jm "*" "read") "permissions" (vs/jt "read")]
           :count ["_rbac" "allowed"]}
   "retry" {:options ["count" 1 "delay" (vs/jm "min" 0 "max" 0)] :answer :fail
            :count ["_retry" "attempts"]}
   "streaming" {:count ["_streaming" "opened"]}
   "telemetry" {:count ["_telemetry" "spans"]}
   "timeout" {:options ["ms" 1] :answer :slow :count ["_timeout" "count"]}})

;; A list of one record, or as answer says.
(defn- feature-fetch [answer]
  (fn [_url _fetchdef]
    (when (= :slow answer) (Thread/sleep 50))
    [(vs/jm "status" (if (= :fail answer) 503 200)
            "statusText" (if (= :fail answer) "Service Unavailable" "OK")
            "headers" (vs/jm "content-type" "application/json")
            "json" (fn [] (vs/jt (vs/jm "id" "c1"))))
     nil]))

;; A live client with the named feature active under options, or with none.
(defn- feature-client [name options answer]
  (client/make-sdk
   (t/at-path
    (vs/jm "auth" (vs/jm "active" false)
           "base" "http://concurrency.test/api"
           "system" (vs/jm "fetch" (feature-fetch answer))
           "feature" (let [features (bare)]
                       (when (some? name) (vs/setprop features name options))
                       features)))))

;; A list of the named entity on a client, and what it raised.
(defn- entity-lister [entname]
  (let [accessor (requiring-resolve (symbol "sdk.api" entname))
        list-op (requiring-resolve (symbol (str "sdk.entity." entname) "list"))]
    (fn [sdk]
      (try (list-op (accessor sdk nil) nil nil) nil
           (catch Throwable e e)))))

;; The first of the SDK's entities whose list succeeds on probe, or nil.
(defn- first-lister-on [probe]
  (some (fn [entname]
          (let [lister (entity-lister entname)]
            (when (nil? (lister probe)) lister)))
        (sort (vs/keysof (vs/getprop (config/shared-config) "entity")))))

;; The first of the SDK's entities whose list succeeds, or nil.
(defn- first-lister [] (first-lister-on (feature-client nil nil nil)))

;; The figure at path in the client's record of a feature: a count, or the
;; length of a list.
(defn- recorded [sdk [k & path]]
  (let [v (reduce vs/getprop (core/client-track sdk k) path)]
    (if (vs/islist v) (vs/size v) (long (or v -1)))))

;; Rounds of lists at once on one client with the feature active; nil where the
;; client refuses the feature's options.
(defn- feature-requests [name run]
  (let [sunk (ConcurrentLinkedQueue.)
        options (vs/jm "active" true)
        _ (doseq [[k v] (partition 2 (:options run))] (.put ^java.util.Map options k v))
        _ (when-let [k (:sink run)] (.put ^java.util.Map options k (fn [record] (.add sunk record))))
        sdk (try (feature-client name options (:answer run))
                 (catch Throwable e
                   (println (str "features: the client refuses " name ": " (.getMessage e)))
                   nil))
        ;; A feature can refuse a request by its shape, as validate refuses a
        ;; list missing a required parameter: list an entity it accepts. The
        ;; limit of a slow run is left out, as a busy machine passes it.
        lister (when (some? sdk)
                 (let [probe (vs/jm "active" true)]
                   (doseq [[k v] (partition 2 (when (not= :slow (:answer run)) (:options run)))]
                     (.put ^java.util.Map probe k v))
                   (first-lister-on (feature-client name probe nil))))]
    (when (and (some? sdk) (nil? lister))
      (println (str "features: no entity lists with " name " active")))
    (when (some? lister)
      (let [rounds (quot rounds 10)
            total (* rounds width)
            raised (object-array total)]
        (dotimes [round rounds]
          (let [thrown (at-once (fn [n] (aset raised (+ (* round width) n) (lister sdk))))]
            (t/is-true (empty? thrown) (str "round " round " threw: " (pr-str thrown)))))
        (dotimes [i total]
          (if (nil? (:answer run))
            (t/is-nil (aget raised i) (str "request " i " raised"))
            (t/is-some (aget raised i) (str "request " i " succeeded against a "
                                            (clojure.core/name (:answer run)) " transport"))))
        (when-let [path (:count run)]
          (let [got (recorded sdk path)]
            (t/is-eq got total (str (str/join "." (rest path)) " is " got " after " total " requests"))))
        (when (:sink run)
          (let [seqs (mapv #(vs/getprop % "seq") (vec sunk))]
            (t/is-eq (count (distinct seqs)) total
                     (str (count seqs) " records carry " (count (distinct seqs)) " distinct sequence numbers"))))
        true))))

;; Requests at once on one client with each of the SDK's features active: what
;; a feature keeps for the client is shared by every request, and counts each
;; request once.
(defn- features-count-every-request []
  (if (first-lister)
    (let [names (sort (remove #{"test"} (vs/keysof (vs/getprop (config/shared-config) "feature"))))
          failed (atom [])
          ran (atom 0)]
      (doseq [name names]
        (try
          (when (feature-requests name (get feature-runs name {}))
            (swap! ran inc))
          (catch Throwable e (swap! failed conj (str name ": " (.getMessage e))))))
      (println (str "features: ran " @ran " of " (count names)))
      (t/is-true (empty? @failed) (str/join "; " @failed)))
    (println "features: skipped, no entity of this SDK lists")))

(def ^:private abandoned-rounds 10)
(def ^:private held-mark "x-held")

;; Waits whatever interrupts the thread: an attempt past its deadline is sent
;; an interrupt.
(defn- await-latch [^CountDownLatch latch]
  (when (try (.await latch) false (catch InterruptedException _ true))
    (recur latch)))

;; What a transport writes on a call.
(defn- written [ctx headers]
  [@(core/oget ctx :out) (core/oget (core/oget ctx :ctrl) :explain) headers])

;; A feature that sits between timeout and cost, and holds an attempt until the
;; test lets it go: before it is sent where early, else, by the transport, once
;; it is. The attempt then writes on its call, as a wrapper does.
(defn- held-feature [early]
  (let [[begun sent released ended] (repeatedly 4 #(CountDownLatch. 1))
        call (atom nil)
        attempt (fn [inner ctx url fetchdef]
                  (.countDown ^CountDownLatch begun)
                  (when early (await-latch released))
                  (try (inner ctx url fetchdef)
                       (finally
                         (doseq [live (written ctx (vs/getprop fetchdef "headers"))]
                           (.put ^java.util.Map live held-mark true))
                         (.countDown ^CountDownLatch ended))))]
    {:early early :begun begun :sent sent :released released :ended ended :call call
     :feature
     (atom {:name "held" :version "0.0.1" :active true
            "init" (fn [ctx _options]
                     (let [utility (core/oget ctx :utility)]
                       (core/oset! utility :fetcher (partial attempt (core/oget utility :fetcher)))))
            ;; The caller comes here with its own call once it has an answer or
            ;; has given up, and goes on once the attempt is sent, unless that
            ;; is held.
            "PreResponse" (fn [ctx]
                            (reset! call ctx)
                            (when-not early (await-latch sent)))})}))

;; How much of what the attempt wrote the caller's call holds.
(defn- marks [held]
  (let [call @(:call held)]
    (count (filter #(.containsKey ^java.util.Map % held-mark)
                   (written call (core/oget (core/oget call :spec) :headers))))))

;; Lets an attempt the deadline gave up on finish.
(defn- land! [held]
  (.countDown ^CountDownLatch (:released held))
  (await-latch (:ended held))
  (let [err (core/oget (core/oget @(:call held) :ctrl) :err)]
    (t/is-eq (core/err-code err) "timeout" "the failure of a list whose attempt outlives the deadline")))

;; An entity that lists, on an SDK that takes a feature of the test's own and
;; these options; nil, saying why, where there is none.
(defn- held-lister [name & options]
  (let [lacking (first (filter #(let [entry (core/OPTION %)] (or (nil? entry) (some? (:retired entry))))
                               (cons "extend" options)))
        entname (when (nil? lacking)
                  (let [probe (feature-client nil nil nil)]
                    (first (filter #(nil? ((entity-lister %) probe))
                                   (sort (vs/keysof (vs/getprop (config/shared-config) "entity")))))))]
    (when (nil? entname)
      (println (str name ": skipped, " (if lacking
                                         (str "this SDK takes no " lacking " option")
                                         "no entity of this SDK lists"))))
    entname))

;; Lists once on a new client whose attempt held holds, and returns the client.
;; A project may start retry, which would send another.
(defn- held-list [held entname ms & [cost]]
  (let [reads (atom 0)
        ;; The caller reads the clock again before it waits out the deadline,
        ;; and there lets the attempt begin: one given up on before that never
        ;; runs.
        now (fn []
              (when (< 1 (swap! reads inc)) (await-latch (:begun held)))
              (System/currentTimeMillis))
        fetch (fn [url fetchdef]
                (.countDown ^CountDownLatch (:sent held))
                (await-latch (:released held))
                ((feature-fetch nil) url fetchdef))
        features (remove nil? [cost
                               (vs/jm "name" "held" "active" true)
                               (vs/jm "name" "timeout" "active" true "ms" ms "now" now)
                               (vs/jm "name" "retry" "active" false)])
        sdk (client/make-sdk
             (t/at-path
              (vs/jm "auth" (vs/jm "active" false)
                     "base" "http://concurrency.test/api"
                     "system" (vs/jm "fetch" fetch)
                     "feature" (apply vs/jt features)
                     "extend" (vs/jt (:feature held)))))
        accessor (requiring-resolve (symbol "sdk.api" entname))
        list-op (requiring-resolve (symbol (str "sdk.entity." entname) "list"))]
    (list-op (accessor sdk nil) nil (vs/jm "explain" (vs/jm) "throw" false))
    sdk))

;; An attempt the deadline gave up on runs on, on a thread of its own, and
;; nothing it writes then reaches the caller. What an attempt taken in time
;; wrote does.
(defn- abandoned-attempt-leaves-its-call-alone []
  (when-let [entname (held-lister "timeout" "feature.timeout.ms" "feature.timeout.now")]
    (let [seen (reduce + (for [round (range abandoned-rounds)]
                           (let [held (held-feature (odd? round))]
                             (held-list held entname 5)
                             (land! held)
                             (marks held))))]
      (println (str "timeout: " abandoned-rounds " abandoned attempt(s), " seen
                    " write(s) seen by the caller"))
      (t/is-eq seen 0 "write(s) of an abandoned attempt on its caller's call"))
    (let [held (held-feature false)]
      (.countDown ^CountDownLatch (:released held))
      (held-list held entname 60000)
      (t/is-eq (marks held) 3 "of the 3 writes of an attempt taken in time"))))

;; The attempts the client's cost feature charged, at a price of 1 each: those
;; filed under an operation, then those under _.direct.
(defn- charged-attempts [sdk]
  (let [ops (vs/getprop (core/client-track sdk "_cost") "ops")
        amount (fn [ks] (long (reduce + (map #(vs/getprop (vs/getprop ops %) "amount") ks))))
        {direct true own false} (group-by #(= "_.direct" %) (vs/keysof ops))]
    [(amount own) (amount direct)]))

;; cost files an attempt the deadline gave up on once, under the operation that
;; sent it, whether it was sent before the deadline or after.
(defn- abandoned-attempt-is-charged-to-its-operation []
  (when-let [entname (held-lister "cost" "feature.timeout.ms" "feature.timeout.now" "feature.cost.unit")]
    (let [filed (vec (for [round (range abandoned-rounds)]
                       (let [held (held-feature (odd? round))
                             sdk (held-list held entname 5 (vs/jm "name" "cost" "active" true "unit" 1))
                             [early _] (charged-attempts sdk)]
                         (land! held)
                         (t/is-eq early (if (:early held) 0 1) "attempt(s) charged as the caller gave up on one")
                         (t/is-eq (recorded sdk ["_cost" "total" "calls"]) 1 "call(s) for one request")
                         (charged-attempts sdk))))
          charged (reduce + (map first filed))
          direct (reduce + (map second filed))]
      (println (str "cost: " abandoned-rounds " timed out request(s) charged " charged
                    " attempt(s) to their operation, " direct " to _.direct"))
      (t/is-eq [charged direct] [abandoned-rounds 0] "attempt(s) filed under their operation and _.direct"))))

(defn run [rec]
  (let [ran (atom 0)
        failed (atom 0)
        counting (fn [name ok? msg]
                   (swap! ran inc)
                   (when-not ok? (swap! failed inc))
                   (rec name ok? msg))]
    (t/run-check counting "concurrency-resolutions-share-one-cached-operation"
                 resolutions-share-one-cached-operation)
    (t/run-check counting "concurrency-registration-keeps-every-secret-masked"
                 registration-keeps-every-secret-masked)
    (t/run-check counting "concurrency-requests-survive-registration"
                 requests-survive-registration)
    (t/run-check counting "concurrency-features-count-every-request"
                 features-count-every-request)
    (t/run-check counting "concurrency-abandoned-attempt-leaves-its-call-alone"
                 abandoned-attempt-leaves-its-call-alone)
    (t/run-check counting "concurrency-abandoned-attempt-is-charged-to-its-operation"
                 abandoned-attempt-is-charged-to-its-operation)
    ;; Generated where an entity's load route has a parameter the mock selects.
    (when (io/resource "sdk/test/concurrency_testmode.clj")
      (t/run-check counting "concurrency-test-mode-requests"
                   #((requiring-resolve 'sdk.test.concurrency-testmode/test-mode-requests))))
    (println (str "concurrency: " @ran " check(s), " @failed " failed"))))
