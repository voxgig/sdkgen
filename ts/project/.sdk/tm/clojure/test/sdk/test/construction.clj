;; ProjectName SDK construction test
;;
;; A client built with no credential, outside test mode, as this SDK's config
;; describes it: created, with its one request carrying none, unless the
;; project requires the credential, when construction is refused.
(ns sdk.test.construction
  (:require [sdk.core :as core]
            [sdk.client :as client]
            [sdk.config :as config]
            [sdk.testutil :as t]
            [voxgig.struct :as vs]
            [clojure.string :as str]))

;; A base of its own, so the client takes the first scheme, not a server's.
(def ^:private keyless-base "https://keyless.example.test")

(defn- map-or [v alt] (if (vs/ismap v) v alt))
(defn- listed [v] (when (vs/islist v) (vec v)))

(defn- keyless-opts [sent]
  (t/at-path
   (vs/jm "base" keyless-base
          "utility"
          (vs/jm "fetcher"
                 (fn [_ctx url fetchdef]
                   (let [given (vs/getprop fetchdef "headers")
                         headers (if (vs/ismap given)
                                   (into {} (map (fn [k] [(str/lower-case (str k)) (str (vs/getprop given k))])
                                                 (vs/keysof given)))
                                   {})]
                     (swap! sent conj {:url (str url) :headers headers})
                     [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm) "body" "{}"
                             "json" (fn [] (vs/jm)))
                      nil]))))))

