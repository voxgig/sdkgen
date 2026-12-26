;; ProjectName SDK construction test
;;
;; make-options over a config that declares a credential, its servers and its
;; features: a client without the credential is refused unless exempt, a server
;; is chosen by name, and an option set as an earlier release set it is
;; refused, naming what to set now. A client built with no credential, outside
;; test mode, as this SDK's config describes it: created, with its one request
;; carrying none, unless the project requires the credential, when
;; construction is refused.
(ns sdk.test.construction
  (:require [sdk.core :as core]
            [sdk.client :as client]
            [sdk.config :as config]
            [sdk.features :as features]
            [sdk.testutil :as t]
            [voxgig.struct :as vs]
            [clojure.string :as str]))

;; A base of its own, so the client takes the first scheme, not a server's.
(def ^:private keyless-base "https://keyless.example.test")

(defn- map-or [v alt] (if (vs/ismap v) v alt))
(defn- listed [v] (when (vs/islist v) (vec v)))
(defn- strs [v] (if (vs/islist v) (mapv str (vec v)) []))

;; The options the first scheme of this SDK reads its credential from, at
;; their ids, and where this SDK sets them.
(defn- scheme-bound-ids []
  (vec (take 2 (t/slot-ids (first (filterv vs/ismap (or (listed (vs/getprop (config/shared-config) "schemes")) [])))))))
(defn- scheme-bound [] (mapv t/path-of (scheme-bound-ids)))

;; The sets of schemes a client chooses between, in declared order.
(defn- sets
  ([] (sets (config/shared-config)))
  ([cfg] (filterv vs/ismap (or (listed (vs/getprop cfg "sets")) []))))

