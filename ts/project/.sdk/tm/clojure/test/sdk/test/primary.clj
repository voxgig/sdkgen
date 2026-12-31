;; ProjectName SDK primary utility tests — the utility object exposes every
;; pipeline member and the vendored struct library, and a few core behaviours.
(ns sdk.test.primary
  (:require [sdk.core :as core]
            [sdk.client :as client]
            [sdk.config :as config]
            [sdk.schema :as schema]
            [sdk.testutil :as t]
            [sdk.test.omni :as omni]
            [voxgig.struct :as vs]
            [clojure.string :as str])
  (:import [java.util Map]))

;; THE SHARED CORPUS.
;;
;; The checks below assert against inputs written here; this drives
;; .sdk/test/test.json -> "primary" through the same utilities, so the cases
;; cannot drift from the reference implementation. That is what moves clojure
;; from the MIRRORED parity tier to FULL — a mirrored suite cannot notice a
;; corpus case that changed, or one that was added.

(def ^:private CORPUS "SDKREL/.sdk/test/test.json")

(defn- lower-headers [m]
  ;; Header names arrive in any case and the contract is lowercase; the SDK
  ;; copies them verbatim, so the driver normalises, as the lua reference does.
  (when (vs/ismap m)
    (let [out (vs/jm)]
      (doseq [k (vs/keysof m)] (vs/setprop out (core/lower k) (vs/getprop m k)))
      out)))

(defn- neutral
  "A struct map with STRING keys, from this port's keyword-keyed atom.

   spec/result/response are atoms wrapping {:base ... :status-text ...}; the
   corpus is camelCase and string-keyed, so a raw deref matches nothing.
   status-text is spelled statusText here for the same reason."
  [v]
  (let [m (if (instance? clojure.lang.Atom v) (deref v) v)]
    (if-not (map? m)
      m
      (let [out (vs/jm)]
        (doseq [[k val] m]
          (let [ks (if (keyword? k) (name k) (str k))
                ks (case ks "status-text" "statusText" ks)
                v0 (if (instance? clojure.lang.Atom val) (deref val) val)
                ;; An SDK error object is keyword-keyed with :msg; the contract
                ;; spells it err.message, so a raw copy reads null.
                v1 (if (and (map? v0) (core/sdk-error? v0))
                     (vs/jm "message" (str (:msg v0)))
                     v0)]
            (vs/setprop out ks v1)))
        out))))

(defn- publish-ctx
  "Write the mutated spec/result/response back onto the corpus map.

   The match reads entry.ctx — the raw corpus map — while the utilities mutate
   the live objects hanging off the context, so without this every ctx.*
   assertion reads null."
  [ctxmap ctx]
  (doseq [[k kw] [["spec" :spec] ["result" :result] ["response" :response]
                  ["err" :err]]]
    (when-let [v (core/oget ctx kw)]
      (vs/setprop ctxmap k (neutral v))))
  ctxmap)

(defn- corpus-ctx
  "A LIVE context from a corpus map: the utilities read and MUTATE spec, result
   and response, so a bare map leaves them nothing to work on.

   The context is an ATOM here, not a struct map — core/oget and core/oset!
   with KEYWORD keys are its accessors, and vs/setprop on it silently does
   nothing."
  [sdk utility ctxmap]
  (let [ctxmap (if (vs/ismap ctxmap) ctxmap (vs/jm))
        opname (vs/getprop ctxmap "opname")
        ctx (core/make-context
              (vs/jm "opname" (or opname "") "client" sdk "utility" utility) nil)]
    (when (nil? (core/oget ctx :options))
      (core/oset! ctx :options (core/client-options sdk)))
    (when-let [sp (vs/getprop ctxmap "spec")]
      (when (vs/ismap sp) (core/oset! ctx :spec (core/make-spec sp))))
    (when-let [rs (vs/getprop ctxmap "result")]
      (when (vs/ismap rs) (core/oset! ctx :result (core/make-result rs))))
    (when-let [rp (vs/getprop ctxmap "response")]
      (when (vs/ismap rp)
        (let [resp (core/make-response rp)]
          (when-let [lh (lower-headers (vs/getprop rp "headers"))]
            (core/oset! resp :headers lh))
          ;; result-body reads the response's json thunk, not its body; the
          ;; corpus supplies a plain body, so wrap it as the other drivers do.
          (when-let [b (vs/getprop rp "body")]
            (core/oset! resp :json (fn [] b)))
          (core/oset! ctx :response resp))))
    (doseq [[k kw] [["point" :point] ["reqdata" :reqdata]
                    ["reqmatch" :reqmatch] ["data" :data]]]
      (when-let [v (vs/getprop ctxmap k)] (core/oset! ctx kw v)))
    ;; A context starts with no step output; a case may set some, such as the auth step's mark.
    (when-let [o (vs/getprop ctxmap "out")]
      (when (vs/ismap o) (.putAll ^java.util.Map (deref (core/ctx-out ctx)) ^java.util.Map o)))
    ctx))