;; What a caller passes to switch auth off, as a refusal spells it.
(defn- auth-off []
  (reduce (fn [inner k] (str "{\"" k "\" " inner "}")) "nil" (reverse (str/split (t/path-of "auth") #"\."))))

(defn- refused [credential]
  (let [sent (atom [])
        thrown (try (client/make-sdk (keyless-opts sent)) ::made (catch Throwable e e))
        e (when (instance? Throwable thrown) (core/ex->sdk thrown))
        msg (str (or (:msg e) thrown))]
    (t/is-true (instance? Throwable thrown) "a client built without its credential was refused")
    (t/is-eq (:code e) "auth_required" msg)
    (doseq [word (conj credential (auth-off))]
      (t/is-true (str/includes? msg word) (str word ": " msg)))
    (t/is-eq (count @sent) 0 "a refused client sent a request")
    (println (str "keyless: refused without " (str/join ", " credential)))))

(defn- sends [auth]
  (let [sent (atom [])
        res (client/direct (client/make-sdk (keyless-opts sent)) (vs/jm "path" "/keyless" "method" "GET"))]
    (t/is-eq (vs/getprop res "ok") true (str "the request failed: " (core/err-msg (vs/getprop res "err"))))
    (t/is-eq (count @sent) 1 "one request")
    (let [req (first @sent)
          seen (pr-str req)
          name (let [n (vs/getprop auth "name")] (if (string? n) n ""))
          where (let [w (vs/getprop auth "in")] (if (and (string? w) (seq w)) w "header"))
          absent (cond-> ["authorization" "cookie"]
                   (and (= "header" where) (seq name)) (conj (str/lower-case name)))]
      (doseq [header absent]
        (t/is-false (contains? (:headers req) header) (str header " was sent: " seen)))
      (t/is-false (some #(re-find #"(?i)^(basic|bearer)\b" %) (vals (:headers req)))
                  (str "a credential header was sent: " seen))
      (when (and (= "query" where) (seq name))
        (let [query (or (second (re-find #"\?([^#]*)" (:url req))) "")
              names (map #(java.net.URLDecoder/decode ^String (first (str/split % #"=" 2)) "UTF-8")
                         (remove str/blank? (str/split query #"&")))]
          (t/is-false (some #{name} names) (str "the credential parameter was sent: " seen))))
      (println "keyless: sent 1 request, no credential"))))

(defn- unauthorized [credential needs auth]
  (let [point (vs/jm "parts" (java.util.ArrayList.) "args" (vs/jm "params" (java.util.ArrayList.))
                     "params" (java.util.ArrayList.) "alias" (vs/jm) "transform" (vs/jm))
        ;; What the transport was given last, by lower-cased name.
        given (atom {})
        answer (fn [extra]
                 (let [opts (vs/jm "base" keyless-base
                                   "utility"
                                   (vs/jm "fetcher"
                                          (fn [_ctx _url fetchdef]
                                            (let [headers (vs/getprop fetchdef "headers")]
                                              (reset! given
                                                      (if (vs/ismap headers)
                                                        (into {} (map (fn [k] [(str/lower-case (str k))
                                                                               (str (vs/getprop headers k))])
                                                                      (vs/keysof headers)))
                                                        {})))
                                            [(vs/jm "status" 401 "statusText" "Unauthorized"
                                                    "headers" (vs/jm "content-type" "application/json")
                                                    "body" "{}" "json" (fn [] (vs/jm)))
                                             nil])))
                       _ (.putAll ^java.util.Map opts ^java.util.Map extra)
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
        named (str/join " and " needs)
        unset (fn [names] (str ": the " (str/join " and " names)
                               (if (< 1 (count names)) " options are" " option is") " not set"))]
    (when (empty? credential)
      (t/is-eq (answer (vs/jm)) (if (empty? needs) bare (str bare (unset needs)))
               "the keyless client's 401")
      (println (str "keyless: 401 names " (if (empty? needs) "no option" named)))
      (when (< 1 (count needs))
        (let [others (rest needs)]
          (t/is-eq (answer (apply vs/jm (mapcat (fn [n] [(t/home-of n) "k1"]) others))) (str bare (unset (take 1 needs)))
                   "a 401 names only the options not set")
          (println (str "keyless: 401 with " (str/join " and " others) " set names " (first needs))))))
    (when (seq needs)
      (t/is-eq (answer (vs/jm "auth" nil)) (str bare ": auth is switched off for this client")
               "a 401 with auth off")
      (println "keyless: 401 with auth off says so"))
    (let [keyed (answer (apply vs/jm (mapcat (fn [n] [(t/home-of n) "k1"]) (if (seq needs) needs ["apikey"]))))]
      (t/is-eq keyed bare "a 401 with a credential")
      (println (str "keyless: 401 with a credential reads " keyed)))
    ;; The caller's own header under the scheme's name, its first letter upper
    ;; case: where it went out, the refusal names no option.
    (when (empty? credential)
      ;; The config omits the name where it is the default.
      (let [lower (let [n (vs/getprop auth "name")]
                    (cond (string? n) (str/lower-case n) (seq needs) "authorization" :else ""))
            where (let [w (vs/getprop auth "in")] (if (and (string? w) (seq w)) w "header"))]
        (if (or (not= "header" where) (empty? lower))
          (println "keyless: 401 with the caller's own header: none, the scheme places no header")
          (let [own (str (str/upper-case (subs lower 0 1)) (subs lower 1))
                tally (reduce
                       (fn [tally off]
                         (let [said (answer (if off
                                              (vs/jm "headers" (vs/jm own "OWN01") "auth" nil)
                                              (vs/jm "headers" (vs/jm own "OWN01"))))]
                           (if (= "OWN01" (get @given lower))
                             (do (t/is-eq said bare (str own " went out, yet the refusal reads: " said))
                                 (cond-> (update tally :sent inc) (= bare said) (update :read inc)))
                             (do (t/is-true (or (empty? needs)
                                                (str/starts-with? said (str bare ": ")))
                                            said)
                                 (update tally :removed inc)))))
                       {:sent 0 :read 0 :removed 0}
                       [false true])]
            (println (str "keyless: 401 with the caller's own header: sent " (:sent tally) ", bare " (:read tally)
                          (when (pos? (:removed tally)) (str ", removed " (:removed tally)))))))))))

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
          (let [held (t/at-home (client/options-map c))]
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
            scheme (map-or (first (listed (vs/getprop cfg "schemes"))) (vs/jm))
            credential (or (listed (vs/getprop scheme "credential")) (listed (vs/getprop cfg "credential")) [])
            auth (map-or (vs/getprop scheme "auth") (map-or (vs/getprop options "auth") (vs/jm)))]
        (cond
          (= "hmac" (vs/getprop scheme "kind"))
          (println "keyless: skipped, the first scheme signs, which the hmac feature does")

          (some #(let [v (vs/getprop options %)] (and (string? v) (seq v))) ["apikey" "secret"])
          (println "keyless: skipped, this SDK's config sets a credential")

          (seq credential) (refused credential)

          :else (sends auth)))))

  ;; The keyless client's request answered 401, through the steps an operation
  ;; takes from its point to its response: the error names the options the
  ;; scheme takes that the client has not set, and only those. With auth
  ;; switched off it says that, and with a credential it reads as it always has.
  (t/run-check rec "construction-keyless-401"
    (fn []
      (let [cfg (config/make-config)
            options (t/at-home (map-or (vs/getprop cfg "options") (vs/jm)))
            scheme (map-or (first (listed (vs/getprop cfg "schemes"))) (vs/jm))
            credential (or (listed (vs/getprop scheme "credential")) (listed (vs/getprop cfg "credential")) [])
            needs (mapv str (or (listed (vs/getprop scheme "needs")) (listed (vs/getprop cfg "needs")) []))
            auth (map-or (vs/getprop scheme "auth") (map-or (vs/getprop options "auth") (vs/jm)))]
        (cond
          (= "hmac" (vs/getprop scheme "kind"))
          (println "keyless: skipped, the first scheme signs, which the hmac feature does")

          (some #(let [v (vs/getprop options %)] (and (string? v) (seq v))) ["apikey" "secret"])
          (println "keyless: skipped, this SDK's config sets a credential")

          :else (unauthorized credential needs auth)))))

  ;; A base whose variable no option fills is refused outside test mode, and
  ;; takes the variable's test value in it.
  (t/run-check rec "construction-refuses-an-unfillable-server-variable"
    (fn []
      (let [templated "https://{region}.api.example.test"
            thrown (try (client/make-sdk (t/at-path (vs/jm "base" templated "auth" nil))) nil
                        (catch Throwable e e))
            e (when (instance? Throwable thrown) (core/ex->sdk thrown))
            msg (str (:msg e))]
        (t/is-eq (:code e) "server_var_required" (str thrown))
        (doseq [word ["the server variable 'region' is required" templated]]
          (t/is-true (str/includes? msg word) (str word ": " msg)))
        (t/is-eq (vs/getpath (client/options-map (client/test-sdk nil (t/at-path (vs/jm "base" templated))))
                             (t/path-of "base"))
                 "https://test-region.api.example.test" "the base in test mode"))))

  ;; An option of the wrong type is refused, naming the option and the value
  ;; given, with a credential in that value masked.
  (t/run-check rec "construction-refuses-an-invalid-option"
    (fn []
      (let [attempt (fn [opts]
                      (let [thrown (try (client/make-sdk (t/at-path opts)) nil (catch Throwable e e))]
                        [thrown (when (instance? Throwable thrown) (core/ex->sdk thrown))]))
            [thrown e] (attempt (vs/jm "auth" nil "base" (vs/jm "zz" "ZZVALUE1")))
            msg (str (:msg e))]
        (t/is-eq (:code e) "options_invalid" (str thrown))
        (doseq [word [(t/path-of "base") "ZZVALUE1"]]
          (t/is-true (str/includes? msg word) (str word ": " msg)))
        (let [[thrown e] (attempt (vs/jm "apikey" "ZZSECRET1" "base" (vs/jm "zz" "ZZSECRET1")))]
          (t/is-eq (:code e) "options_invalid" (str thrown))
          (doseq [form [(str (:msg e)) (str thrown) (pr-str e)]]
            (t/is-false (str/includes? form "ZZSECRET1") form))))))

  ;; The client reads its options once, from a map of its own that options-map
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
            c (client/make-sdk (t/at-path (vs/jm "base" keyless-base "auth" nil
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
        (let [copy (client/options-map c)]
          (.put ^java.util.Map (vs/getpath copy (t/path-of "headers")) "x-probe-b" "2")
          (vs/setpath copy (t/path-of "base") written))
        (call)
        (t/is-eq @sent (vec (repeat 3 [true ["x-probe-a"]])) "a request after a write")
        (let [held (client/options-map c)]
          (t/is-eq (vec (filter #(str/starts-with? (str %) "x-probe-")
                                (vs/keysof (vs/getpath held (t/path-of "headers")))))
                   ["x-probe-a"] "the headers the client holds")
          (t/is-eq (vs/getpath held (t/path-of "base")) keyless-base "the base the client holds"))))))
