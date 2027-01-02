;; ProjectName SDK concurrency tests - requests in flight at once on one
;; client. Each resolves its operation through the cache the client's root
;; context shares with every request, registers and cleans secrets through
;; the one registry the client holds, and updates the one record each of the
;; client's features keeps. Those that need an access token share one refresh
;; of it. An application may send them from the common pool.
(ns sdk.test.concurrency
  (:require [sdk.core :as core]
            [sdk.client :as client]
            [sdk.config :as config]
            [sdk.testutil :as t]
            [voxgig.struct :as vs]
            [clojure.java.io :as io]
            [clojure.string :as str])
  (:import [java.util.concurrent CompletableFuture ConcurrentLinkedQueue CountDownLatch CyclicBarrier
            Executors TimeoutException TimeUnit]))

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

;; A live client of this transport, or of one that answers at once.
(defn- live-sdk
  ([] (live-sdk (fn [_url _fetchdef]
                  [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm)
                          "json" (fn [] (vs/jm "ok" true)))
                   nil])
                (bare)))
  ([fetch features]
   (client/make-sdk
    (t/at-path
     (vs/jm "auth" (vs/jm "active" false)
            "base" "http://concurrency.test/api"
            "allow" (vs/jm "op" (vs/jt "direct"))
            "feature" features
            "system" (vs/jm "fetch" fetch))))))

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
   "idempotency" {:options ["methods" (vs/jt "GET" "POST")] :count ["_idempotency" "issued"]}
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
  (let [accessor (t/accessor entname)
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
;; it is. The attempt then writes on its call, as a wrapper does. The call does
;; `start` first, and the attempt `late` last.
(defn- held-feature [early & {:keys [start late] :or {start (fn [_ctx] nil) late (fn [_ctx] nil)}}]
  (let [[begun sent released ended] (repeatedly 4 #(CountDownLatch. 1))
        call (atom nil)
        attempt (fn [inner ctx url fetchdef]
                  (.countDown ^CountDownLatch begun)
                  (when early (await-latch released))
                  (try (inner ctx url fetchdef)
                       (finally
                         (doseq [live (written ctx (vs/getprop fetchdef "headers"))]
                           (.put ^java.util.Map live held-mark true))
                         (late ctx)
                         (.countDown ^CountDownLatch ended))))]
    {:early early :begun begun :sent sent :released released :ended ended :call call
     :feature
     (atom {:name "held" :version "0.0.1" :active true
            "init" (fn [ctx _options]
                     (let [utility (core/oget ctx :utility)]
                       (core/oset! utility :fetcher (partial attempt (core/oget utility :fetcher)))))
            "PrePoint" (fn [ctx] (start ctx))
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
        accessor (t/accessor entname)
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

;; Has a call's entity hand out a link to a file as its url, as a model says it.
(defn- linked! [ctx]
  (let [config (vs/clone (core/oget ctx :config))]
    (vs/setpath config (vs/jt "entity" (core/entity-get-name (core/oget ctx :entity)) "links") (vs/jt "url"))
    (core/oset! ctx :config config)))

;; An attempt the deadline gave up on masks the links its call held when it
;; started, whatever the caller does with its entity since. What the attempt is
;; told for itself stays with it.
(defn- abandoned-attempt-keeps-its-secrets-to-itself []
  (when-let [entname (held-lister "secrets of a call" "feature.timeout.ms" "feature.timeout.now")]
    (dotimes [round abandoned-rounds]
      (let [link (str "https://files.example.test/e1?sig=" (added-secret round 0 0))
            known (added-secret round 1 0)
            told (added-secret round 2 0)
            shown (atom [])
            held (held-feature (odd? round)
                               :start (fn [ctx]
                                        (linked! ctx)
                                        ((:data-set (core/oget ctx :entity)) (vs/jm "url" link))
                                        (core/ucall ctx :clean-add-call known))
                               :late (fn [ctx]
                                       (core/ucall ctx :clean-add-call told)
                                       (swap! shown conj (core/ucall ctx :clean (str/join " " [known told link])))))
            _ (held-list held entname 5)
            call @(:call held)]
        ((:data-set (core/oget call :entity)) (vs/jm "id" "e2"))
        (land! held)
        (t/is-eq @shown ["[redacted] [redacted] [redacted]"] "the attempt shows")
        (t/is-false (core/ucall call :clean-secret "x-note" told) "the caller masks what the attempt was told")))))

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

;; More calls than the common pool has workers.
(def ^:private crowd (* 4 (max 2 (.availableProcessors (Runtime/getRuntime)))))

;; Runs the work as a task of the common pool.
(defn- pooled ^CompletableFuture [work]
  (CompletableFuture/supplyAsync (reify java.util.function.Supplier (get [_] (work)))))

;; What these gave within 20 seconds, nil for one under way still.
(defn- given [futures]
  (let [end (+ (System/currentTimeMillis) 20000)]
    (mapv (fn [^CompletableFuture one]
            (try (.get one (max 1 (- end (System/currentTimeMillis))) TimeUnit/MILLISECONDS)
                 (catch TimeoutException _ nil)))
          futures)))

(defn- succeeded? [res] (true? (vs/getprop res "ok")))

;; Calls from the common pool whose transport needs a worker of it too: a call
;; that waits for its attempt leaves it one.
(defn- calls-leave-the-common-pool-a-worker []
  (if-let [lacking (first (remove #(let [entry (core/OPTION %)] (and (some? entry) (nil? (:retired entry))))
                                  ["feature.timeout.active" "feature.timeout.ms"]))]
    (println (str "workers: skipped, this SDK takes no " lacking " option"))
    (let [sdk (live-sdk (fn [url fetchdef] (.join (pooled #((feature-fetch nil) url fetchdef))))
                        (vs/setprop (bare) "timeout" (vs/jm "active" true "ms" 5000)))
          answered (->> (repeatedly crowd #(pooled (fn [] (client/direct sdk (vs/jm "path" "p")))))
                        doall given (filter succeeded?) count)]
      (println (str "workers: " answered " of " crowd
                    " calls from a shared pool answered by a transport that needs it"))
      (t/is-eq answered crowd "calls answered"))))

(def ^:private stale "STALE-TOKEN")

;; Whether a request carries the token: in its URL, in a header, or as the key
;; half of a Basic pair.
(defn- carries? [url fetchdef token]
  (let [pair? (fn [text]
                (when-let [[_ pair] (re-find #"(?i)^Basic (\S+)$" text)]
                  (try (str/starts-with? (String. (.decode (java.util.Base64/getDecoder) ^String pair) "UTF-8")
                                         (str token ":"))
                       (catch IllegalArgumentException _ false))))]
    (boolean (some #(or (str/includes? % token) (pair? %))
                   (map str (cons url (vals (or (vs/getprop fetchdef "headers") {}))))))))

;; A token endpoint, and an API that refuses `stale` except on a path ending in
;; /fine. A refresh takes 10 ms, or waits for `release` where there is one, and
;; answers the next token, or 300 ms and a 503 while `failing` is set. A request
;; carrying `stale` is refused once `held` such requests have come, the nth of
;; them n times gapms later. Where it `rotates`, it takes each refresh token
;; once, answering with the next, and the API refuses ACCESS0 too. A refresh
;; does `refreshing` first.
(defn- token-api [& {:keys [held gapms release rotates refreshing]
                     :or {held 0 gapms 0 refreshing (fn [] nil)}}]
  (let [[refreshed refused] (repeatedly #(atom 0))
        sent (atom [])
        [failing running] (repeatedly #(atom false))
        expires (atom 3600)
        entered (CountDownLatch. 1)
        holding (CountDownLatch. (int held))
        answer (fn [status body]
                 [(vs/jm "status" status "statusText" (if (= 200 status) "OK" "Refused")
                         "headers" (vs/jm "content-type" "application/json")
                         "json" (fn [] body))
                  nil])
        refresh (fn [fetchdef]
                  (let [n (dec (swap! refreshed inc))
                        token (second (re-find #"\"refresh_token\":\"([^\"]+)\"" (str (vs/getprop fetchdef "body"))))
                        spent (and rotates (not= token (if (zero? n) "REFRESH01" (str "ROTATED" (dec n)))))
                        fails (or spent @failing)]
                    (swap! sent conj token)
                    (reset! running true)
                    (.countDown entered)
                    (refreshing)
                    (if (some? release)
                      (.await ^CountDownLatch release 5 TimeUnit/SECONDS)
                      (Thread/sleep (if fails 300 10)))
                    (reset! running false)
                    (if fails
                      (answer (if spent 401 503) (vs/jm))
                      (answer 200 (cond-> (vs/jm "access_token" (str "ACCESS" n) "expires_in" @expires)
                                    rotates (vs/setprop "refresh_token" (str "ROTATED" n)))))))
        refuses (if rotates [stale "ACCESS0"] [stale])
        refuse (fn []
                 (let [n (dec (swap! refused inc))]
                   (.countDown holding)
                   (.await holding 10 TimeUnit/SECONDS)
                   (Thread/sleep (long (* n gapms)))
                   (answer 401 (vs/jm))))]
    {:refreshed refreshed :sent sent :refused refused :failing failing :running running
     :expires expires :entered entered :release release
     :fetch (fn [url fetchdef]
              (let [path (first (str/split url #"\?" 2))]
                (cond
                  (str/ends-with? path "/auth/token") (refresh fetchdef)
                  (and (some #(carries? url fetchdef %) refuses) (not (str/ends-with? path "/fine"))) (refuse)
                  :else (answer 200 (vs/jm "ok" true)))))}))

;; Whether the secrets tests can run on this SDK, having said why after label
;; where they cannot.
(defn- secrets-run? [label]
  (let [shared (config/shared-config)
        skip (cond
               (nil? (vs/getprop (vs/getprop shared "feature") "secrets")) "this SDK lacks the secrets feature"
               (not (vs/ismap (vs/getprop (t/at-home (vs/getprop shared "options")) "auth")))
               "this SDK's config declares no auth, so it places no credential"
               (nil? (t/keyed)) t/UNKEYED)]
    (when skip (println (str label ": skipped, " skip)))
    (nil? skip)))

;; As secrets-run?, for a test of calls the timeout feature limits.
(defn- limited-run? [label]
  (when (secrets-run? label)
    (or (some? (vs/getprop (vs/getprop (config/shared-config) "feature") "timeout"))
        (println (str label ": skipped, this SDK lacks the timeout feature")))))

;; A live client whose secrets feature refreshes its tokens from api, holding
;; `token` to start with where one is given. With ms, each call ends after that.
(defn- secrets-client [api token & [ms]]
  (client/make-sdk
   (t/at-path
    (t/keyed
     (doto ^java.util.Map (t/credential token nil (t/scheme-of (t/keyed)))
       (.putAll (vs/jm "base" "http://concurrency.test/api"
                       "allow" (vs/jm "op" (vs/jt "direct"))
                       "system" (vs/jm "fetch" (:fetch api))
                       "feature" (doto (bare)
                                   (cond-> (some? ms) (vs/setprop "timeout" (vs/jm "active" true "ms" ms)))
                                   (vs/setprop "secrets"
                                               (vs/jm "active" true
                                                      "name" "refresh_token"
                                                      "providers" (vs/jt (vs/jm "kind" "memory"
                                                                                "values" (vs/jm "REFRESH_TOKEN" "REFRESH01")))
                                                      "exchange" (vs/jm "active" true "grant" "refresh_token"
                                                                        "url" "http://concurrency.test/api/auth/token"
                                                                        "request" "refresh_token" "response" "access_token"
                                                                        "statuses" (vs/jt 401) "retries" 1)))))))))))

;; The client's secrets feature: the atom of what it holds.
(defn- secrets-of [sdk] ((requiring-resolve 'sdk.feature.secrets/of) sdk))

;; Requests on `width` threads released together, thread n after n times
;; staggerms, and what each answered.
(defn- secrets-requests [sdk staggerms]
  (let [answers (object-array width)
        thrown (at-once (fn [n]
                          (Thread/sleep (long (* n staggerms)))
                          (aset answers n (client/direct sdk (vs/jm "path" (str "p" n))))))]
    (t/is-true (empty? thrown) (str "threw: " (pr-str thrown)))
    (vec answers)))

;; What each request answered: a result carries its client, which does not print.
(defn- told [answers]
  (str/join "; " (map #(if (succeeded? %) "ok" (str (vs/getprop % "status") " " (core/err-msg (vs/getprop % "err"))))
                      answers)))

;; First requests at once on one client while its token endpoint fails: they
;; make one refresh between them and each fails with its error, and the first
;; request after it refreshes again.
(defn- first-requests-share-one-failed-refresh []
  (when (secrets-run? "refresh")
    (let [api (token-api)
          _ (reset! (:failing api) true)
          sdk (secrets-client api nil)
          answers (secrets-requests sdk 0)
          first-refreshes @(:refreshed api)
          shared (count (filter #(str/includes? (str (core/err-msg (vs/getprop % "err"))) "token exchange failed: 503")
                                answers))
          _ (reset! (:failing api) false)
          after (client/direct sdk (vs/jm "path" "next"))]
      (println (str "refresh: " shared " of " width " first requests shared " first-refreshes
                    " failed refresh(s)"))
      (t/is-eq first-refreshes 1 "refreshes by the first requests")
      (t/is-eq shared width (str "first requests failed with the refresh's error: " (told answers)))
      (t/is-true (succeeded? after) (str "the request after the failure: " (told [after])))
      (t/is-eq @(:refreshed api) 2 "refreshes"))))

;; Requests at once whose token the API refuses, each refusal answered later
;; than the last: they make one refresh between them.
(defn- refused-requests-share-one-refresh []
  (when (secrets-run? "refusal")
    (let [api (token-api :held width :gapms 5)
          answers (secrets-requests (secrets-client api stale) 0)]
      (println (str "refusal: " (count (filter succeeded? answers)) " of " @(:refused api)
                    " refused requests shared " @(:refreshed api) " refresh(s)"))
      (t/is-eq @(:refused api) width "requests refused")
      (t/is-true (every? succeeded? answers) (told answers))
      (t/is-eq @(:refreshed api) 1 "refreshes"))))

;; Requests begun one after another while a token is refreshed, each carrying
;; the token held when it began: a request refused for its token takes the
;; token refreshed since, rather than refreshing again.
(defn- requests-compare-the-token-they-sent []
  (when (secrets-run? "placement")
    (let [api (token-api)
          answers (secrets-requests (secrets-client api stale) 5)]
      (println (str "placement: " (count (filter succeeded? answers)) " of " width
                    " requests made while a token was refreshed shared " @(:refreshed api) " refresh(s)"))
      (t/is-true (every? succeeded? answers) (told answers))
      (t/is-eq @(:refreshed api) 1 "refreshes"))))

;; Requests begun one after another once the token is past its life: they make
;; one renewal between them.
(defn- renewals-share-one-refresh []
  (when (secrets-run? "renewal")
    (let [api (token-api)
          _ (reset! (:expires api) 1)
          sdk (secrets-client api nil)
          start (client/direct sdk (vs/jm "path" "start"))
          before @(:refreshed api)
          _ (reset! (:expires api) 3600)
          _ (Thread/sleep 1100)
          answers (secrets-requests sdk 5)
          renewed (- @(:refreshed api) before)]
      (println (str "renewal: " (count (filter succeeded? answers)) " of " width
                    " requests past their token's life shared " renewed " refresh(s)"))
      (t/is-true (succeeded? start) (str "the first request: " (told [start])))
      (t/is-true (every? succeeded? answers) (told answers))
      (t/is-eq renewed 1 "renewals"))))

;; A call its time limit stops while it refreshes, at an endpoint that takes
;; each refresh token once: the refresh goes on, and the refresh token its
;; answer gives is the one sent next.
(defn- a-refresh-outlives-the-call-that-started-it []
  (when (limited-run? "stopped")
    (let [api (token-api :rotates true :release (CountDownLatch. 1))
          sdk (secrets-client api nil 500)
          stopped (client/direct sdk (vs/jm "path" "stopped"))
          _ (.countDown ^CountDownLatch (:release api))
          answers (secrets-requests sdk 0)]
      (println (str "stopped: " (count (filter succeeded? answers)) " of " width
                    " requests answered after a call's limit stopped it refreshing, " (count @(:sent api))
                    " refresh token(s) sent once each"))
      (t/is-true (str/includes? (told [stopped]) "timeout of 500ms") (told [stopped]))
      (t/is-true (every? succeeded? answers) (told answers))
      (t/is-eq @(:sent api) ["REFRESH01" "ROTATED0"] "refresh tokens sent"))))

;; A refresh its endpoint never answers ends at a limit of its own, and the next
;; request refreshes again.
(defn- a-refresh-without-an-answer-ends []
  (when (limited-run? "unanswered")
    (let [api (token-api :release (CountDownLatch. 1))
          sdk (secrets-client api nil 3000)
          _ (swap! (secrets-of sdk) assoc :refreshlimit 200)
          answers (secrets-requests sdk 0)
          ended (count (filter #(str/includes? (told [%]) "no answer in 200ms") answers))
          _ (.countDown ^CountDownLatch (:release api))
          after (client/direct sdk (vs/jm "path" "next"))]
      (println (str "unanswered: " ended " of " width " requests ended with a refresh that got no answer"))
      (t/is-eq ended width (told answers))
      (t/is-true (succeeded? after) (str "the request after: " (told [after])))
      (t/is-eq @(:refreshed api) 2 "refreshes"))))

;; A refresh has no less time than the calls that wait for it, and no limit
;; where they have none.
(defn- a-refresh-has-the-time-of-its-calls []
  (when (limited-run? "limit")
    (t/is-eq (mapv #(:refreshlimit @(secrets-of (secrets-client (token-api) nil %))) [500 45500 0 nil])
             [30000 45500 nil nil] "a refresh's limit by its calls'")))

;; First requests at once while the program holds every thread of the agents' pool.
(defn- a-refresh-takes-no-pooled-thread []
  (when (limited-run? "pooled")
    (let [before clojure.lang.Agent/soloExecutor
          pool (Executors/newFixedThreadPool width)
          free (CountDownLatch. 1)
          api (token-api)
          sdk (secrets-client api nil 3000)]
      (try
        (dotimes [_ width] (.execute pool ^Runnable (fn [] (.await free))))
        (set-agent-send-off-executor! pool)
        (let [answers (secrets-requests sdk 0)]
          (t/is-true (every? succeeded? answers) (told answers))
          (t/is-eq @(:refreshed api) 1 "refreshes"))
        (finally
          (set-agent-send-off-executor! before)
          (.countDown free)
          (.shutdown pool))))))

;; A request that needs no refresh is answered while one runs.
(defn- a-request-needing-no-refresh-waits-for-none []
  (when (secrets-run? "waiting")
    (let [api (token-api :release (CountDownLatch. 1))
          sdk (secrets-client api stale)
          refused (future (client/direct sdk (vs/jm "path" "refused")))
          entered (.await ^CountDownLatch (:entered api) 10 TimeUnit/SECONDS)
          fine (client/direct sdk (vs/jm "path" "fine"))
          during (and entered (succeeded? fine) @(:running api))]
      (.countDown ^CountDownLatch (:release api))
      (let [answers [fine @refused]]
        (println (str "waiting: " (if during 1 0) " of 1 requests needing no refresh answered while one ran"))
        (t/is-true during (str "answered once the refresh ended: " (told answers)))
        (t/is-true (every? succeeded? answers) (told answers))
        (t/is-eq @(:refreshed api) 1 "refreshes")))))

;; Requests that a worker of the common pool has queued when it refreshes: a
;; transport that waits there for its answer runs them on top of the wait, and
;; each needs the refresh.
(defn- queued-requests-share-one-refresh []
  (when (secrets-run? "queued")
    (let [begun (CountDownLatch. 1)
          api (token-api :refreshing (fn []
                                       (.countDown begun)
                                       (.join (.completeOnTimeout (CompletableFuture.) nil 50 TimeUnit/MILLISECONDS))))
          sdk (secrets-client api nil)
          answers (vec (repeatedly crowd #(CompletableFuture.)))
          answer! (fn [n] (.complete ^CompletableFuture (answers n) (client/direct sdk (vs/jm "path" "p"))))
          _ (pooled (fn []
                      (doseq [n (range 1 crowd)]
                        (pooled (fn [] (.await begun) (answer! n))))
                      (answer! 0)))
          succeeded (count (filter succeeded? (given answers)))]
      (println (str "queued: " succeeded " of " crowd " requests from a shared pool shared "
                    @(:refreshed api) " refresh(s)"))
      (t/is-eq succeeded crowd "requests succeeded")
      (t/is-eq @(:refreshed api) 1 "refreshes"))))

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
    (t/run-check counting "concurrency-abandoned-attempt-keeps-its-secrets-to-itself"
                 abandoned-attempt-keeps-its-secrets-to-itself)
    (t/run-check counting "concurrency-abandoned-attempt-is-charged-to-its-operation"
                 abandoned-attempt-is-charged-to-its-operation)
    (t/run-check counting "concurrency-calls-leave-the-common-pool-a-worker"
                 calls-leave-the-common-pool-a-worker)
    (t/run-check counting "concurrency-first-requests-share-one-failed-refresh"
                 first-requests-share-one-failed-refresh)
    (t/run-check counting "concurrency-refused-requests-share-one-refresh"
                 refused-requests-share-one-refresh)
    (t/run-check counting "concurrency-requests-compare-the-token-they-sent"
                 requests-compare-the-token-they-sent)
    (t/run-check counting "concurrency-renewals-share-one-refresh"
                 renewals-share-one-refresh)
    (t/run-check counting "concurrency-a-request-needing-no-refresh-waits-for-none"
                 a-request-needing-no-refresh-waits-for-none)
    (t/run-check counting "concurrency-a-refresh-outlives-the-call-that-started-it"
                 a-refresh-outlives-the-call-that-started-it)
    (t/run-check counting "concurrency-a-refresh-without-an-answer-ends"
                 a-refresh-without-an-answer-ends)
    (t/run-check counting "concurrency-a-refresh-has-the-time-of-its-calls"
                 a-refresh-has-the-time-of-its-calls)
    (t/run-check counting "concurrency-a-refresh-takes-no-pooled-thread"
                 a-refresh-takes-no-pooled-thread)
    ;; Generated where an entity's load route has a parameter the mock selects.
    (when (io/resource "sdk/test/concurrency_testmode.clj")
      (t/run-check counting "concurrency-test-mode-requests"
                   #((requiring-resolve 'sdk.test.concurrency-testmode/test-mode-requests))))
    (t/run-check counting "concurrency-queued-requests-share-one-refresh"
                 queued-requests-share-one-refresh)
    (println (str "concurrency: " @ran " check(s), " @failed " failed"))))