(defn run [rec]
  (let [sdk (client/test-sdk nil nil)
        utility (core/get-utility sdk)]

    (t/run-check rec "primary-utility-members-exist"
      (fn [] (doseq [k [:clean :done :make-error :feature-add :feature-hook :feature-init :fetcher
                        :make-fetch-def :make-context :make-options :make-request :make-response :make-result
                        :make-point :make-spec :make-url :param :prepare-auth :prepare-body :prepare-headers
                        :prepare-method :prepare-params :prepare-path :prepare-query :result-basic :result-body
                        :result-headers :transform-request :transform-response]]
               (t/is-some (get (deref utility) k) (str "utility " k)))))

    (t/run-check rec "primary-struct-exposed"
      (fn [] (let [s (:struct (deref utility))]
               (t/is-true (some? s) "struct present")
               (doseq [k [:clone :getprop :getpath :setprop :setpath :merge :walk :inject :transform
                          :validate :select :items :keysof :escre :escurl :join :jsonify :stringify :typify
                          :getelem :delprop :haskey :size :isempty :isnode :ismap :islist]]
                 (t/is-true (fn? (get s k)) (str "struct " k))))))

    (t/run-check rec "primary-prepare-method"
      (fn [] (let [ctx (core/make-context (vs/jm "opname" "create" "client" sdk "utility" utility) nil)]
               (t/is-eq ((core/uget ctx :prepare-method) ctx) "POST" "POST"))))

    (t/run-check rec "primary-prepare-path"
      (fn [] (let [ctx (core/make-context (vs/jm "opname" "load" "client" sdk "utility" utility) nil)]
               (core/oset! ctx :point (vs/jm "parts" (vs/jt "api" "planet" "{id}") "args" (vs/jm "params" (vs/jt))))
               (t/is-eq ((core/uget ctx :prepare-path) ctx) "api/planet/{id}" "path"))))

    (t/run-check rec "primary-make-fetch-def"
      (fn [] (let [ctx (core/make-context (vs/jm "opname" "load" "client" sdk "utility" utility) nil)]
               (core/oset! ctx :options (core/client-options sdk))
               (core/oset! ctx :spec (core/make-spec (vs/jm "base" "http://localhost:8080" "prefix" "/api"
                                                           "path" "items/{id}" "suffix" ""
                                                           "params" (vs/jm "id" "item01") "query" (vs/jm)
                                                           "headers" (vs/jm "content-type" "application/json")
                                                           "method" "GET" "step" "start")))
               (core/oset! ctx :result (core/make-result (vs/jm)))
               (let [[fetchdef err] ((core/uget ctx :make-fetch-def) ctx)]
                 (t/is-nil err "no err")
                 (t/is-eq (vs/getprop fetchdef "method") "GET" "GET")
                 (t/is-true (str/includes? (str (vs/getprop fetchdef "url")) "/api/items/item01") "url includes")))))

    (t/run-check rec "primary-make-fetch-def-compact-body"
      (fn [] (let [ctx (core/make-context (vs/jm "opname" "create" "client" sdk "utility" utility) nil)
                   fetch (fn [body]
                           (core/oset! ctx :spec (core/make-spec (vs/jm "base" "http://localhost:8080" "prefix" ""
                                                                       "path" "items" "suffix" "" "params" (vs/jm)
                                                                       "query" (vs/jm) "headers" (vs/jm)
                                                                       "method" "POST" "step" "start" "body" body)))
                           (let [[fetchdef err] ((core/uget ctx :make-fetch-def) ctx)]
                             (t/is-nil err "no err")
                             (vs/getprop fetchdef "body")))]
               (core/oset! ctx :options (core/client-options sdk))
               (core/oset! ctx :result (core/make-result (vs/jm)))
               (t/is-eq (fetch (vs/jm "thing" (vs/jm "items" (vs/jt 1 true (vs/jm "box" "a  b")))))
                        "{\"thing\":{\"items\":[1,true,{\"box\":\"a  b\"}]}}" "no indentation")
               ;; A string or bytes on a point that declares no JSON body go as given.
               (doseq [given ["{\n  \"box\": 1\n}" (.getBytes "{\n  }" "UTF-8")]]
                 (t/is-true (identical? given (fetch given)) "as given")))))

    (t/run-check rec "primary-make-fetch-def-number-digits"
      (fn [] (let [ctx (core/make-context (vs/jm "opname" "create" "client" sdk "utility" utility) nil)]
               (core/oset! ctx :options (core/client-options sdk))
               (core/oset! ctx :spec (core/make-spec (vs/jm "base" "http://localhost:8080" "prefix" ""
                                                           "path" "items" "suffix" "" "params" (vs/jm)
                                                           "query" (vs/jm) "headers" (vs/jm)
                                                           "method" "POST" "step" "start"
                                                           "body" (vs/jm "n" (vs/jt 1234567.89 0.1234567890123456
                                                                                    9007199254740993)))))
               (core/oset! ctx :result (core/make-result (vs/jm)))
               (let [[fetchdef err] ((core/uget ctx :make-fetch-def) ctx)]
                 (t/is-nil err "no err")
                 (t/is-eq (vs/getprop fetchdef "body")
                          "{\"n\":[1234567.89,0.1234567890123456,9007199254740993]}" "every digit")))))
    nil))