(defn- schemes-of [s] (filterv vs/ismap (or (listed (when (vs/ismap s) (vs/getprop s "scheme"))) [])))
(defn- set-name [s] (let [n (vs/getprop s "name")] (if (string? n) n "")))
(defn- signing? [s] (boolean (some #(= "hmac" (vs/getprop % "kind")) (schemes-of s))))
(defn- id-path [id] (or (:path (core/OPTION id)) id))
(defn- carried? [name] (some? (vs/getprop (vs/getprop (config/shared-config) "feature") name)))

;; What the first set is refused without and the options that set it, by
;; path, and whether it signs; the first scheme's where no set is declared.
(defn- first-set-facts [cfg]
  (let [first-set (first (sets cfg))
        scheme (map-or (first (listed (vs/getprop cfg "schemes"))) (vs/jm))]
    {:set first-set
     :required (if first-set
                 (mapv id-path (strs (vs/getprop first-set "credential")))
                 (or (listed (vs/getprop scheme "credential")) (listed (vs/getprop cfg "credential")) []))
     :needs (if first-set
              (mapv id-path (strs (vs/getprop first-set "option")))
              (mapv str (or (listed (vs/getprop scheme "needs")) (listed (vs/getprop cfg "needs")) [])))
     :signs (if first-set (signing? first-set) (= "hmac" (vs/getprop scheme "kind")))}))

;; A transport giving each request this status, and what it was given: each
;; request's URL, and its headers as spelled.
(defn- answering [status said]
  (let [sent (atom [])]
    [(fn [url fetchdef]
       (let [given (vs/getprop fetchdef "headers")]
         (swap! sent conj {:url (str url)
                           :headers (into {} (map (fn [k] [(str k) (str (vs/getprop given k))]))
                                          (if (vs/ismap given) (vs/keysof given) []))})
         [(vs/jm "status" status "statusText" said
                 "headers" (vs/jm "content-type" "application/json")
                 "body" "{}" "json" (fn [] (vs/jm)))
          nil]))
     sent]))

;; The values a request carries under a header name, however it is spelled.
(defn- values-of [wire name]
  (vec (for [[k v] (:headers wire) :when (= (core/fold-name k) (core/fold-name name))] v)))

;; A header name in lower case, and with its first letter upper case.
(defn- spellings [name]
  (let [lower (core/fold-name name)]
    [lower (str (str/upper-case (subs lower 0 1)) (subs lower 1))]))

(defn- fetching [fetch] (vs/jm "fetcher" (fn [_ctx url fetchdef] (fetch url fetchdef))))

(defn- keyless-opts [fetch]
  (t/at-path (vs/jm "base" keyless-base "utility" (fetching fetch))))

;; What a caller sets to switch auth off, as a refusal spells it.
(defn- auth-off [] (str "set " (t/path-of "auth.active") " to false"))

(defn- off [] (vs/jm "auth" (vs/jm "active" false)))

(defn- with-off [opts] (doto (vs/jm) (.putAll ^java.util.Map opts) (.putAll ^java.util.Map (off))))

;; The active feature that resolves the credential, in these options.
(defn- resolver [options]
  (some #(when (true? (t/walk options (t/path-of (str "feature." % ".active")))) %) ["secrets" "station"]))

;; Why a config that starts such a feature leaves the keyless tests nothing to prove.
(defn- resolved []
  (when-let [feature (resolver (client/options (client/make-sdk (t/at-path (with-off (vs/jm "base" keyless-base))))))]
    (str "keyless: skipped, the " feature " feature resolves the credential")))

;; The first of the servers the tests declare, by the name this SDK's own has
;; where it requires one.
(def ^:private NAMED (or (:example (core/OPTION "server.name")) "production"))

(defn- probe-config []
  (vs/jm "main" (vs/jm "name" "Probe")
         "feature" (vs/jm "secrets" (vs/jm) "test" (vs/jm))
         "options" (t/at-path (vs/jm "base" "https://{region}.api.example.test"
                                     "server" (vs/jm "variable" (vs/jm "region" "eu"))))
         "servers" (vs/jt (vs/jm "name" NAMED "url" "https://{region}.api.example.test"
                                 "variables" (vs/jm "region" "eu"))
                          (vs/jm "name" "sandbox" "url" "https://sandbox.example.test"))
         "credential" (apply vs/jt (scheme-bound))))

;; The probe's config with station generated beside secrets.
(defn- stationed-config []
  (let [cfg (probe-config)]
    (.put ^java.util.Map (.get ^java.util.Map cfg "feature") "station" (vs/jm))
    cfg))

;; What station's adopt path passes where the SDK does not generate station.
(defn- station [] (doto (features/base-feature) (swap! assoc :name "station")))

(defn- extend-retired? [] (some? (:retired (core/OPTION "extend"))))

;; What make-options makes of options under a config, each at its path. Returns [options ctx].
(defn- made [options cfg]
  (let [c (client/test-sdk nil nil)
        ctx (core/make-context (vs/jm "options" options "config" cfg
                                      "client" c "utility" (client/get-utility c))
                               nil)]
    [(core/u-make-options ctx) ctx]))

;; make-options over a config of the test's own, the options placed where this
;; SDK sets them, unless given as they stand. A base or a scheme filled in here
;; would replace the config's. Returns [options ctx].
(defn- construct
  ([options] (construct options nil false))
  ([options cfg] (construct options cfg false))
  ([options cfg given]
   (let [[opts ctx] (made (if given options
                            (t/filled (t/as-given options) (t/path-of "base") (t/path-of "auth.scheme")))
                          (or cfg (probe-config)))]
     [(t/at-home opts) ctx])))

(defn- refusal
  ([options code label words] (refusal options code label words nil false))
  ([options code label words cfg given]
   (let [thrown (try (construct options cfg given) nil (catch Throwable e e))
         e (when (instance? Throwable thrown) (core/ex->sdk thrown))
         msg (str (or (:msg e) thrown))]
     (t/is-true (some? thrown) (str label ": construction fails"))
     (t/is-eq (:code e) code (str label ": " msg))
     (doseq [w words] (t/is-true (str/includes? msg w) (str label ": the error names " w ": " msg))))))

(defn- refused [credential]
  (let [[fetch sent] (answering 200 "OK")
        thrown (try (client/make-sdk (keyless-opts fetch)) ::made (catch Throwable e e))
        e (when (instance? Throwable thrown) (core/ex->sdk thrown))
        msg (str (or (:msg e) thrown))]
    (t/is-true (instance? Throwable thrown) "a client built without its credential was refused")
    (t/is-eq (:code e) "auth_required" msg)
    (doseq [word (conj credential (auth-off))]
      (t/is-true (str/includes? msg word) (str word ": " msg)))
    (t/is-eq (count @sent) 0 "a refused client sent a request")
    (println (str "keyless: refused without " (str/join ", " credential)))))

(defn- sends [placing]
  (let [[fetch sent] (answering 200 "OK")
        res (client/direct (client/make-sdk (keyless-opts fetch)) (vs/jm "path" "/keyless" "method" "GET"))]
    (t/is-eq (vs/getprop res "ok") true (str "the request failed: " (core/err-msg (vs/getprop res "err"))))
    (t/is-eq (count @sent) 1 "one request")
    (let [req (first @sent)
          seen (pr-str req)]
      (doseq [scheme placing]
        (let [auth (map-or (vs/getprop scheme "auth") (vs/jm))
              name (let [n (vs/getprop auth "name")] (if (string? n) n ""))
              where (let [w (vs/getprop auth "in")] (if (and (string? w) (seq w)) w "header"))
              absent (cond-> ["authorization" "cookie"]
                       (and (= "header" where) (seq name)) (conj name))]
          (doseq [header absent]
            (t/is-eq (values-of req header) [] (str header " was sent: " seen)))
          (when (and (= "query" where) (seq name))
            (let [query (or (second (re-find #"\?([^#]*)" (:url req))) "")
                  names (map #(java.net.URLDecoder/decode ^String (first (str/split % #"=" 2)) "UTF-8")
                             (remove str/blank? (str/split query #"&")))]
              (t/is-false (some #{name} names) (str "the credential parameter was sent: " seen))))))
      (t/is-false (some #(re-find #"(?i)^(basic|bearer)\b" %) (vals (:headers req)))
                  (str "a credential header was sent: " seen))
      (println "keyless: sent 1 request, no credential"))))

(defn- unauthorized [credential needs auth lone]
  (let [point (vs/jm "parts" (java.util.ArrayList.) "args" (vs/jm "params" (java.util.ArrayList.))
                     "params" (java.util.ArrayList.) "alias" (vs/jm) "transform" (vs/jm))
        [fetch sent] (answering 401 "Unauthorized")
        answer (fn [& extras]
                 (let [opts (vs/jm "base" keyless-base "utility" (fetching fetch))
                       _ (doseq [extra extras] (.putAll ^java.util.Map opts ^java.util.Map extra))
                       cl (client/make-sdk (t/at-path opts))
                       utility (client/get-utility cl)
                       ctx ((get (deref utility) :make-context) (vs/jm "opname" "list" "point" point)
                                                                (client/get-root-ctx cl))]
                   (doseq [step [:make-spec :make-request :make-response]]
                     (let [[_ err] ((get (deref utility) step) ctx)]
                       (when (some? err) (throw (ex-info (str (name step) ": " (core/err-msg err)) {})))))
                   (let [result (core/oget ctx :result)
                         err (core/oget result :err)]
                     (t/is-eq (core/err-code err) "request_status" (core/err-msg err))
                     (t/is-eq (core/oget result :status) 401 "status")
                     (core/err-msg err))))
        bare "request: 401: Unauthorized"
        keyed (fn [] (t/holding (map t/home-of (if (seq needs) needs (t/bound))) "k1"))
        named (str/join " and " needs)
        unset (fn [names] (str ": the " (str/join " and " names)
                               (if (< 1 (count names)) " options are" " option is") " not set"))]
    (when (empty? credential)
      (t/is-eq (answer (vs/jm)) (if (empty? needs) bare (str bare (unset needs)))
               "the keyless client's 401")
      (println (str "keyless: 401 names " (if (empty? needs) "no option" named)))
      (when (< 1 (count needs))
        (let [others (rest needs)]
          (t/is-eq (answer (t/holding (map t/home-of others) "k1")) (str bare (unset (take 1 needs)))
                   "a 401 names only the options not set")
          (println (str "keyless: 401 with " (str/join " and " others) " set names " (first needs))))))
    (when (seq needs)
      (t/is-eq (answer (off)) (str bare ": auth is switched off for this client")
               "a 401 with auth off")
      (println "keyless: 401 with auth off says so"))
    (let [said (answer (keyed))]
      (t/is-eq said bare "a 401 with a credential")
      (println (str "keyless: 401 with a credential reads " said)))
    ;; Station places the credential after the auth step, which leaves no mark.
    (when-not (or (extend-retired?) (some? (vs/getprop (vs/getprop (config/make-config) "feature") "station")))
      (t/is-eq (answer (vs/jm "feature" (vs/jm "station" (vs/jm "active" true)) "extend" (vs/jt (station))))
               bare "a 401 with station active")
      (println "keyless: 401 with station active reads bare"))
    ;; The caller's own header under the scheme's name, in lower case and with
    ;; its first letter upper case: it goes out where the client places no
    ;; credential and gives way to the one it places, one header either way,
    ;; and the refusal names no option. A set of several schemes has no one name.
    (when (empty? credential)
      ;; The config omits the name where it is the default.
      (let [lower (let [n (vs/getprop auth "name")]
                    (cond (string? n) (core/fold-name n) (seq needs) "authorization" :else ""))
            where (let [w (vs/getprop auth "in")] (if (and (string? w) (seq w)) w "header"))]
        (if (or (not lone) (not= "header" where) (empty? lower))
          (println "keyless: 401 with the caller's own header: none, the scheme places no header")
          (let [placed (doall
                        (for [own (spellings lower)
                              [way extra gives-way] [["no key" (vs/jm) false]
                                                     ["auth off" (off) false]
                                                     ["a key" (keyed) true]]
                              :let [said (answer extra (vs/jm "headers" (vs/jm own "OWN01")))
                                    wire (peek @sent)
                                    values (values-of wire lower)
                                    label (str own " with " way ": " (pr-str wire))]]
                          (do (t/is-eq (count values) 1 label)
                              (t/is-eq (not= ["OWN01"] values) gives-way label)
                              (t/is-eq said bare label)
                              gives-way)))
                replaced (count (filter true? placed))]
            (println (str "keyless: 401 with the caller's own header: sent " (- (count placed) replaced)
                          ", replaced " replaced ", bare " (count placed)))))))))

;; The accessor and load of the first entity whose load takes a path
;; parameter, or nil.
(defn- param-load []
  (first (for [[ename ent] (vs/getprop (config/shared-config) "entity")
               :let [points (vs/getpath ent "op.load.points")]
               :when (and (vs/islist points) (some #(vs/islist (vs/getpath % "args.params")) (vec points)))
               :let [accessor (requiring-resolve (symbol "sdk.api" ename))
                     load (requiring-resolve (symbol (str "sdk.entity." ename) "load"))]
               :when (and accessor load)]
           [ename accessor load])))

;; The options a client of this SDK's own config makes, where the generator
;; sets each. A base of its own leaves the set to the caller and the values.
(defn- chose [options]
  (first (construct (doto (vs/jm "base" keyless-base) (.putAll ^java.util.Map options)) (config/make-config))))

(defn- refused-by [options code & words]
  (let [thrown (try (chose options) nil (catch Throwable e e))
        e (when (instance? Throwable thrown) (core/ex->sdk thrown))
        msg (str (or (:msg e) thrown))]
    (t/is-true (some? thrown) (str code ": construction fails: " (pr-str (t/canon options))))
    (t/is-eq (:code e) code msg)
    (doseq [w words] (t/is-true (str/includes? msg w) (str w ": " msg)))))

(defn- chosen-name [options] (t/walk options "auth.scheme"))

(defn- naming [options name] (doto options (.put "auth" (vs/jm "scheme" name))))

;; A value for each option a set's schemes read, and the signer on where the
;; set signs and this SDK carries it.
(defn- keys-of [s]
  (let [keys (t/holding (map id-path (t/set-ids s)) "v1")]
    (when (and (signing? s) (carried? "hmac")) (t/place keys "feature.hmac.active" true))
    keys))

;; The options with the secrets and station features off, where this SDK carries
;; them: a model that switches one on exempts every client from the refusal.
(defn- quietly [options]
  (doseq [feature ["secrets" "station"] :when (carried? feature)]
    (t/place options (str "feature." feature ".active") false))
  options)

;; Whether a client of a set can be built outside test mode.
(defn- buildable? [s]
  (or (not (signing? s)) (carried? "hmac") (empty? (strs (vs/getprop s "credential")))))

;; Each scheme of these sets once, by name, in the order they first appear.
(defn- distinct-schemes [all]
  (:out (reduce (fn [{:keys [seen] :as acc} x]
                  (let [n (vs/getprop x "name")]
                    (if (contains? seen n) acc (-> acc (update :seen conj n) (update :out conj x)))))
                {:seen #{} :out []}
                (mapcat schemes-of all))))

;; The message of a request the server refused as unauthorized, and what it
;; carried, for a client of these options.
(defn- answer-401 [options]
  (let [point (vs/jm "parts" (java.util.ArrayList.) "args" (vs/jm "params" (java.util.ArrayList.))
                     "params" (java.util.ArrayList.) "alias" (vs/jm) "transform" (vs/jm))
        [fetch sent] (answering 401 "Unauthorized")
        opts (doto (vs/jm "base" keyless-base "system" (vs/jm "fetch" fetch)) (.putAll ^java.util.Map options))
        cl (client/make-sdk (t/at-path opts))
        utility (client/get-utility cl)
        ctx ((get (deref utility) :make-context) (vs/jm "opname" "list" "point" point) (client/get-root-ctx cl))]
    (doseq [step [:make-spec :make-request :make-response]]
      (let [[_ err] ((get (deref utility) step) ctx)]
        (when (some? err) (throw (ex-info (str (name step) ": " (core/err-msg err)) {})))))
    (let [result (core/oget ctx :result)
          said (core/err-msg (core/oget result :err))]
      (t/is-eq (core/oget result :status) 401 (str said))
      [(str said) (peek @sent)])))

;; A client of these options, and what one direct call of it carried.
(defn- sent-with
  ([options] (sent-with options (vs/jm)))
  ([options headers]
   (let [[fetch sent] (answering 200 "OK")
         opts (doto (vs/jm) (.putAll ^java.util.Map options)
                (.put "base" keyless-base) (.put "system" (vs/jm "fetch" fetch)))
         cl (client/make-sdk (t/at-path opts))
         res (client/direct cl (vs/jm "path" "/probe" "method" "GET" "headers" headers))]
     (t/is-eq (vs/getprop res "ok") true (str "the request failed: " (core/err-msg (vs/getprop res "err"))))
     (t/is-eq (count @sent) 1 "one request")
     [cl (peek @sent)])))

;; The header a scheme's credential goes in; nil where it goes in none.
(defn- declared-header [scheme]
  (let [auth (map-or (vs/getprop scheme "auth") (vs/jm))
        name (vs/getprop auth "name")]
    (when (and (not= "hmac" (vs/getprop scheme "kind")) (= "header" (vs/getprop auth "in" "header")))
      (if (and (string? name) (seq name)) name "Authorization"))))

(defn- declared-headers [schemes] (vec (keep declared-header schemes)))

;; Whether each scheme of a set places a credential.
(defn- places-each? [s]
  (every? #(contains? #{"apikey" "bearer" "basic"} (vs/getprop % "kind")) (schemes-of s)))

;; What one request carries under a scheme, where that scheme places it.
(defn- carried [wire scheme]
  (let [auth (map-or (vs/getprop scheme "auth") (vs/jm))
        where (vs/getprop auth "in" "header")
        name (str (vs/getprop auth "name" "Authorization"))
        decoded #(java.net.URLDecoder/decode ^String % "UTF-8")
        found (case where
                "query" (for [pair (str/split (or (second (re-find #"\?(.*)" (:url wire))) "") #"&")
                              :let [[k v] (str/split pair #"=" 2)]
                              :when (= name (decoded k))]
                          (decoded (or v "")))
                "cookie" (for [piece (str/split (str/join ";" (values-of wire "cookie")) #";")
                               :let [[k v] (str/split (str/trim piece) #"=" 2)]
                               :when (= name k)]
                           (or v ""))
                (values-of wire name))]
    (when (seq found) (str/join ", " found))))

(defn- formed [scheme value]
  (let [auth (map-or (vs/getprop scheme "auth") (vs/jm))
        prefix (when (= "header" (vs/getprop auth "in" "header")) (vs/getprop auth "prefix"))]
    (if (and (string? prefix) (not= "" prefix)) (str prefix " " value) value)))

(defn run [rec]
  ;; Every client reads the one config, and each keeps its own options.
  (t/run-check rec "construction-shared-config"
    (fn []
      (let [given {"one" "https://one.example.test" "two" "https://two.example.test"}
            made (into {} (for [[k base] given]
                            [k (client/test-sdk nil (t/at-path (vs/jm "base" base "headers" (vs/jm "x-client" k))))]))
            config-of (fn [c] (core/oget (core/client-root-ctx c) :config))
            shared (config/shared-config)]
        (doseq [[k c] made]
          (t/is-true (identical? shared (config-of c)) (str "client " k " reads the shared config"))
          (let [held (t/at-home (client/options c))]
            (t/is-eq (vs/getprop held "base") (get given k) (str "client " k " keeps its base"))
            (t/is-eq (vs/getpath held "headers.x-client") k (str "client " k " keeps its headers"))))
        ;; A test-mode load reads its point's parameters from the config.
        (when-let [[ename accessor load] (param-load)]
          (let [c (client/test-sdk (vs/jm "entity" (vs/jm ename (vs/jm "L1" (vs/jm "id" "L1")))) nil)]
            (try (load (accessor c nil) (vs/jm "id" "L1") nil) (catch Throwable _ nil))))
        (t/is-true (.equals ^Object shared (config/make-config))
                   "the shared config holds no client's options, and nothing a load wrote"))))

  (t/run-check rec "construction-keyless"
    (fn []
      (let [cfg (config/make-config)
            options (t/at-home (map-or (vs/getprop cfg "options") (vs/jm)))
            {first-set :set credential :required signs :signs} (first-set-facts cfg)
            placing (filterv #(not= "hmac" (vs/getprop % "kind"))
                             (if first-set
                               (schemes-of first-set)
                               [(vs/jm "auth" (map-or (vs/getprop options "auth") (vs/jm)))]))]
        (cond
          signs
          (println "keyless: skipped, the first scheme signs, which the hmac feature does")

          (resolved)
          (println (resolved))

          (some #(let [v (t/walk options %)] (and (string? v) (seq v))) (t/bound-ids))
          (println "keyless: skipped, this SDK's config sets a credential")

          (seq credential) (refused credential)

          :else (sends placing)))))

  ;; The keyless client's request answered 401, through the steps an operation
  ;; takes from its point to its response: the error names the options the
  ;; scheme takes that the client has not set, and only those. With auth
  ;; switched off it says that, and with a credential it reads as it always has.
  (t/run-check rec "construction-keyless-401"
    (fn []
      (let [cfg (config/make-config)
            options (t/at-home (map-or (vs/getprop cfg "options") (vs/jm)))
            {first-set :set credential :required needs :needs signs :signs} (first-set-facts cfg)
            lone (or (nil? first-set) (= 1 (count (schemes-of first-set))))
            auth (map-or (when first-set (vs/getprop (first (schemes-of first-set)) "auth"))
                         (map-or (vs/getprop options "auth") (vs/jm)))]
        (cond
          signs
          (println "keyless: skipped, the first scheme signs, which the hmac feature does")

          (resolved)
          (println (resolved))

          (some #(let [v (t/walk options %)] (and (string? v) (seq v))) (t/bound-ids))
          (println "keyless: skipped, this SDK's config sets a credential")

          :else (unauthorized credential needs auth lone)))))

  ;; A client without the credential the project requires is refused, unless exempt.
  (t/run-check rec "construction-refuses-without-the-credential"
    (fn []
      (let [bound (scheme-bound)]
        (if (empty? bound)
          (println "construction: auth required skipped, this SDK binds no credential")
          (let [named (str (str/join " and " bound) (if (< 1 (count bound)) " options" " option"))]
            (refusal (vs/jm) "auth_required" "no credential" [(str "set the " named) (auth-off)])
            (when (< 1 (count bound))
              (refusal (t/holding [(first bound)] "k1") "auth_required" "the first alone"
                       [(str "set the " (second bound) " option,")]))
            (refusal (vs/jm "feature" (vs/jm "secrets" (vs/jm "active" false))) "auth_required" "secrets off" [])
            (refusal (vs/jm "feature" (vs/jm "station" (vs/jm "active" false))) "auth_required" "station off" [])
            (doseq [[opts label] [[(t/holding (map t/setting-path (scheme-bound-ids)) "k1") "the credential"]
                                  [(off) "auth switched off"]
                                  [(vs/jm "test" (vs/jm "active" true)) "the test option"]
                                  [(vs/jm "feature" (vs/jm "test" (vs/jm "active" true))) "the test feature"]
                                  [(vs/jm "feature" (vs/jm "secrets" (vs/jm "active" true))) "the secrets feature"]]]
              (t/is-true (map? (try (construct opts) {} (catch Throwable e (t/fail! (str "exempt: " label ": " e)))))
                         (str "exempt: " label)))
            (refusal (vs/jm "clean" (vs/jm "values" (vs/jt "credential"))) "auth_required" "a refusal, cleaned"
                     ["requires a [redacted]"]))))))

  ;; Station places the credential at the transport, as secrets does: generated,
  ;; or carried by an extend atom, which is how station adopts a client.
  (t/run-check rec "construction-an-active-station-exempts-it"
    (fn []
      (if (empty? (scheme-bound))
        (println "construction: station skipped, this SDK binds no credential")
        (let [on (fn [] (vs/jm "feature" (vs/jm "station" (vs/jm "active" true))))]
          (t/is-true (map? (try (construct (on) (stationed-config)) {}
                                (catch Throwable e (t/fail! (str "exempt: a generated station: " e)))))
                     "exempt: a generated station")
          (refusal (vs/jm "feature" (vs/jm "station" (vs/jm "active" false))) "auth_required"
                   "a generated station off" [] (stationed-config) false)
          (refusal (on) "feature_unknown" "station neither generated nor carried"
                   ["no feature is named 'station'"])
          (when-not (extend-retired?)
            (t/is-true (map? (try (construct (doto (on) (.put "extend" (vs/jt (station))))) {}
                                  (catch Throwable e (t/fail! (str "exempt: a carried station: " e)))))
                       "exempt: a carried station"))
          (t/is-eq (resolver (t/at-path (on))) "station" "an active station resolves the credential")
          (t/is-eq (resolver (t/at-path (vs/jm "feature" (vs/jm "station" (vs/jm "active" false))))) nil
                   "a station switched off resolves nothing")))))

  ;; A server named by the caller gives the base, unless the caller gave one.
  (t/run-check rec "construction-chooses-a-server"
    (fn []
      (doseq [[opts base label] [[(vs/jm "server" (vs/jm "name" "sandbox")) "https://sandbox.example.test" "a name"]
                                 [(vs/jm "server" (vs/jm "name" NAMED)) "https://eu.api.example.test" "a templated name"]
                                 [(vs/jm "server" (vs/jm "name" "sandbox") "base" "http://localhost:9000")
                                  "http://localhost:9000" "base wins"]
                                 [(vs/jm) "https://eu.api.example.test" "no server"]
                                 [(vs/jm "server" (vs/jm "variable" (vs/jm "region" "us")))
                                  "https://us.api.example.test" "its variables"]]]
        (t/is-eq (vs/getprop (first (construct (with-off opts))) "base") base (str "server: " label)))
      (refusal (with-off (vs/jm "server" (vs/jm "name" "prod"))) "server_unknown" "an unknown server"
               ["'prod'" (str NAMED ", sandbox")])
      (refusal (with-off (vs/jm "server" (vs/jm "name" 5))) "options_invalid" "a server name of another type"
               [(t/path-of "server.name")])))

  ;; A variable no one fills is refused, naming where to set it, cleaned; test mode fills it.
  (t/run-check rec "construction-refuses-an-unfillable-server-variable"
    (fn []
      (let [cfg (doto (probe-config)
                  (.put "servers" (vs/jt (vs/jm "name" "edge" "url" "https://{zone}.edge.example.test"
                                                "variables" (vs/jm "zone" "")))))]
        (t/is-eq (vs/getprop (first (construct (with-off (vs/jm "server" (vs/jm "name" "edge")
                                                                "test" (vs/jm "active" true)))
                                               cfg))
                             "base")
                 "https://test-zone.edge.example.test" "server: test mode fills a variable no one set")
        (refusal (with-off (vs/jm "server" (vs/jm "name" "edge"))) "server_var_required"
                 "a variable no one fills"
                 [(str "Probe: the server variable 'zone' is required: the API base URL is "
                       "'https://{zone}.edge.example.test' \u2014 pass ")
                  "{ zone: '...' } } } in the SDK options"]
                 cfg false)
        (refusal (with-off (vs/jm "server" (vs/jm "name" "edge") "clean" (vs/jm "values" (vs/jt "zone"))))
                 "server_var_required" "a variable refusal, cleaned"
                 ["the server variable '[redacted]' is required"] cfg false))
      ;; A variable no API declares, so no default fills it.
      (let [templated "https://{zzvar}.api.example.test"]
        (t/is-eq (vs/getpath (client/options (client/test-sdk nil (t/at-path (vs/jm "base" templated))))
                             (t/path-of "base"))
                 "https://test-zzvar.api.example.test" "the base in test mode"))))

  ;; An option of the wrong type is refused, naming the option and the value
  ;; given, with a credential in that value masked.
  (t/run-check rec "construction-refuses-an-invalid-option"
    (fn []
      (refusal (with-off (vs/jm "base" (vs/jm "zz" "ZZVALUE1"))) "options_invalid" "an invalid option"
               [(t/path-of "base") "ZZVALUE1"])
      (let [given (if (seq (t/bound-ids))
                    (t/credential "ZZSECRET1")
                    (vs/jm "clean" (vs/jm "values" (vs/jt "ZZSECRET1"))))
            thrown (try (construct (doto (with-off given) (.put "base" (vs/jm "zz" "ZZSECRET1")))) nil
                        (catch Throwable e e))
            e (when (instance? Throwable thrown) (core/ex->sdk thrown))]
        (t/is-eq (:code e) "options_invalid" (str thrown))
        (doseq [form [(str (:msg e)) (str thrown) (pr-str e)]]
          (t/is-false (str/includes? form "ZZSECRET1") form)))))

  ;; An option set where, or as, an earlier release set it is refused before
  ;; validation, naming what to set now: each the option table records. The
  ;; paths are this SDK's own, so the options go as given.
  (t/run-check rec "construction-refuses-an-option-as-an-earlier-release-set-it"
    (fn []
      (let [entries (sort-by key core/OPTION)
            says (fn [opts code at text label]
                   (refusal opts code label [(str "Probe: the " at " option " text)] nil true))
            moved (reduce (fn [m [_ e]] (if (:active e) (reduce #(update %1 %2 (fnil conj []) (:path e)) m (:was e)) m))
                          (sorted-map) entries)
            former {"null" nil "string" "one,2" "number" 20 "boolean" true}
            former-of (fn [from] (case from
                                   "list" (vs/jt "one")
                                   "map" (vs/jm "zz" "x1")
                                   (get former from)))]
        (doseq [[was now] moved]
          (says (t/holding [was] "x1") "option_moved" was
                (str "has moved: set " (str/join " or " (sort now)) " instead") (str "moved: " was)))
        (println (str "construction: moved: "
                      (if-let [[was now] (first (filter #(< 1 (count (val %))) moved))]
                        (str was " names " (str/join " and " (sort now)))
                        "no earlier path names two options")))
        (doseq [[_ e] entries :when (some? (:retired e))]
          (says (t/holding [(:path e)] "x1") "option_retired" (:path e)
                (str "is retired: " (:retired e)) (str "retired: " (:path e))))
        ;; A credential no scheme reads, at its path or a former path no active
        ;; option lists, with the reason of the first such option by id.
        (let [unused (reduce (fn [m [_ e]]
                               (reduce (fn [m at] (if (or (contains? moved at) (contains? m at)) m
                                                      (assoc m at (:unused e))))
                                       m (cons (:path e) (:was e))))
                             (sorted-map) (filter #(some? (:unused (val %))) entries))]
          (doseq [[at why] unused]
            (says (t/holding [at] "x1") "option_unused" at (str "is not used: " why) (str "unused: " at)))
          (println (str "construction: unused: "
                        (if (seq unused) (str/join ", " (keys unused)) "no option goes unread"))))
        (doseq [[_ e] entries :let [earlier (:earlier e)] :when earlier]
          (says (t/place (vs/jm) (:at earlier) (former-of (:from earlier))) (:code earlier) (:at earlier)
                (:text earlier) (str "earlier: " (:at earlier) " as a " (:from earlier)))))))

  ;; A client outside test mode has to set a required option, and one of a
  ;; feature's only where it turns the feature on, however it does.
  (t/run-check rec "construction-a-required-option"
    (fn []
      (let [required (filterv :required (sort-by :slot (vals core/OPTION)))
            names (vec (remove #{"test"} (distinct (keep :feature required))))
            at (fn [name] (t/path-of (str "feature." name ".active")))
            given (fn [on testmode]
                    (let [opts (t/as-given (with-off (vs/jm "base" "https://required.example.test")))]
                      (doseq [name on] (t/place opts (at name) true))
                      (when testmode (t/place opts (:path (core/OPTION "test.active")) true))
                      opts))
            ;; The config as a model that turns the feature on leaves it.
            switched (fn [name]
                       (let [inside (str (t/path-of "feature") "." name ".")
                             path (at name)]
                         (t/place (config/make-config)
                                  (if (str/starts-with? path inside)
                                    (str "feature." name ".options." (subs path (count inside)))
                                    (str "options." path))
                                  true)))]
        (if (empty? required)
          (do (println "required: skipped, this SDK requires no option") :skipped)
          ;; A test client is refused for none, and shows which start with no value.
          (let [held (first (made (given names true) (config/make-config)))
                starts (first (made (given [] true) (config/make-config)))
                unset (filterv #(contains? #{nil ""} (t/walk held (:path %))) required)
                own (filterv #(true? (t/walk starts (at %))) names)
                counts (atom {:refused 0 :created 0})
                judge (fn [opts cfg on]
                        (let [want (first (filter #(or (nil? (:feature %)) (some #{(:feature %)} on)) unset))
                              thrown (try (made opts cfg) nil (catch Throwable e e))
                              e (when (some? thrown) (core/ex->sdk thrown))
                              msg (str (or (:msg e) thrown))]
                          (if (nil? want)
                            (t/is-true (nil? thrown) (str "a client that needs no required option: " msg))
                            (do (t/is-true (some? thrown) (str "a client without " (:path want) " is refused"))
                                (t/is-eq (:code e) "option_required" msg)
                                (t/is-true (str/ends-with? msg (str ": the " (:path want) " option is required"))
                                           msg)))
                          (swap! counts update (if (nil? want) :created :refused) inc)))]
            (judge (given [] false) (config/make-config) own)
            (doseq [name names]
              (let [others (filterv #(not= name %) own)
                    on (conj others name)
                    without (fn [] (t/place (given [] false) (at name) false))]
                (judge (given [name] false) (config/make-config) on)
                (judge (given [] false) (switched name) on)
                (judge (without) (config/make-config) others)
                (judge (without) (switched name) others)
                (when (= (at name) (str (t/path-of "feature") "." name ".active"))
                  (judge (t/place (given [] false) (t/path-of "feature") (vs/jt (vs/jm "name" name "active" true)))
                         (config/make-config) on))))
            (println (str "required: refused " (:refused @counts) " client(s), created " (:created @counts)
                          " with its feature off")))))))

  ;; Either switch puts the client in test mode, the mock transport included
  ;; unless the caller switched it off.
  (t/run-check rec "construction-test-active"
    (fn []
      (let [[opts ctx] (construct (with-off (vs/jm "test" (vs/jm "active" true))))]
        (t/is-true (core/option ctx (core/DERIVED "testmode")) "test.active: test mode")
        (t/is-eq (t/walk opts "feature.test.active") true "test.active: switches the test feature on"))
      (let [[opts] (construct (with-off (vs/jm "test" (vs/jm "active" true)
                                               "feature" (vs/jm "test" (vs/jm "active" false)))))]
        (t/is-eq (t/walk opts "feature.test.active") false
                 "test.active: leaves the test feature off where the caller switched it off"))
      (let [c (client/make-sdk (t/at-path (with-off (vs/jm "test" (vs/jm "active" true)))))]
        (t/is-true (some #(= "test" (:name (deref %))) (deref (core/client-features c)))
                   "test.active: the client carries the test feature"))))

  ;; A list replaces its default whole: a merge by index would keep the default's tail.
  (t/run-check rec "construction-a-list-replaces-its-default"
    (fn []
      (let [listed-at (fn [opts path] (vec (t/walk opts path)))
            cfg (probe-config)]
        (t/is-eq (listed-at (first (construct (with-off (vs/jm "allow" (vs/jm "method" (vs/jt "get")))))) "allow.method")
                 ["get"] "a list replaces its default")
        (t/is-eq (listed-at (first (construct (with-off (vs/jm "clean" (vs/jm "keys" (vs/jt "k")))))) "clean.keys")
                 ["k"] "a clean list replaces its default")
        (.putAll ^java.util.Map (vs/getprop cfg "options")
                 ^java.util.Map (t/as-given (vs/jm "allow" (vs/jm "method" (vs/jt "GET" "POST" "PUT")))))
        (t/is-eq (listed-at (first (construct (with-off (vs/jm "allow" (vs/jm "method" (vs/jt "DELETE")))) cfg))
                            "allow.method")
                 ["DELETE"] "a list replaces the project's own")
        (t/is-eq (listed-at (first (construct (off) cfg)) "allow.method") ["GET" "POST" "PUT"]
                 "the project's own list stands where the caller sets none"))))

  ;; Each map an option with a default sits in: an empty one is filled, and a
  ;; value of another kind is refused, never replaced by the defaults. So is one
  ;; in place of the feature map that test mode switches the mock on in.
  (t/run-check rec "construction-refuses-a-value-given-where-an-option-takes-a-map"
    (fn []
      (let [typed (filter #(and (:active %) (some? (:default %))) (vals core/OPTION))
            maps (sort (distinct (mapcat (fn [e]
                                           (let [ks (str/split (:path e) #"\.")]
                                             (map #(str/join "." (take % ks)) (range 1 (count ks)))))
                                         typed)))
            cases (concat (for [path maps v [123 "x"]] (t/place (vs/jm) path v))
                          (for [path [(:path (core/OPTION "feature")) (t/path-of "feature.test")]]
                            (t/place (t/place (vs/jm) path 5) (:path (core/OPTION "test.active")) true)))]
        (t/is-true (seq maps) "this SDK's table has no option with a default inside a map")
        (doseq [path maps]
          (let [given (-> (vs/jm)
                          (t/place (t/path-of "base") keyless-base)
                          (t/place path (vs/jm))
                          (t/place (t/path-of "auth.active") false))
                opts (client/options (client/make-sdk (t/filled given)))]
            (doseq [e typed :when (str/starts-with? (:path e) (str path "."))]
              (t/is-deep (t/walk opts (:path e)) (:default e) (str "an empty " path ": " (:path e))))))
        (doseq [opts cases]
          (let [thrown (try (client/make-sdk opts) nil (catch Throwable e e))
                e (when (instance? Throwable thrown) (core/ex->sdk thrown))]
            (t/is-eq (:code e) "options_invalid"
                     (str (pr-str (t/canon opts)) ": " (or (:msg e) "a client was built")))))
        (println (str "construction: refused " (count cases) " value(s) given where a map is expected")))))

  ;; Each scheme a set sends alone, placing a credential, sends it through the
  ;; options its slots bind, and none with auth switched off.
  (t/run-check rec "construction-a-scheme-binds-its-credential"
    (fn []
      (let [cfg (config/make-config)
            alone (keep #(let [l (schemes-of %)] (when (= 1 (count l)) (first l))) (sets cfg))
            seen (fn [opts]
                   (let [req (atom nil)
                         fetcher (fn [_ctx url fetchdef]
                                   (let [h (vs/getprop fetchdef "headers")]
                                     (reset! req (str url " " (str/join " " (for [k (if (vs/ismap h) (vs/keysof h) [])]
                                                                              (str (str/lower-case (str k)) "="
                                                                                   (vs/getprop h k)))))))
                                   [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm) "body" "{}"
                                           "json" (fn [] (vs/jm)))
                                    nil])
                         c (client/make-sdk (t/at-path (doto (vs/jm "base" "https://binding.example.test"
                                                                    "utility" (vs/jm "fetcher" fetcher))
                                                         (.putAll ^java.util.Map opts))))
                         res (client/direct c (vs/jm "path" "/binding" "method" "GET"))]
                     (if (true? (vs/getprop res "ok")) @req "no request")))
            kinds (for [s alone
                        :let [kind (str (vs/getprop s "kind"))
                              slot (vs/getprop s "slot")
                              user (when (vs/ismap slot)
                                     (some #(vs/getprop slot %) ["key" "token" "user"]))
                              pass (when (vs/ismap slot) (vs/getprop slot "pass"))]
                        :when (and (#{"apikey" "bearer" "basic"} kind) (string? user))]
                    (let [opts (t/place (vs/jm "auth" (vs/jm "scheme" (vs/getprop s "name"))) user "BIND01")
                          _ (when (string? pass) (t/place opts pass "PASS01"))
                          value (if (= "basic" kind)
                                  (.encodeToString (java.util.Base64/getEncoder) (.getBytes "BIND01:PASS01" "UTF-8"))
                                  "BIND01")
                          text (seen opts)]
                      (t/is-true (str/includes? text value)
                                 (str "binding: the " (vs/getprop s "name") " scheme sends its credential: " text))
                      (let [offtext (seen (t/place opts "auth.active" false))]
                        (t/is-false (or (str/includes? offtext "BIND01") (str/includes? offtext value))
                                    (str "binding: the " (vs/getprop s "name") " scheme sends none with auth off: "
                                         offtext)))
                      kind))]
        (if (seq kinds)
          (println (str "construction: binding: sent through " (str/join ", " kinds)))
          (do (println "construction: binding: skipped, this SDK declares no scheme placing a credential that a set sends alone")
              :skipped)))))

  ;; The client reads its options once, from a map of its own that options
  ;; copies. Its options and its root context's take no write, at any depth,
  ;; and no other value, and a write into the copy changes no request.
  (t/run-check rec "construction-a-write-into-the-options-changes-no-request"
    (fn []
      (let [sent (atom [])
            fetcher (fn [_ctx url fetchdef]
                      (let [given (vs/getprop fetchdef "headers")
                            probes (if (vs/ismap given)
                                     (vec (sort (filter #(str/starts-with? % "x-probe-")
                                                        (map #(str/lower-case (str %)) (vs/keysof given)))))
                                     [])]
                        (swap! sent conj [(str/starts-with? (str url) keyless-base) probes])
                        [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm) "body" "{}"
                                "json" (fn [] (vs/jm)))
                         nil]))
            c (client/make-sdk (t/at-path (vs/jm "base" keyless-base "auth" (vs/jm "active" false)
                                                 "headers" (vs/jm "x-probe-a" "1")
                                                 "utility" (vs/jm "fetcher" fetcher))))
            call (fn [] (let [res (client/direct c (vs/jm "path" "/probe" "method" "GET"))]
                          (t/is-eq (vs/getprop res "ok") true
                                   (str "the request failed: " (core/err-msg (vs/getprop res "err"))))))
            written "https://written.example.test"
            root (client/get-root-ctx c)
            refused (fn [what write]
                      (let [thrown (try (write) nil (catch Throwable e e))]
                        (t/is-true (or (instance? UnsupportedOperationException thrown)
                                       (and (instance? IllegalStateException thrown)
                                            (str/includes? (str (.getMessage ^Throwable thrown))
                                                           "fixed at construction")))
                                   (str what " took a write: " (or thrown "accepted")))))]
        (call)
        (refused "the client options"
                 #(.put ^java.util.Map (vs/getpath @(:options c) (t/path-of "headers")) "x-probe-b" "2"))
        (refused "the client options" #(vs/setpath @(:options c) (t/path-of "base") written))
        (refused "the client options slot"
                 #(reset! (:options c) (t/at-path (vs/jm "base" written "headers" (vs/jm "x-probe-c" "3")))))
        (refused "the root context options"
                 #(.put ^java.util.Map (vs/getpath (core/oget root :options) (t/path-of "headers")) "x-probe-d" "4"))
        (refused "the root context options" #(vs/setpath (core/oget root :options) (t/path-of "base") written))
        (refused "the root context options slot"
                 #(core/oset! root :options (t/at-path (vs/jm "base" written "headers" (vs/jm "x-probe-c" "3")))))
        (call)
        (let [copy (client/options c)]
          (.put ^java.util.Map (vs/getpath copy (t/path-of "headers")) "x-probe-b" "2")
          (vs/setpath copy (t/path-of "base") written))
        (call)
        (t/is-eq @sent (vec (repeat 3 [true ["x-probe-a"]])) "a request after a write")
        (let [held (client/options c)]
          (t/is-eq (vec (filter #(str/starts-with? (str %) "x-probe-")
                                (vs/keysof (vs/getpath held (t/path-of "headers")))))
                   ["x-probe-a"] "the headers the client holds")
          (t/is-eq (vs/getpath held (t/path-of "base")) keyless-base "the base the client holds")))))

  ;; A set is named by its schemes' declared names joined by +, in any order;
  ;; a set of one scheme by that name, or by a kind no other scheme has. A name
  ;; no set sends alone, an unknown name and a shared kind are refused, listing
  ;; the sets.
  (t/run-check rec "construction-auth-scheme-names-a-set"
    (fn []
      (let [all (sets)
            named (filterv #(and (seq (set-name %)) (buildable? %)) all)]
        (if (empty? named)
          (do (println "SKIP construction-auth-scheme-names-a-set: this SDK declares no named set") :skipped)
          (let [schemes (distinct-schemes all)
                kinds (mapv #(vs/getprop % "kind") schemes)
                bykind (reduce
                        (fn [bykind s]
                          (let [names (mapv #(str (vs/getprop % "name")) (schemes-of s))
                                kind (vs/getprop (first (schemes-of s)) "kind")]
                            (doseq [name [(set-name s) (str/join "+" (reverse names))]]
                              (t/is-eq (chosen-name (chose (naming (keys-of s) name))) (set-name s) name))
                            (if (and (= 1 (count names)) (= 1 (count (filter #(= kind %) kinds)))
                                     (not (some #(= kind (vs/getprop % "name")) schemes)))
                              (do (t/is-eq (chosen-name (chose (naming (keys-of s) kind))) (set-name s) kind)
                                  (inc bykind))
                              bykind)))
                        0 named)
                alone (set (keep #(let [l (schemes-of %)] (when (= 1 (count l)) (vs/getprop (first l) "name"))) all))
                inner (first (remove #(contains? alone (vs/getprop % "name")) schemes))
                shared (first (filter (fn [k] (and (< 1 (count (filter #(= k %) kinds)))
                                                   (not (some #(= k (vs/getprop % "name")) schemes))))
                                      kinds))]
            (refused-by (naming (vs/jm) "zznoset") "scheme_unknown" "'zznoset'" (str/join ", " (map set-name all)))
            (when inner
              (let [n (vs/getprop inner "name")]
                (refused-by (naming (vs/jm) n) "scheme_unknown" (str "'" n "'")
                            (set-name (first (filter (fn [s] (some #(= n (vs/getprop % "name")) (schemes-of s))) all))))))
            (when shared
              (refused-by (naming (vs/jm) shared) "scheme_ambiguous" (str "'" shared "'")))
            (println (str "sets: named " (count named) " set(s), " bykind " by kind, refused "
                          (+ 1 (if inner 1 0) (if shared 1 0)) " name(s)")))))))

  ;; With none named, the server in use names the set; else the first set
  ;; whose every option has a value; else the first, sent with what it has.
  (t/run-check rec "construction-with-no-set-named-the-first-whose-every-option-has-a-value"
    (fn []
      (let [all (sets)
            usable (filterv buildable? all)]
        (if (or (< (count all) 2) (< (count usable) 2))
          (do (println "SKIP construction-with-no-set-named-the-first-whose-every-option-has-a-value: this SDK declares one set")
              :skipped)
          (let [met (reduce (fn [met s]
                              (let [given (set (t/set-ids s))
                                    expected (first (filter (fn [x] (every? #(contains? given %) (t/set-ids x))) all))]
                                (t/is-eq (chosen-name (chose (keys-of s))) (set-name expected) (set-name s))
                                (if (identical? expected s) (inc met) met)))
                            0 usable)
                servers (filterv #(and (vs/ismap %) (some? (vs/getprop % "set")))
                                 (or (listed (vs/getprop (config/shared-config) "servers")) []))
                byserver (reduce (fn [byserver server]
                                   (let [s (first (filter #(= (vs/getprop server "set") (set-name %)) all))]
                                     (if (or (nil? s) (not (buildable? s)))
                                       byserver
                                       (do (t/is-eq (chosen-name (chose (doto (keys-of s)
                                                                         (.put "server" (vs/jm "name" (vs/getprop server "name"))))))
                                                    (set-name s) (str "the server " (vs/getprop server "name")))
                                           (inc byserver)))))
                                 0 servers)]
            (t/is-eq (chosen-name (chose (vs/jm "test" (vs/jm "active" true)))) (set-name (first all)) "test mode")
            (println (str "sets: chose " met " of " (count usable) " set(s) by their values, "
                          byserver " by the server")))))))

  ;; Where the project requires its credential, a client no set of which it can
  ;; send is refused, naming every set that needs one, sets by or and options
  ;; by and; a set the caller names is refused without its own options, by path.
  (t/run-check rec "construction-refuses-a-client-that-can-send-no-set-naming-each"
    (fn []
      (let [all (sets)
            creds (fn [s] (strs (vs/getprop s "credential")))
            required (filterv #(seq (creds %)) all)]
        (if (or (empty? required) (empty? (creds (first all))))
          (do (println (str "SKIP construction-refuses-a-client-that-can-send-no-set-naming-each: "
                            "this SDK's project requires no credential of its first set"))
              :skipped)
          (let [words (if (< 1 (count required))
                        (str "set " (str/join ", or " (map (fn [s] (str/join " and " (map #(str "`" (id-path %) "`") (creds s))))
                                                          required)))
                        (str "set the " (str/join " and " (map id-path (creds (first all)))) " option"))]
            (refused-by (quietly (vs/jm)) "auth_required" words (str "set " (t/path-of "auth.active") " to false"))
            (let [named (reduce (fn [named s]
                                  (refused-by (naming (quietly (vs/jm)) (set-name s)) "auth_required"
                                              (str "set the " (str/join " and " (map id-path (creds s))) " option"))
                                  (chose (naming (quietly (keys-of s)) (set-name s)))
                                  (inc named))
                                0 (filterv #(and (seq (set-name %)) (buildable? %)) required))]
              (println (str "sets: refused naming " (count required) " set(s), and " named " named set(s) "
                            "without their own options"))))))))

  ;; auth.name and auth.prefix place the credential of a set of one scheme; a
  ;; set of several places each where the API declares it, and refuses either.
  (t/run-check rec "construction-a-set-of-several-schemes-takes-no-auth-name-or-auth-prefix"
    (fn []
      (let [several (filterv #(and (< 1 (count (schemes-of %))) (buildable? %)) (sets))]
        (if (empty? several)
          (do (println (str "SKIP construction-a-set-of-several-schemes-takes-no-auth-name-or-auth-prefix: "
                            "every set of this SDK holds one scheme"))
              :skipped)
          (do (doseq [s several k ["name" "prefix"]]
                (refused-by (doto (keys-of s) (.put "auth" (vs/jm "scheme" (set-name s) k "zz"))) "set_placement"
                            (str "'" (set-name s) "'") (t/path-of (str "auth." k))))
              (println (str "sets: refused auth.name and auth.prefix for " (count several)
                            " set(s) of several schemes")))))))

  ;; With no feature placing it, each scheme of a set of several sends its own
  ;; options where the API declares it, whether the set is named or chosen by
  ;; its values.
  (t/run-check rec "construction-a-set-of-several-schemes-places-each-credential-where-its-scheme-declares-it"
    (fn []
      (let [several (filterv #(and (< 1 (count (schemes-of %))) (places-each? %)) (sets))]
        (if (empty? several)
          (do (println (str "SKIP construction-a-set-of-several-schemes-places-each-credential-where-its-scheme-declares-it: "
                            "this SDK declares no set of several schemes that each place a credential"))
              :skipped)
          (let [placed (atom 0)]
            (doseq [s several
                    :let [schemes (schemes-of s)
                          own (mapv #(vector (str "ZZSET" % "A") (str "ZZSET" % "B")) (range (count schemes)))
                          keys (reduce (fn [^java.util.Map acc [i scheme]]
                                         (doto acc
                                           (.putAll ^java.util.Map
                                                    (t/credential (first (own i))
                                                                  (when (= "basic" (vs/getprop scheme "kind"))
                                                                    (second (own i)))
                                                                  scheme))))
                                       (vs/jm) (map-indexed vector schemes))
                          ways (cond-> [(naming (doto (vs/jm) (.putAll ^java.util.Map keys)) (set-name s))]
                                 (= (set-name s) (chosen-name (chose keys))) (conj keys))]
                    options ways
                    :let [[_ wire] (sent-with (quietly options))]
                    [i scheme] (map-indexed vector schemes)]
              (let [value (if (= "basic" (vs/getprop scheme "kind"))
                            (.encodeToString (java.util.Base64/getEncoder)
                                             (.getBytes (str (first (own i)) ":" (second (own i))) "UTF-8"))
                            (first (own i)))]
                (t/is-eq (carried wire scheme) (formed scheme value)
                         (str (set-name s) ": " (vs/getprop scheme "name") ": " (pr-str wire)))
                (swap! placed inc)))
            (println (str "sets: placed " @placed " credential(s) of " (count several)
                          " set(s) of several schemes, each where its scheme declares it")))))))

  ;; auth.name moves the credential of a set of one scheme. The caller's header
  ;; under either name goes out where the client places none, and is a value to
  ;; clean; both names give way to a credential the client places.
  (t/run-check rec "construction-a-callers-header-under-a-renamed-credential"
    (fn []
      (let [cfg (config/make-config)
            options (t/at-home (map-or (vs/getprop cfg "options") (vs/jm)))
            {first-set :set credential :required needs :needs} (first-set-facts cfg)
            schemes (schemes-of first-set)
            configured (some #(let [v (t/walk options %)] (and (string? v) (seq v))) (t/bound-ids))
            declared (when (and (= 1 (count schemes)) (not configured)) (declared-header (first schemes)))
            why (if (nil? declared)
                  "renamed: skipped, the first set of this SDK places no one header a client could rename"
                  (resolved))]
        (if why
          (do (println why) :skipped)
          (let [renamed "X-App-Id"
                names (into (spellings declared) (spellings renamed))
                without (if (empty? credential) [off vs/jm] [off])
                given (fn [own more]
                        (-> more (t/place "auth.name" renamed) (t/place "headers" (vs/jm own "RENAMED01"))))]
            (doseq [own names way without
                    :let [[cl wire] (sent-with (given own (way)))]]
              (t/is-eq (vec (for [[k v] (:headers wire) :when (str/includes? v "RENAMED01")] k)) [own]
                       (str own ": " (pr-str wire)))
              (t/is-false (str/includes? (str (core/u-clean (client/get-root-ctx cl) "RENAMED01")) "RENAMED01")
                          (str own " went out unregistered")))
            (doseq [own names
                    :let [[_ wire] (sent-with (given own (t/holding (map t/home-of needs) "KEYED01")))]]
              (t/is-false (str/includes? (pr-str wire) "RENAMED01")
                          (str own " went out beside the credential: " (pr-str wire)))
              (t/is-eq (count (values-of wire renamed)) 1 (str own ": " (pr-str wire))))
            (println (str "renamed: the caller's header went out " (* (count names) (count without))
                          " time(s) and gave way " (count names) " time(s)")))))))

  ;; A client's header replaces the default of the same name, so one goes out.
  (t/run-check rec "construction-a-clients-header-replaces-a-default-whatever-its-case"
    (fn []
      (doseq [name (vs/keysof (vs/getprop (t/at-home (vs/getprop (config/shared-config) "options")) "headers"))
              own (spellings name)
              :let [[_ wire] (sent-with (doto (off) (.put "headers" (vs/jm own "CLIENT01"))))]]
        (t/is-eq (values-of wire name) ["CLIENT01"] (str own ": " (pr-str wire))))))

  ;; A direct call's headers replace the client's of the same name, and the credential
  ;; it would send there, so one goes out.
  (t/run-check rec "construction-a-direct-calls-header-replaces-the-clients-whatever-its-case"
    (fn []
      (let [{first-set :set needs :needs} (first-set-facts (config/make-config))
            schemes (schemes-of first-set)
            declared (declared-headers schemes)
            keyed (fn [] (t/holding (map t/home-of needs) "KEYED01"))]
        (doseq [[name given] (concat (for [name (cons "x-probe-a" declared)] [name off])
                                     (when (= 1 (count schemes)) (for [name declared] [name keyed])))
                :let [[lower upper] (spellings name)]
                [ours theirs] [[lower upper] [upper lower]]
                :let [options (t/place (given) "headers" (vs/jm ours "CLIENT01"))
                      [_ wire] (sent-with options (vs/jm theirs "CALL01"))]]
          (t/is-eq (values-of wire name) ["CALL01"] (str theirs " over " ours ": " (pr-str wire)))))))

  ;; In a set of several, the caller's header stands in for the scheme it names
  ;; and goes out beside the credentials of the others. Under the first set's
  ;; name it gives way to another set, and goes out where that one sends nothing.
  (t/run-check rec "construction-a-callers-header-beside-a-set"
    (fn []
      (let [first-names (declared-headers (schemes-of (first (sets))))
            lower (set (map core/fold-name first-names))
            raw (filterv #(and (empty? (strs (vs/getprop % "credential"))) (places-each? %)) (sets))
            several (filterv #(< 1 (count (schemes-of %))) raw)
            others (filterv (fn [s] (and (seq first-names)
                                         (not-any? #(contains? lower (core/fold-name %))
                                                   (declared-headers (schemes-of s)))))
                            raw)
            ask (fn [s own options]
                  (answer-401 (doto (naming options (set-name s)) (.put "headers" (vs/jm own "CALLER01")))))
            beside (atom 0)
            without (atom 0)
            why (if (and (empty? several) (empty? others))
                  (str "SKIP construction-a-callers-header-beside-a-set: "
                       "no set of this SDK leaves a header for the caller to set")
                  (resolved))]
        (if why
          (do (println why) :skipped)
          (do
            (doseq [s several
                    [at scheme] (map-indexed vector (schemes-of s))
                    :let [name (declared-header scheme)
                          partners (vec (keep-indexed (fn [i x] (when (not= i at) x)) (schemes-of s)))]
                    :when name
                    own (spellings name)
                    :let [held (t/holding (map t/setting-path (mapcat t/slot-ids partners)) "SETKEY01")
                          [said wire] (ask s own held)
                          label (str (set-name s) ": " own ": " (pr-str wire))]]
              (t/is-eq (values-of wire own) ["CALLER01"] label)
              (doseq [theirs (declared-headers partners)] (t/is-eq (count (values-of wire theirs)) 1 label))
              (t/is-eq said "request: 401: Unauthorized" label)
              (swap! beside inc))
            (doseq [s others own (mapcat spellings first-names)]
              (let [[_ wire] (ask s own (keys-of s))]
                (t/is-eq (values-of wire own) [] (str own " beside " (set-name s) ": " (pr-str wire))))
              (let [[_ wire] (ask s own (vs/jm))]
                (t/is-eq (values-of wire own) ["CALLER01"] (str own " for " (set-name s) ": " (pr-str wire))))
              (swap! without inc))
            (println (str "sets: the caller's header went out beside " @beside " credential(s), gave way to "
                          @without " other set(s), and went out for " @without " that sent none")))))))

  ;; A set whose scheme needs a feature that is off, the signer or the secrets
  ;; feature that buys a token the caller does not hold, constructs where the
  ;; project does not require its credential, and an unauthorized answer names it.
  ;; The caller's own header under the scheme's name goes out in its place.
  (t/run-check rec "construction-a-401-names-the-feature-a-set-needs-that-is-off"
    (fn []
      (let [needing (filterv #(and (some (fn [x] (some? (vs/getprop x "feature"))) (schemes-of %))
                                   (seq (set-name %)))
                             (sets))]
        (if (empty? needing)
          (do (println "SKIP construction-a-401-names-the-feature-a-set-needs-that-is-off: no set of this SDK needs a feature")
              :skipped)
          (let [tally (reduce
                       (fn [tally s]
                         (let [signs (signing? s)
                               options (if signs (t/holding (map id-path (t/set-ids s)) "v1") (vs/jm))]
                           (doseq [x (schemes-of s)
                                   :let [f (vs/getprop x "feature")]
                                   :when (and (string? f) (carried? f))]
                             (t/place options (str "feature." f ".active") false))
                           (naming options (set-name s))
                           (if (seq (strs (vs/getprop s "credential")))
                             (do (refused-by options (if signs "hmac_inactive" "auth_required"))
                                 (update tally :refused inc))
                             (let [[said _] (answer-401 options)
                                   [one & more] (schemes-of s)
                                   name (when (empty? more)
                                          (if signs (vs/getpath one "hmac.header") (declared-header one)))
                                   owns (if name (spellings name) [])]
                               (doseq [x (schemes-of s)
                                       :let [f (vs/getprop x "feature")]
                                       :when (string? f)]
                                 (t/is-true (str/includes? said (str "the " f " feature is not active")) said))
                               (doseq [own owns
                                       :let [[said wire] (answer-401 (doto (vs/jm) (.putAll ^java.util.Map options)
                                                                       (.put "headers" (vs/jm own "CALLER01"))))]]
                                 (t/is-eq said "request: 401: Unauthorized" (str own ": " (pr-str wire)))
                                 (t/is-eq (values-of wire own) ["CALLER01"] (str own ": " (pr-str wire))))
                               (-> tally (update :named inc) (update :sent + (count owns)))))))
                       {:named 0 :refused 0 :sent 0} needing)]
            (println (str "features: " (:named tally) " set(s) constructed with a feature off and a 401 named it, "
                          (:refused tally) " refused, the caller's header sent for one on " (:sent tally)
                          " request(s)"))))))))