;; What a case that gives no option expects: this SDK's own defaults, which
;; its project may set.
(defn- own-defaults [^Map out ^Map spec]
  (let [own (java.util.LinkedHashMap.)]
    (doseq [[k v] (vec (seq out))]
      (.put own k (if (instance? Map v) (own-defaults v (.get spec k)) (.get spec k))))
    own))

;; The options a case gives, by id or by a former path, where this SDK sets
;; them, with what make-options returns; an error naming an option by a former
;; name names it by today's.
(defn- translated-corpus [^Map spec]
  (doseq [[name section] (vec (seq spec)) :when (instance? Map section)]
    (let [setup (t/walk section "DEF.setup")]
      (when (instance? Map setup)
        (doseq [k (vec (keys setup))]
          (.put ^Map setup k (t/translated (.get ^Map setup k))))))
    (doseq [group (vec (vals section))
            :let [entries (when (instance? Map group) (.get ^Map group "set"))]
            :when (instance? java.util.List entries)
            kase (vec entries) :when (instance? Map kase)]
      (doseq [holder [(.get ^Map kase "ctx") (.get ^Map kase "in") (t/walk kase "in.config")]
              :when (and (instance? Map holder) (instance? Map (.get ^Map holder "options")))]
        (.put ^Map holder "options" (t/translated (.get ^Map holder "options"))))
      (let [match (.get ^Map kase "match")]
        (when (and (= "makeOptions" name) (instance? Map match) (some? (.get ^Map match "out")))
          (let [out (t/translated (.get ^Map match "out"))
                given (some #(let [opts (t/walk kase %)] (and (instance? Map opts) (seq opts)))
                            ["in.options" "in.config.options"])]
            (.put ^Map match "out" (if given out (own-defaults out (core/json-parse schema/optspec-data)))))))
      (when (string? (.get ^Map kase "err"))
        (.put ^Map kase "err" (t/renamed-text (.get ^Map kase "err"))))))
  spec)

;; Where a client's credential goes, as prepare-auth places it on a blank spec.
;; A context with no options of its own reads the client's option table.
(defn- credential [sdk]
  (let [utility (core/get-utility sdk)
        spec (core/make-spec (vs/jm "headers" (vs/jm) "query" (vs/jm) "step" "s"))
        ctx (doto (core/make-context (vs/jm "client" sdk "utility" utility "opname" "load") nil)
              (core/oset! :spec spec))
        placed (try (nil? (second ((get (deref utility) :prepare-auth) ctx)))
                    (catch Throwable _ false))]
    (when placed
      (some (fn [[where kw]]
              (when-let [name (first (vs/keysof (core/oget spec kw)))]
                {:where where :name name}))
            [["headers" :headers] ["query" :query]]))))

;; Rename the corpus's `headers` bag to the real container, and the
;; `authorization` key inside it to the real credential name. Applied only to
;; the prepareAuth section, so real header assertions elsewhere are untouched.
(defn- retarget [node cred]
  (cond
    (map? node) (reduce (fn [out k]
                          (if (= "headers" k)
                            (let [bag (get node k)]
                              (assoc out (:where cred)
                                     (reduce (fn [b bk]
                                               (assoc b (if (= "authorization" bk) (:name cred) bk)
                                                      (retarget (get bag bk) cred)))
                                             (array-map) (if (map? bag) (keys bag) []))))
                            (assoc out k (retarget (get node k) cred))))
                        (array-map) (keys node))
    (sequential? node) (mapv #(retarget % cred) node)
    :else node))

;; The clean settings a case is written for, whatever this project sets.
(defn- cleaning []
  (vs/jm "active" true "hint" 0 "mask" "[redacted]" "min" 4
         "keys" (vs/jt "key" "secret" "token" "refresh" "password" "passwd" "authorization"
                       "cookie" "credential" "signature")))

;; A call that holds what a case says it does: its client's clean settings, the
;; places of its entity's links, the entity's data, and the answer.
(defn- holding [sdk ^Map held]
  (let [clean (doto ^Map (cleaning) (.putAll (or (.get held "clean") {})))
        root (client/get-root-ctx (client/test-sdk nil (t/translated (vs/jm "clean" clean))))]
    (doto (corpus-ctx sdk (core/get-utility sdk) held)
      (core/oset! :cleancfg (core/oget root :cleancfg))
      (core/oset! :config (vs/jm "entity" (vs/jm "file" (vs/jm "links" (.get held "links")))))
      (core/oset! :entity {:_data (atom (.get held "data")) :get-name (constantly "file")}))))

(defn run-corpus
  "Drive every primary section of the shared corpus through this SDK.

   The engine is the VENDORED omni runner (sdk.test.omni), not a hand-written
   entry loop: each section names its corpus node and the subject that drives
   it, and omni decides whether the result, the match and the error
   expectations hold. omni raises on the first failing entry of a set, so a
   green section counts its whole set - counted at the SUBJECT, from
   sdk.test.omni's execution counter, and failed when it disagrees with the
   set handed over, so the number cannot survive a stopped engine."
  [rec]
  (let [alltests (omni/->omni (let [spec (core/json-parse (slurp CORPUS))]
                                (translated-corpus (.get ^Map spec "primary"))
                                spec))
        primary (get alltests "primary")
        sdk (client/test-sdk nil nil)
        mkrunner (omni/make-runner alltests sdk)
        utility (core/get-utility sdk)
        u (fn [k] (get (deref utility) k))
        setup-of (fn [nm] (omni/->struct (get-in primary [nm "DEF" "setup" "a"])))
        client-for (fn [nm] (let [su (setup-of nm)]
                              (if (vs/ismap su) (client/test-sdk nil su) sdk)))
        ;; make-spec and prepare-auth read defaults off the CLIENT, as the ts
        ;; reference does via client.options(), so a section's DEF.setup cannot
        ;; reach them through ctx options.
        spec-sdk (client-for "makeSpec")
        ;; The case sends its key as given: a scheme that encodes or signs it cannot.
        auth-setup (t/at-home (setup-of "prepareAuth"))
        auth-sdk (when-let [opts (t/keyed auth-setup t/RAW)]
                   (client/test-sdk nil (t/at-path opts)))
        ran (atom 0)
        npass (atom 0)
        fails (atom [])
        ;; One section, driven with a ctx built from the corpus entry.
        runset (fn [nm cl f & [basic]]
                 (let [node (or basic (get-in primary [nm "basic"]))]
                   (when (nil? node)
                     (throw (ex-info (str "corpus section missing: " nm) {})))
                   (swap! ran inc)
                   (let [rp (mkrunner nm)
                         testset (get node "set")
                         n (count testset)]
                     ;; A section whose `set` is present but empty runs nothing
                     ;; and raises nothing - no passes, and green. omni refuses
                     ;; that under a versioned spec (`checkset`, with an
                     ;; `empty: true` opt-out); the shared corpus is lenient v0,
                     ;; so it is refused here. A section with no `set` at all is
                     ;; left to omni, whose message for it is the better one.
                     (if (and (sequential? testset) (zero? n)
                              (not (true? (get node "empty"))))
                       (swap! fails conj [nm "corpus section has an empty set"])
                       (try
                       ;; omni APPLIES the resolved args, so an args-style entry
                       ;; calls the subject with more than one - variadic, and the
                       ;; extra arg reaches the section through `more`.
                       ;;
                         ;; `executed` is the engine's own count for this set
                         ;; (sdk.test.omni counts inside the subject wrapper),
                         ;; NOT the section's declared size: a number derived
                         ;; from the spec prints the same whether the engine ran
                         ;; or was never called, so it could never show a
                         ;; stoppage.
                         (let [executed (long (or ((:runsetflags rp) node {:name nm}
                                                   (fn [& as]
                                                     (let [ctxmap (first as)
                                                           more (second as)
                                                           ctx (corpus-ctx cl (core/get-utility cl) ctxmap)
                                                           out (f ctx ctxmap more)]
                                                       ;; ctxmap is the LIVE map behind omni's
                                                       ;; ctx view, so this write is what
                                                       ;; `match: {ctx: ...}` reads.
                                                       (publish-ctx ctxmap ctx)
                                                       out)))
                                                  0))]
                           (if (not= executed n)
                             (swap! fails conj
                                    [nm (str "the engine ran " executed " of the section's "
                                             n " entries")])
                             (swap! npass + executed)))
                         (catch Throwable err
                           (swap! fails conj [nm (or (ex-message err) (str err))])))))))
        argof (fn [ctxmap k] (vs/getprop ctxmap k))]

    (t/run-check rec "primary-corpus"
      (fn []
        (runset "done" sdk              (fn [c _ _2] ((u :done) c)))
        (runset "makeUrl" sdk           (fn [c _ _2] (first ((u :make-url) c))))
        ;; corpus-ctx carries no match, options, config or entity, so the op is
        ;; resolved here as resolve-op resolves it; a refusal is read as its code.
        (runset "makePoint" sdk
                (fn [c m _2]
                  (doseq [[k kw] [["match" :match] ["options" :options] ["config" :config]]]
                    (when-let [v (vs/getprop m k)] (core/oset! c kw v)))
                  (let [entname (or (vs/getprop (vs/getprop m "entity") "name") "")
                        opname (or (vs/getprop m "opname") "")
                        input (if (#{"update" "create" "patch"} opname) "data" "match")
                        opcfg (vs/getpath (core/oget c :config) (str "entity." entname ".op." opname))]
                    (core/oset! c :op (core/make-operation
                                        (vs/jm "entity" entname "name" opname "input" input
                                               "points" (vs/getprop opcfg "points"))))
                    (let [[point err] ((u :make-point) c)]
                      (if err (vs/jm "code" (core/err-code err)) point)))))
        (runset "makeRequest" sdk       (fn [c _ _2] (first ((u :make-request) c))))
        (runset "makeResponse" sdk      (fn [c _ _2] (first ((u :make-response) c))))
        (runset "makeSpec" spec-sdk     (fn [c _ _2] (first ((u :make-spec) c))))
        ;; Read from the config, never from a probe: a probe that finds no
        ;; credential is the regression this section exists to catch.
        (if (vs/ismap (vs/getprop (t/at-home (vs/getprop (config/shared-config) "options")) "auth"))
          (if (some? auth-sdk)
            ;; The corpus writes the credential as `headers.authorization`, a
            ;; placeholder pointed at the container and name this API uses.
            (if-let [cred (credential auth-sdk)]
              ;; The client's own option table, scheme and all, not the options
              ;; corpus-ctx copied from it.
              (runset "prepareAuth" auth-sdk (fn [c _ _2]
                                                (core/oset! c :options nil)
                                                (first ((u :prepare-auth) c)))
                      (when-not (and (= "headers" (:where cred)) (= "authorization" (:name cred)))
                        (retarget (get-in primary ["prepareAuth" "basic"]) cred)))
              (swap! fails conj ["prepareAuth" "prepare-auth placed no credential in headers or query"]))
            (println (str "PRIMARY-SKIP prepareAuth - "
                          (if (some? (t/keyed auth-setup)) t/UNRAW t/UNKEYED))))
          (println "PRIMARY-SKIP prepareAuth - this SDK's config declares no auth, so it places no credential"))
        (runset "prepareBody" sdk       (fn [c _ _2] ((u :prepare-body) c)))
        (runset "prepareHeaders" sdk    (fn [c _ _2] ((u :prepare-headers) c)))
        (runset "prepareMethod" sdk     (fn [c _ _2] ((u :prepare-method) c)))
        (runset "prepareParams" sdk     (fn [c _ _2] ((u :prepare-params) c)))
        (runset "preparePath" sdk       (fn [c _ _2] ((u :prepare-path) c)))
        (runset "prepareQuery" sdk      (fn [c _ _2] ((u :prepare-query) c)))
        (runset "resultBasic" sdk       (fn [c _ _2] (neutral ((u :result-basic) c))))
        (runset "resultBody" sdk        (fn [c _ _2] (neutral ((u :result-body) c))))
        (runset "resultHeaders" sdk     (fn [c _ _2] (neutral ((u :result-headers) c))))
        (runset "transformRequest" sdk  (fn [c _ _2] ((u :transform-request) c)))
        (runset "transformResponse" sdk (fn [c _ _2] ((u :transform-response) c)))
        (runset "makeOptions" sdk       (fn [c m _2]
                                         (core/oset! c :config (argof m "config"))
                                         ;; Test mode, so a case may leave out an option this SDK requires.
                                         (core/oset! c :options (t/place (vs/clone (or (argof m "options") (vs/jm)))
                                                                         (t/path-of "test.active") true))
                                         ((u :make-options) c)))
        (runset "makeContext" sdk       (fn [c _ _2]
                                         (let [op (core/oget c :op)]
                                           (vs/jm "op" (neutral op)))))
        (runset "makeError" sdk         (fn [c _ err] (first ((u :make-error) c err))))
        (runset "operator" sdk          (fn [_ m _2] (neutral (core/make-operation m))))
        (doseq [kind ["text" "link"]]
          (if-let [node (get-in primary ["clean" kind])]
            (runset "clean" sdk (fn [_ held _2] ((u :clean) (holding sdk held) (vs/getprop held "value"))) node)
            (println (str "PRIMARY-SKIP clean." kind " - this project's corpus has no such set"))))
        ;; The corpus names the parameter; param takes its record.
        (runset "param" sdk             (fn [c _ pd] ((u :param) c (if (string? pd) {:name pd} (core/param-def pd)))))

        (let [np @npass nf (count @fails)]
          (doseq [[nm msg] @fails] (println "PRIMARY-FAIL" nm "-" msg))
          (println "PRIMARY CORPUS: PASS" np " FAIL" nf)
          (t/is-true (< 0 @ran) "the primary corpus executed no sections")
          (t/is-true (< 0 np) "the primary corpus executed no cases")
          (t/is-true (= 0 nf) (str nf " primary corpus failures")))))))
