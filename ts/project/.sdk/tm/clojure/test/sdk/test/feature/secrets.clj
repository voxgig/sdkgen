;; ProjectName SDK secrets feature behaviour tests.
;;
;; The contract under test: the credential OPTION keeps its exact old meaning
;; and always wins, because the feature places it FIRST in the provider
;; chain (a `memory` store named `options`) - explicit-beats-lookup falls
;; out of sekreto's first-hit rule rather than from special-case logic.
;; With the feature inactive nothing changes at all. With it active and the
;; option unset, the chain supplies the credential instead. A provider MISS
;; falls through unauthenticated; a provider ERROR FAILS the operation.
;;
;; EVERY CASE HERE BUILDS A LIVE CLIENT (client/make-sdk with
;; `system.fetch`), never client/test-sdk and never the sdk.test.feature
;; harness. Both of those replace `ctx.utility.fetcher` with an in-memory
;; mock, so a counter hung off system.fetch is NEVER REACHED - under a test
;; client both "no request was sent" and "the call failed" hold for a
;; healthy SDK carrying no secrets feature at all, and the pair asserts
;; nothing. An assertion that cannot fail pins no rule.
;;
;; So each fail-closed case proves its own counter FIRST, with the same
;; construction and a WORKING provider: one request must reach system.fetch
;; carrying the resolved credential. Only then does a zero from the broken
;; provider mean REFUSED rather than UNWIRED. And the failure is matched on
;; THE PROVIDER'S OWN MESSAGE, so an unrelated failure (a missing route, a
;; blocked op) cannot stand in for fail-closed.
;;
;; This file lives in the `feature/` container of the test tree on purpose:
;; it is generated only for a project whose model selects `secrets`, and
;; sdk.test-runner reaches it through the same sdk.config wiring the
;; feature itself is registered by.
(ns sdk.test.feature.secrets
  (:require [clojure.string :as str]
            [sdk.core :as core]
            [sdk.client :as client]
            [sdk.config :as config]
            [sdk.feature.secrets :as secrets]
            [sdk.testutil :as t]
            [voxgig.sekreto :as sekreto]
            [voxgig.sekreto.provider :as provider]
            [voxgig.struct :as vs]))


(def ^:private BASE "http://secrets.test/api")

;; Where the API's scheme signs, each client is pinned to one placing a key.
(defn- keyed-or [opts] (or (t/keyed opts) opts))

;; The scheme these clients use, the option it reads its credential from, and
;; the name a memory store holds it under.
(def ^:private SCHEME (when (some? (t/keyed)) (t/scheme-of (keyed-or (vs/jm)))))
(def ^:private CREDID (or (first (t/slot-ids SCHEME)) "apikey"))
(def ^:private CREDKEY (str/upper-case (str/replace CREDID #"[^A-Za-z0-9]" "_")))

;; The credential at its option, for the scheme these clients use.
(defn- cred [value second] (t/credential value second SCHEME))

;; Where the credential travels, as the scheme places it, and under the
;; DEFAULT client's auth.name, a header's lower-cased, else the name the API
;; declares. Read from a default client because a test's auth switched off
;; leaves no name.
(def ^:private CREDIN
  (let [place (when (vs/ismap SCHEME) (vs/getpath SCHEME "auth.in"))]
    (if (and (string? place) (not= "" place)) place "header")))

(def ^:private CREDNAME
  (let [name (vs/getpath (t/at-home (core/client-options (client/test-sdk nil (t/at-path (keyed-or nil))))) "auth.name")]
    (cond
      (not (and (string? name) (not= "" name))) core/HEADER-AUTH
      (= "header" CREDIN) (.toLowerCase ^String name java.util.Locale/ROOT)
      :else name)))

;; The credential a request carries where the scheme places it. Two copies
;; read as both, joined, so a request still holding the refused one fails.
(defn- placed [url headers]
  (let [decode (fn [s] (java.net.URLDecoder/decode (str/replace (str s) "+" "%2B") "UTF-8"))
        found (case CREDIN
                "query" (let [url (str url)
                              at (str/index-of url "?")]
                          (for [pair (if (nil? at) [] (str/split (subs url (inc at)) #"&"))
                                :let [[k v] (str/split pair #"=" 2)]
                                :when (= CREDNAME (decode k))]
                            (decode v)))
                "cookie" (for [piece (str/split (str (when (vs/ismap headers) (vs/getprop headers "cookie"))) #";")
                               :let [[k v] (str/split (str/trim piece) #"=" 2)]
                               :when (= CREDNAME k)]
                           (str v))
                (let [v (when (vs/ismap headers) (vs/getprop headers CREDNAME))]
                  (when (some? v) [(str v)])))]
    (when (seq found) (str/join ", " found))))

;; Named explicitly: a project that narrows the default allow.op set would
;; otherwise turn these into a false RED (the control leg refused before it
;; reached the transport), and the rule under test lives at the transport,
;; downstream of the allow gate either way.
(defn- allowop [] (vs/jt "create" "update" "load" "list" "remove" "command" "direct" "graphql"))


;; ---------------------------------------------------------------------------
;; The transport under test: a recording system.fetch. "Sent" is a fact
;; about the wire, not about a mock somewhere inside the pipeline.
;; ---------------------------------------------------------------------------

(defn- response [status data]
  (vs/jm "status" status "statusText" (if (< status 400) "OK" "ERR")
         "headers" (vs/jm) "body" "not-used" "json" (fn [] data)))


;; `reply` is (fn [n url fetchdef] -> [res err]); nil means 200 {ok true}.
;; The credential is snapshotted AS A STRING at call time: the fetchdef's
;; header map is the live spec map the retry rewrites IN PLACE, so holding
;; the map would make every recorded call show the last token.
(defn- counting-fetch
  ([] (counting-fetch nil))
  ([reply]
   (let [calls (atom [])
         stub {:calls calls}]
     (assoc stub :fetch
            (fn [url fetchdef]
              (let [headers (vs/getprop fetchdef "headers")
                    n (inc (count @calls))]
                (swap! calls conj {:url url
                                   :auth (placed url headers)
                                   :values (if (vs/ismap headers)
                                             (str/join "\n" (map str (vals headers)))
                                             "")
                                   :method (vs/getprop fetchdef "method")
                                   :body (vs/getprop fetchdef "body")
                                   :redirect (vs/getprop fetchdef "redirect")
                                   :ctype (when (vs/ismap headers) (vs/getprop headers "content-type"))
                                   :authz (when (vs/ismap headers) (vs/getprop headers "authorization"))
                                   :headers (if (vs/ismap headers) (into {} headers) {})})
                (if reply
                  (reply n url fetchdef)
                  [(response 200 (vs/jm "ok" true "n" n)) nil])))))))


(defn- sent [stub] (count (deref (:calls stub))))
(defn- call-at [stub i] (nth (deref (:calls stub)) i nil))

;; What went out, for a failure message that names the leak rather than
;; just its count.
(defn- wire [stub]
  (str/join ", " (map (fn [c] (str (:url c) " auth=" (pr-str (:auth c))))
                      (deref (:calls stub)))))


;; A result, summarised. NEVER pr-str a raw result: an SDK error carries
;; its context, the context carries the client, and the client carries the
;; root context - so printing one is an infinite walk (a StackOverflowError,
;; and it fires while BUILDING an assertion message, which turns a passing
;; test red for the wrong reason).
(defn- brief [res]
  (if (vs/ismap res)
    (let [err (vs/getprop res "err")]
      (str "{ok=" (vs/getprop res "ok")
           " status=" (vs/getprop res "status")
           (if (some? err)
             (str " err=" (pr-str (core/err-code err)) ":" (pr-str (core/err-msg err)))
             "")
           "}"))
    (str res)))


;; ---------------------------------------------------------------------------
;; Providers. `reify`, NEVER `defrecord`: make-options runs the options
;; through vs/merge and vs/validate, which deep-copy every java.util.Map -
;; and a defrecord IS one, so it would arrive at the chain as a plain
;; LinkedHashMap with the protocol gone. A reify is not a Map and survives.
;; ---------------------------------------------------------------------------

(defn- fixed-provider [name value]
  (reify provider/Provider
    (lookup [_ n] (when (= n name) value))
    (describe [_] "fixed:test")))

(defn- broken-provider [msg]
  (reify provider/Provider
    (lookup [_ _] (throw (sekreto/sekretoerror msg)))
    (describe [_] "broken:test")))

(defn- miss-provider []
  (reify provider/Provider
    (lookup [_ _] nil)
    (describe [_] "miss:test")))

;; Records the names it was asked for, so "the chain asked for the right
;; secret" is observable rather than assumed.
(defn- watching-provider [asked name value]
  (reify provider/Provider
    (lookup [_ n] (swap! asked conj n) (when (= n name) value))
    (describe [_] "watching:test")))


;; ---------------------------------------------------------------------------
;; A LIVE client. Mode stays "live", the test feature is never activated,
;; so core/u-fetcher really does call system.fetch.
;; ---------------------------------------------------------------------------

(defn- live-sdk [stub & {:keys [credential auth auth-off secret secrets extra]}]
  (let [opts (vs/jm "base" BASE
                    "allow" (vs/jm "op" (allowop))
                    "system" (vs/jm "fetch" (:fetch stub)))]
    (.putAll ^java.util.Map opts (cred credential secret))
    (when auth (.put ^java.util.Map opts "auth" auth))
    (when auth-off (.put ^java.util.Map opts "auth" (vs/jm "active" false)))
    (when secrets (.put ^java.util.Map opts "feature" (vs/jm "secrets" secrets)))
    (when extra (.putAll ^java.util.Map opts extra))
    (client/make-sdk (t/at-path (keyed-or opts)))))


(defn- sekopts [& kvs]
  (apply vs/jm (concat ["active" true] kvs)))


(defn- feature-of [sdk name]
  (first (filter (fn [f] (= name (core/feature-get-name f)))
                 (deref (core/client-features sdk)))))


(defn- listener
  "A server on 127.0.0.1 that records each request in `seen` and answers it
  as `answer` says, [status location body]."
  ^com.sun.net.httpserver.HttpServer [^java.util.List seen answer]
  (let [server (com.sun.net.httpserver.HttpServer/create (java.net.InetSocketAddress. "127.0.0.1" 0) 0)]
    (.createContext server "/"
                    (reify com.sun.net.httpserver.HttpHandler
                      (handle [_ ex]
                        (let [uri (.getRequestURI ex)
                              ;; The target with its query: a query alone is another request.
                              path (str (.getRawPath uri) (when-let [q (.getRawQuery uri)] (str "?" q)))
                              sent (String. (.readAllBytes (.getRequestBody ex)) "UTF-8")
                              [code to text] (answer path)
                              body (.getBytes ^String text "UTF-8")
                              size (alength ^bytes body)]
                          (.add seen {:method (.getRequestMethod ex) :path path :body sent})
                          (when to (.set (.getResponseHeaders ex) "Location" to))
                          (.set (.getResponseHeaders ex) "Content-Type" "application/json")
                          (.sendResponseHeaders ex (int code) (long (if (pos? size) size -1)))
                          (.write (.getResponseBody ex) body)
                          (.close ex)))))
    (.start server)
    server))

;; The value u-prepare-auth writes for a token, in the form the DEFAULT
;; client's auth gives: under Basic the token is the key half of the encoded
;; pair, and a prefix is space-joined. The query and the cookie take the key
;; as it is.
(defn- credential [token secret]
  (let [auth (when (= "header" CREDIN)
               (vs/getprop (t/at-home (core/client-options (client/test-sdk nil (t/at-path (keyed-or nil))))) "auth"))
        prefix (let [p (vs/getprop auth "prefix")] (if (string? p) p ""))
        value (if (and (vs/ismap SCHEME) (= "basic" (vs/getprop SCHEME "kind")))
                (.encodeToString (java.util.Base64/getEncoder)
                                 (.getBytes (str token ":" secret) "UTF-8"))
                token)]
    (if (= "" prefix) value (str prefix " " value))))

(defn- credential-is
  ([got token msg] (credential-is got token msg ""))
  ([got token msg secret]
   (t/is-eq (str (or got "")) (credential token secret)
            (str msg ": the " CREDIN " " CREDNAME " carries " token))))

(defn- with-origins
  "Runs `run` with two listeners: the origin answers the exchange as the atom
  `:answer` says and records the rest in `:seen`; `:elsewhere` is the other's."
  [run]
  (let [elsewhere (java.util.Collections/synchronizedList (java.util.ArrayList.))
        seen (java.util.Collections/synchronizedList (java.util.ArrayList.))
        answer (atom [307 ""])
        other (listener elsewhere (fn [_] [200 nil "{\"access_token\":\"ELSEWHERE01\"}"]))
        origin (listener seen (fn [path]
                                (if (= path "/api/auth/token")
                                  (conj @answer "")
                                  [200 nil "{\"access_token\":\"MOVED01\"}"])))
        at (str "http://127.0.0.1:" (.getPort (.getAddress origin)))]
    (try
      (run {:elsewhere elsewhere :seen seen :answer answer :origin at :base (str at "/api")
            :away (str "http://127.0.0.1:" (.getPort (.getAddress other)) "/api/auth/token")})
      (finally
        (.stop origin 0)
        (.stop other 0)))))

(defn- redirect-direct [o status location xextra]
  (.clear ^java.util.List (:elsewhere o))
  (.clear ^java.util.List (:seen o))
  (reset! (:answer o) [status location])
  (let [exchange (vs/jm "active" true)]
    (doseq [[k v] xextra] (vs/setprop exchange k v))
    (client/direct (client/make-sdk
                    (t/at-path
                     (keyed-or (vs/jm "base" (:base o)
                                      "refresh" "REFRESH01"
                                      "allow" (vs/jm "op" (allowop))
                                      "feature" (vs/jm "secrets" (sekopts "name" "refresh_token"
                                                                          "exchange" exchange))))))
                   (vs/jm "path" "/thing"))))


;; ---------------------------------------------------------------------------
;; THE ENTITY PATH. Reached through the client utility view, exactly as
;; sdk.test.pipeline and sdk.test.feature reach it, because a TEMPLATE
;; cannot name this API's entities. The transport crossing is core's own:
;; u-make-request calls (uget ctx :fetcher) - the same slot, the same
;; wrapper, the same fetchdef - and u-done raises the SDK error the way a
;; generated op does.
;; ---------------------------------------------------------------------------

(defn- entity-op [sdk opname]
  (let [rootctx (core/client-root-ctx sdk)
        ctx (core/make-context
             (vs/jm "opname" opname "entity" {:get-name (fn [] "widget")})
             rootctx)
        opts (t/at-home (core/client-options sdk))
        gstr (fn [k] (let [v (vs/getprop opts k)] (if (string? v) v "")))
        spec (core/make-spec (vs/jm "base" (gstr "base") "prefix" (gstr "prefix")
                                    "suffix" (gstr "suffix") "path" "/widget"
                                    "method" "GET" "params" (vs/jm) "query" (vs/jm)
                                    "headers" ((core/uget ctx :prepare-headers) ctx)
                                    "step" "start"))]
    (core/oset! ctx :spec spec)
    (try
      (let [[_ aerr] ((core/uget ctx :prepare-auth) ctx)]
        (when aerr (core/sdk-throw aerr)))
      (let [[_ rerr] ((core/uget ctx :make-request) ctx)]
        (when rerr (core/sdk-throw rerr)))
      (let [[_ perr] ((core/uget ctx :make-response) ctx)]
        (when perr (core/sdk-throw perr)))
      (let [[_ merr] ((core/uget ctx :make-result) ctx)]
        (when merr (core/sdk-throw merr)))
      {:ok true :data ((core/uget ctx :done) ctx)}
      (catch clojure.lang.ExceptionInfo e
        {:ok false :err (core/ex->sdk e) :msg (.getMessage e)}))))


;; ---------------------------------------------------------------------------
;; The client-credentials grant: a form body, the client's own Basic
;; credentials, and the token renewed on a refusal or once its life is spent.
;; ---------------------------------------------------------------------------

(def ^:private CLIENTID "CLIENT01")
;; Each half is form-encoded before the pair is joined: the colon, the slash
;; and the space must not reach the Basic value as they are.
(def ^:private CLIENTSECRET "S3CR:ET/01 x")
(def ^:private CLIENTPAIR "CLIENT01:S3CR%3AET%2F01+x")
(def ^:private GRANTFORM "grant_type=client_credentials")

;; A store of its own, so the options the caller set do not carry the pair.
(defn- client-store []
  (reify provider/Provider
    (lookup [_ n] (get {"client.id" CLIENTID "client.secret" CLIENTSECRET} n))
    (describe [_] "client:test")))

(defn- grant-secrets [xextra store]
  (let [exchange (vs/jm "active" true "grant" "client_credentials")]
    (doseq [[k v] xextra] (vs/setprop exchange k v))
    (sekopts "providers" (vs/jt store) "exchange" exchange)))

;; The token endpoint answers ACCESS0<k> to the k-th purchase, stating
;; `expires` when set and answering 500 from purchase `fail`; the API answers
;; `api` of its call number.
(defn- grant-fetch [& {:keys [expires fail api] :or {api (constantly 200)}}]
  (let [issued (atom 0)
        apicalls (atom 0)]
    (counting-fetch
     (fn [_n url _fd]
       (if (str/ends-with? url "auth/token")
         (let [k (swap! issued inc)
               answer (vs/jm "access_token" (str "ACCESS0" k))]
           (when expires (vs/setprop answer "expires_in" expires))
           (if (and fail (>= k fail))
             [(response 500 (vs/jm)) nil]
             [(response 200 answer) nil]))
         (let [status (api (swap! apicalls inc))]
           [(response status (vs/jm "ok" (< status 400))) nil]))))))

(defn- token-calls [stub]
  (filterv #(str/ends-with? (str (:url %)) "auth/token") (deref (:calls stub))))

(defn- api-calls [stub]
  (filterv #(not (str/ends-with? (str (:url %)) "auth/token")) (deref (:calls stub))))

;; Every purchase was the grant: this form body, and the client's own Basic
;; credentials. Answers how many there were.
(defn- granted [stub body pair what]
  (doseq [c (token-calls stub)]
    (t/is-eq (:ctype c) "application/x-www-form-urlencoded" (str what ": form-encoded"))
    (t/is-eq (:authz c) (str "Basic " (.encodeToString (java.util.Base64/getEncoder)
                                                       (.getBytes ^String pair "UTF-8")))
             (str what ": the client's Basic credentials"))
    (t/is-eq (:body c) body (str what ": the form body"))
    (t/is-eq (:redirect c) "manual" (str what ": no redirect followed")))
  (count (token-calls stub)))

;; Every string a value holds, wherever it sits: the options carry a provider
;; and a transport, which no serialiser takes.
(defn- flat [v]
  (cond
    (string? v) v
    (instance? java.util.Map v) (str/join "," (map (fn [[k x]] (str k ":" (flat x))) v))
    (instance? java.util.List v) (str/join "," (map flat v))
    :else (str v)))

;; A grant client with no system.fetch, asked once: the refusal it gets.
(defn grant-getonly-probe []
  (let [res (client/direct (client/make-sdk
                            (t/at-path
                             (keyed-or (vs/jm "base" "http://127.0.0.1:9/api"
                                              "allow" (vs/jm "op" (allowop))
                                              "feature" (vs/jm "secrets" (grant-secrets {} (client-store)))))))
                           (vs/jm "path" "/thing"))]
    (str (core/err-msg (vs/getprop res "err")))))

;; A JVM cannot set its own environment, so the probe runs in a child JVM.
;; It gets this JVM's heap ceiling, which a larger test heap raises.
(defn- grant-getonly-child []
  (let [pb (ProcessBuilder. ^java.util.List
            [(.orElse (.command (.info (java.lang.ProcessHandle/current))) "java")
             (str "-Xmx" (quot (.maxMemory (Runtime/getRuntime)) 1048576) "m")
             "-XX:+UseSerialGC" "-XX:TieredStopAtLevel=1"
             "-cp" (System/getProperty "java.class.path") "clojure.main" "-e"
             (str "(require 'sdk.test.feature.secrets) "
                  "(print (sdk.test.feature.secrets/grant-getonly-probe)) (flush) (System/exit 0)")])
        _ (.put (.environment pb) "VOXGIG_GETONLY_GUARD" "TRUE")
        _ (.redirectError pb java.lang.ProcessBuilder$Redirect/INHERIT)
        proc (.start pb)
        text (slurp (.getInputStream proc))]
    (t/is-eq (.waitFor proc) 0 text)
    text))

(defn- client-grant [rec]
  (t/run-check
   rec "secrets-exchange-the-client-credentials-grant"
   (fn []
     (let [probe (vs/jm "path" "/thing")
           grant-sdk (fn [stub xextra & [extra]]
                       (live-sdk stub :secrets (grant-secrets xextra (client-store)) :extra extra))
           bought (atom 0)]

       (let [stub (grant-fetch)
             res (client/direct (grant-sdk stub {} (vs/jm "client" (vs/jm "scope" "payments:read accounts"))) probe)]
         (t/is-eq (vs/getprop res "ok") true (brief res))
         (t/is-eq (count (token-calls stub)) 1 "one purchase")
         (swap! bought + (granted stub (str GRANTFORM "&scope=payments%3Aread+accounts") CLIENTPAIR
                                  "with a scope"))
         (credential-is (:auth (first (api-calls stub))) "ACCESS01" "the bought token"))

       (let [stub (grant-fetch :expires 3600)
             sdk (grant-sdk stub {})]
         (client/direct sdk probe)
         (client/direct sdk probe)
         (t/is-eq (count (token-calls stub)) 1 "a token still in its life is not rebought")
         (swap! bought + (granted stub GRANTFORM CLIENTPAIR "without a scope"))
         (credential-is (:auth (second (api-calls stub))) "ACCESS01" "the token serves the next request"))

       (let [stub (grant-fetch)
             sdk (grant-sdk stub {} (vs/jm "client" (vs/jm "id" "EXPLICITID01" "secret" "EXPLICITSECRET01")))]
         (client/direct sdk probe)
         (swap! bought + (granted stub GRANTFORM "EXPLICITID01:EXPLICITSECRET01" "explicit options"))
         (t/is-eq (sekreto/getfrom (secrets/sek (secrets/of sdk)) "options" "client.id") "EXPLICITID01"
                  "the explicit id seats in the options store"))

       (let [stub (grant-fetch :api (fn [n] (if (= 1 n) 401 200)))
             res (client/direct (grant-sdk stub {}) probe)
             refusal (dec (count (token-calls stub)))]
         (t/is-eq (vs/getprop res "ok") true (brief res))
         (t/is-eq (count (token-calls stub)) 2 "a refusal buys another token")
         (t/is-eq (count (api-calls stub)) 2 "the request is retried")
         (credential-is (:auth (second (api-calls stub))) "ACCESS02" "the retry")
         (swap! bought + (granted stub GRANTFORM CLIENTPAIR "on a refusal"))

         (let [stub (grant-fetch :expires 1)
               sdk (grant-sdk stub {})]
           (client/direct sdk probe)
           (Thread/sleep 1100)
           (client/direct sdk probe)
           (t/is-eq (count (token-calls stub)) 2 "an expired token is renewed before it is sent")
           (t/is-eq (count (api-calls stub)) 2 "the renewal waits for no refusal")
           (credential-is (:auth (second (api-calls stub))) "ACCESS02" "the renewed token")
           (swap! bought + (granted stub GRANTFORM CLIENTPAIR "on expiry"))

           (let [expiry (dec (count (token-calls stub)))
                 stub (counting-fetch)
                 res (client/direct (live-sdk stub :secrets (grant-secrets {} (miss-provider))) probe)]
             (t/is-eq (vs/getprop res "ok") false (brief res))
             (t/is-true (str/includes? (str (core/err-msg (vs/getprop res "err")))
                                       (str "no client credentials: the provider chain has no 'client.id', "
                                            "and " (t/path-of "client.id") " is unset"))
                        (brief res))
             (t/is-eq (sent stub) 0 (str "nothing went out: " (wire stub)))

             ;; No system.fetch: a supplied one is the caller's, and is not
             ;; guarded. Nothing listens on port 9, so a purchase the guard
             ;; let through fails there.
             (let [out (if (= "TRUE" (System/getenv "VOXGIG_GETONLY_GUARD"))
                         (grant-getonly-probe)
                         (grant-getonly-child))
                   getonly (if (str/includes? out "[GET-ONLY GUARD] blocked POST /api/auth/token") 1 0)]
               (t/is-eq getonly 1 out)

               ;; Bought, refused, and the second purchase fails: the refusal
               ;; is the answer. Then the first purchase fails.
               (let [stub (grant-fetch :api (constantly 401) :fail 2)
                     sdk (grant-sdk stub {})
                     failed (client/direct sdk probe)
                     broken (client/direct (grant-sdk (grant-fetch :fail 1) {}) probe)
                     basic (.encodeToString (java.util.Base64/getEncoder) (.getBytes ^String CLIENTPAIR "UTF-8"))
                     cleaned (core/ucall (core/client-root-ctx sdk) :clean
                                         (str "id " CLIENTID ", secret " CLIENTSECRET ", basic " basic))
                     surfaces [(flat (core/client-options sdk))
                               (brief failed)
                               (brief broken)
                               (str cleaned)]
                     leaks (count (filter (fn [text] (some #(str/includes? text %) [CLIENTID CLIENTSECRET basic]))
                                          surfaces))]
                 (t/is-eq (count (token-calls stub)) 2 "bought, then the second purchase failed")
                 (t/is-eq (vs/getprop failed "ok") false "the refusal is the answer")
                 (t/is-true (str/includes? (brief broken) "token exchange failed: 500") (brief broken))
                 (t/is-eq leaks 0 (str "a client credential was carried out: " (pr-str surfaces)))
                 (println (str "secrets: client credentials grant bought " @bought " token(s), renewed "
                               refusal " on a refusal and " expiry " on expiry, refused " getonly
                               " under GET-only, " leaks " leak(s)")))))))))))


(defn- lower [s] (.toLowerCase (str s) java.util.Locale/ROOT))

;; A call passing its own credential header sends that value, as u-prepare-auth
;; leaves it, in either case of the name: the feature neither replaces nor
;; removes it, whatever the chain resolves, and its refusal buys no token.
(defn- own-header [rec]
  (t/run-check
   rec "secrets-a-calls-own-header-goes-out-as-set"
   (fn []
     (if (not= "header" CREDIN)
       (println (str "SKIP the call's own header: the credential travels in the " CREDIN))
       (let [upper (str (.toUpperCase (subs CREDNAME 0 1) java.util.Locale/ROOT) (subs CREDNAME 1))
             kept (atom 0)
             seen (atom 0)]
         (doseq [name [CREDNAME upper]
                 chain [:off :empty :resolved :refused]]
           (let [stub (counting-fetch
                       (fn [_n url _fd]
                         (cond
                           (str/ends-with? url "auth/token")
                           [(response 200 (vs/jm "access_token" "ACCESS01")) nil]
                           (= :refused chain) [(response 401 (vs/jm "err" "refused")) nil]
                           :else [(response 200 (vs/jm "ok" true)) nil])))
                 secrets (case chain
                           :off (vs/jm "active" false)
                           :empty (sekopts "providers" (vs/jt (miss-provider)))
                           :resolved (sekopts "providers" (vs/jt (fixed-provider CREDID "CHAINKEY01")))
                           :refused (sekopts "name" "refresh_token"
                                             "providers" (vs/jt (fixed-provider "refresh_token" "REFRESH01"))
                                             "exchange" (vs/jm "active" true)))
                 at (str "chain " chain ", header " name)
                 sdk (live-sdk stub :secrets secrets)
                 ;; A call giving the header as an argument that its operation declares.
                 argument (vs/jm "name" "own" "orig" name)
                 ctx (core/make-context (vs/jm "opname" "load"
                                               "point" (vs/jm "args" (vs/jm "header" (vs/jt argument)))
                                               "reqmatch" (vs/jm "own" "OWN01"))
                                        (core/client-root-ctx sdk))]
             (client/direct sdk (vs/jm "path" "/thing" "ctrl" (vs/jm "headers" (vs/jm name "OWN01"))))
             ((core/uget ctx :fetcher) ctx (str BASE "/thing")
                                       (vs/jm "method" "GET" "headers" (vs/jm name "OWN01")))
             (when (= :refused chain)
               (t/is-eq [(count (api-calls stub)) (count (token-calls stub))] [2 1]
                        (str at ": a refusal of the call's own credential is not retried")))
             (doseq [c (api-calls stub)]
               (swap! seen inc)
               (t/is-eq (vec (for [[k v] (:headers c) :when (= CREDNAME (lower k))] (str v)))
                        ["OWN01"]
                        (str at ": the call's own credential did not go out alone"))
               (swap! kept inc))))
         (t/is-true (pos? @seen) "no request reached the wire")
         (println (str "secrets: the call's own header kept on " @kept " of " @seen " request(s)")))))))

;; Under a scheme that signs, the signature is the credential: the feature
;; places no header of its own beside it, so the key goes out only in the
;; signature's own header.
(defn- signing-alone [rec]
  (t/run-check
   rec "secrets-a-signing-scheme-sends-the-key-in-the-signature-alone"
   (fn []
     (if-not (t/signs?)
       (println "SKIP a signing scheme: a client of these options does not sign")
       (let [signer (t/scheme-of)
             stub (counting-fetch)
             opts (doto (t/credential "SIGNKEY01" "SIGNSECRET01" signer)
                    (.putAll ^java.util.Map
                             (vs/jm "base" BASE
                                    "allow" (vs/jm "op" (allowop))
                                    "system" (vs/jm "fetch" (:fetch stub))
                                    "feature" (vs/jm "secrets" (sekopts)))))
             sdk (client/make-sdk (t/at-path (t/signed opts)))
             header (lower (vs/getpath signer "hmac.header"))
             _ (client/direct sdk (vs/jm "path" "/thing"))
             calls (api-calls stub)
             beside (count (for [c calls
                                 [k v] (:headers c)
                                 :let [key (lower k)]
                                 :when (and (not= header key)
                                            (or (= "authorization" key) (str/includes? (str v) "SIGNKEY01")))]
                             key))]
         (doseq [c calls]
           (t/is-true (some #(= header (lower %)) (keys (:headers c)))
                      (str "the request carries no signature in " header)))
         (t/is-true (pos? (count calls)) "no request reached the wire")
         (t/is-eq beside 0 "a header beside the signature carried the key")
         (println (str "secrets: signed " (count calls) " request(s) in " header ", " beside
                       " credential header(s) beside it")))))))


;; With the feature active the auth step leaves no mark, since the credential
;; is placed later, at the transport: a refusal reads as the server sent it.
(defn- refusal-reads-bare [rec]
  (t/run-check
   rec "secrets-a-refusal-reads-bare-with-the-feature-active"
   (fn []
     (let [seen (atom [0 0 0])
           refused (fn [secrets]
                     (let [issued (atom 0)
                           stub (counting-fetch
                                 (fn [_n url _fd]
                                   (if (str/ends-with? url "auth/token")
                                     [(response 200 (vs/jm "access_token"
                                                           (str "ACCESS0" (swap! issued inc)))) nil]
                                     [(response 401 (vs/jm "err" "refused")) nil])))
                           res (entity-op (live-sdk stub :secrets secrets) "list")
                           msg (str (:msg res))]
                       (t/is-true (not (:ok res)) "a 401 did not fail the operation")
                       (t/is-true (re-find #"request: 401: [^:]*$" msg)
                                  (str "expected a bare message, got: " msg))
                       stub))
           counted (fn [i] (swap! seen update i inc))]
       (let [stub (refused (sekopts "providers" (vs/jt (fixed-provider CREDID "BAREKEY01"))))]
         (credential-is (:auth (first (api-calls stub))) "BAREKEY01" "resolved")
         (counted 0))
       (let [stub (refused (sekopts "name" "refresh_token"
                                    "providers" (vs/jt (fixed-provider "refresh_token" "BAREREFRESH01"))
                                    "exchange" (vs/jm "active" true)))]
         (t/is-eq (count (token-calls stub)) 2 "the first purchase and one on the refusal")
         (t/is-eq (count (api-calls stub)) 2 "retried once")
         (credential-is (:auth (second (api-calls stub))) "ACCESS02" "the retry")
         (counted 1))
       (let [stub (refused (sekopts "providers" (vs/jt (miss-provider))))]
         (t/is-true (nil? (:auth (first (api-calls stub)))) "nothing resolved, yet a credential went out")
         (counted 2))
       (let [[a b c] @seen]
         (println (str "secrets: 401 bare with a resolved credential: " a
                       ", after a purchase: " b ", with none: " c)))))))


;; ---------------------------------------------------------------------------

(defn- placement-checks [rec]
  (letfn [(chk [name thunk] (t/run-check rec name thunk))]

    ;; ---- INACTIVE COSTS NOTHING ----

    (chk "secrets-inactive-credential-unchanged"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :credential "OPTKEY01" :secret "PASS01")
                 res (client/direct sdk (vs/jm "path" "/thing"))]
             (t/is-true (= true (vs/getprop res "ok")) (str "direct failed: " (brief res)))
             (t/is-eq (sent stub) 1 "one request")
             (credential-is (:auth (call-at stub 0)) "OPTKEY01" "inactive" "PASS01")
             ;; No feature, no instance.
             (t/is-nil (feature-of sdk "secrets") "no secrets feature installed"))))

    (chk "secrets-inactive-no-credential-no-header"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :auth-off true)]
             (client/direct sdk (vs/jm "path" "/thing"))
             (t/is-eq (sent stub) 1 "one request")
             (t/is-nil (:auth (call-at stub 0)) "no credential header"))))

    ;; ---- the credential option KEEPS ITS MEANING ----

    (chk "secrets-credential-option-wins-on-the-wire"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :credential "OPTKEY01"
                               :secrets (sekopts "providers"
                                                 (vs/jt (fixed-provider CREDID "CHAINKEY01"))))
                 res (client/direct sdk (vs/jm "path" "/thing"))]
             (t/is-true (= true (vs/getprop res "ok")) (str "direct failed: " (brief res)))
             (t/is-eq (sent stub) 1 "one request")
             (credential-is (:auth (call-at stub 0)) "OPTKEY01" "the credential option wins")
             ;; The explicit option is a REAL STORE, not a special case: a
             ;; directed read names it like any other provider.
             ;; Reached through the feature's own public accessor, which is
             ;; the clojure spelling of ts's sdk.secrets().
             (let [f (secrets/of sdk)]
               (t/is-some f "secrets feature installed")
               (t/is-eq (sekreto/getfrom (secrets/sek f) "options" CREDID)
                        "OPTKEY01" "directed read of the options store")))))

    (chk "secrets-a-resolved-key-is-placed-as-prepare-auth-places-it"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :secret "PASS01"
                               :secrets (sekopts "providers"
                                                 (vs/jt (fixed-provider CREDID "CHAINKEY05"))))
                 res (client/direct sdk (vs/jm "path" "/thing"))]
             (t/is-true (= true (vs/getprop res "ok")) (str "direct failed: " (brief res)))
             (credential-is (:auth (call-at stub 0)) "CHAINKEY05" "the secret kept" "PASS01"))))

    (chk "secrets-omitted-credential-defers-to-the-chain"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :secrets (sekopts "providers"
                                                      (vs/jt (fixed-provider CREDID "CHAINKEY01"))))
                 f (feature-of sdk "secrets")]
             (t/is-some f "secrets feature installed")
             ;; Nothing is resolved before the first operation: init builds
             ;; the chain and never looks anything up.
             (t/is-eq (secrets/credential f) "" "unresolved before the first op")
             (client/direct sdk (vs/jm "path" "/thing"))
             (t/is-eq (sent stub) 1 "one request")
             (credential-is (:auth (call-at stub 0)) "CHAINKEY01" "chain")
             (t/is-eq (secrets/credential f) "CHAINKEY01" "held in feature state")
             ;; THE SHARED OPTIONS MAP IS NEVER WRITTEN.
             (t/is-true (contains? #{nil ""} (t/walk (t/at-home (client/options sdk)) CREDID))
                        "the options map is untouched"))))

    (chk "secrets-custom-provider-is-asked-for-the-right-name"
         (fn []
           (let [asked (atom [])
                 stub (counting-fetch)
                 sdk (live-sdk stub :secrets (sekopts "providers"
                                                      (vs/jt (watching-provider asked CREDID "CUSTOM01"))))]
             (client/direct sdk (vs/jm "path" "/thing"))
             (credential-is (:auth (call-at stub 0)) "CUSTOM01" "custom provider")
             (t/is-deep (vec @asked) [CREDID] "asked for the configured secret name"))))

    (chk "secrets-a-miss-everywhere-sends-unauthenticated"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :secrets (sekopts "providers" (vs/jt (miss-provider))))]
             (client/direct sdk (vs/jm "path" "/thing"))
             (t/is-eq (sent stub) 1 "the request still goes out")
             (t/is-nil (:auth (call-at stub 0)) "no credential header"))))

    ;; ---- FAIL CLOSED: a provider ERROR is not a miss ----
    ;;
    ;; direct() and graphql() run NO feature hooks at all. They are covered
    ;; because resolution lives at the TRANSPORT, which every wire path
    ;; crosses - which is the whole reason it lives there.

    (chk "secrets-provider-error-fails-direct-rather-than-sending"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :secrets (sekopts "providers"
                                                      (vs/jt (broken-provider "vault unreachable"))))
                 res (client/direct sdk (vs/jm "path" "/thing"))]
             (t/is-eq (sent stub) 0
                      (str "a request must not go out unauthenticated because a"
                           " provider broke, but one reached the transport: " (wire stub)))
             (t/is-eq (vs/getprop res "ok") false (str "expected a failure, got " (brief res)))
             (let [err (vs/getprop res "err")]
               (t/is-eq (core/err-code err) "secrets_provider" "error code")
               (t/is-true (str/includes? (core/err-msg err) "vault unreachable")
                          (str "expected the provider's own message, got "
                               (pr-str (core/err-msg err)))))

             ;; CONTROL, which makes that zero mean REFUSED rather than
             ;; UNWIRED: the same construction with a WORKING provider must
             ;; reach the same transport, once, carrying the credential.
             (let [control (counting-fetch)
                   ok (client/direct
                       (live-sdk control :secrets (sekopts "providers"
                                                           (vs/jt (fixed-provider CREDID "RAWKEY01"))))
                       (vs/jm "path" "/thing"))]
               (t/is-eq (vs/getprop ok "ok") true (str "the control request failed: " (brief ok)))
               (t/is-eq (sent control) 1
                        "the control request never reached system.fetch, so this test cannot observe a request going out at all")
               (credential-is (:auth (call-at control 0)) "RAWKEY01" "control")))))

    (chk "secrets-provider-error-fails-graphql-rather-than-sending"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :secrets (sekopts "providers"
                                                      (vs/jt (broken-provider "vault unreachable"))))
                 res (client/graphql sdk "{ thing }" nil)]
             (t/is-eq (sent stub) 0
                      (str "a graphql request must not go out unauthenticated,"
                           " but one reached the transport: " (wire stub)))
             (t/is-eq (vs/getprop res "ok") false (str "expected a failure, got " (brief res)))
             (t/is-true (str/includes? (core/err-msg (vs/getprop res "err")) "vault unreachable")
                        "the provider's own message")

             (let [control (counting-fetch)
                   ok (client/graphql
                       (live-sdk control :secrets (sekopts "providers"
                                                           (vs/jt (fixed-provider CREDID "RAWKEY01"))))
                       "{ thing }" nil)]
               (t/is-eq (vs/getprop ok "ok") true (str "the control request failed: " (brief ok)))
               (t/is-eq (sent control) 1
                        "the control graphql request never reached system.fetch")
               (credential-is (:auth (call-at control 0)) "RAWKEY01" "control")))))

    (chk "secrets-provider-error-fails-the-entity-path-rather-than-sending"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :secrets (sekopts "providers"
                                                      (vs/jt (broken-provider "vault unreachable"))))
                 res (entity-op sdk "load")]
             (t/is-eq (sent stub) 0
                      (str "an entity op must not go out unauthenticated: " (wire stub)))
             (t/is-eq (:ok res) false (str "expected the op to fail, got " (:msg res)))
             (t/is-true (str/includes? (str (:msg res)) "vault unreachable")
                        (str "expected the provider's own message, got " (pr-str (:msg res))))

             (let [control (counting-fetch)
                   ok (entity-op
                       (live-sdk control :secrets (sekopts "providers"
                                                           (vs/jt (fixed-provider CREDID "RAWKEY01"))))
                       "load")]
               (t/is-eq (:ok ok) true (str "the control entity op failed: " (:msg ok)))
               (t/is-eq (sent control) 1
                        "the control entity op never reached system.fetch, so this test cannot observe a request going out at all")
               (credential-is (:auth (call-at control 0)) "RAWKEY01" "control")))))

    ;; A FAILED RESOLUTION IS NEVER CACHED. Holding one would mean a
    ;; transient vault outage poisoned the client permanently - every later
    ;; operation failing with the original error long after it recovered.
    (chk "secrets-a-failed-resolution-is-never-cached"
         (fn []
           (let [broken (atom true)
                 flaky (reify provider/Provider
                         (lookup [_ n]
                           (when @broken (throw (sekreto/sekretoerror "vault unreachable")))
                           (when (= n CREDID) "RECOVERED01"))
                         (describe [_] "flaky:test"))
                 stub (counting-fetch)
                 sdk (live-sdk stub :secrets (sekopts "providers" (vs/jt flaky)))]
             (t/is-eq (vs/getprop (client/direct sdk (vs/jm "path" "/thing")) "ok") false "first op fails")
             (t/is-eq (sent stub) 0 (str "nothing on the wire: " (wire stub)))
             (reset! broken false)
             (let [res (client/direct sdk (vs/jm "path" "/thing"))]
               (t/is-eq (vs/getprop res "ok") true (str "second op should recover: " (brief res)))
               (t/is-eq (sent stub) 1 "the recovered op reaches the wire")
               (credential-is (:auth (call-at stub 0)) "RECOVERED01" "recovered")))))

    ;; ---- DECLARATIVE SPECS, IN BOTH SPELLINGS ----
    ;;
    ;; The option pipeline delivers string-keyed struct maps; a caller may
    ;; also hand a Clojure keyword-keyed map straight in. sekreto reads a
    ;; spec with KEYWORD keys, so both have to arrive as one.

    (chk "secrets-accepts-a-struct-map-provider-spec"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :secrets
                               (sekopts "providers"
                                        (vs/jt (vs/jm "kind" "memory" "name" "local"
                                                      "values" (vs/jm CREDKEY "MEMKEY01")))))]
             (client/direct sdk (vs/jm "path" "/thing"))
             (credential-is (:auth (call-at stub 0)) "MEMKEY01" "struct-map spec"))))

    ;; A KEYWORD-keyed spec does not pass option validation: the client is
    ;; refused as it is built, naming the option, so a misconfigured chain
    ;; never degrades into an unauthenticated send.
    (chk "secrets-a-keyword-keyed-spec-fails-closed-with-a-clear-message"
         (fn []
           (let [stub (counting-fetch)
                 thrown (try (live-sdk stub :secrets
                                       (sekopts "providers"
                                                (vs/jt {:kind "memory" :name "local"
                                                        :values {CREDKEY "KWKEY01"}})))
                             nil
                             (catch Throwable e e))
                 e (when (some? thrown) (core/ex->sdk thrown))]
             (t/is-eq (:code e) "options_invalid" (str "expected options_invalid, got " (pr-str thrown)))
             (t/is-true (str/includes? (str (:msg e)) "feature.secrets")
                        (str "the message names the option: " (pr-str (:msg e))))
             (t/is-eq (sent stub) 0
                      (str "nothing may reach the wire on a broken chain: " (wire stub))))))

    ;; ---- THE CACHE OPTION MEANS WHAT IT SAYS ----

    (chk "secrets-cache-true-asks-the-chain-once"
         (fn []
           (let [n (atom 0)
                 rotating (reify provider/Provider
                            (lookup [_ _] (str "ROT0" (swap! n inc)))
                            (describe [_] "rotating:test"))
                 stub (counting-fetch)
                 sdk (live-sdk stub :secrets (sekopts "providers" (vs/jt rotating)))]
             (client/direct sdk (vs/jm "path" "/thing"))
             (client/direct sdk (vs/jm "path" "/thing"))
             (t/is-eq (sent stub) 2 "two requests")
             (credential-is (:auth (call-at stub 0)) "ROT01" "first")
             (credential-is (:auth (call-at stub 1)) "ROT01" "cached"))))

    (chk "secrets-cache-false-asks-the-chain-every-request"
         (fn []
           (let [n (atom 0)
                 rotating (reify provider/Provider
                            (lookup [_ _] (str "ROT0" (swap! n inc)))
                            (describe [_] "rotating:test"))
                 stub (counting-fetch)
                 sdk (live-sdk stub :secrets (sekopts "cache" false
                                                      "providers" (vs/jt rotating)))]
             (client/direct sdk (vs/jm "path" "/thing"))
             (client/direct sdk (vs/jm "path" "/thing"))
             (t/is-eq (sent stub) 2 "two requests")
             (credential-is (:auth (call-at stub 0)) "ROT01" "first")
             (credential-is (:auth (call-at stub 1)) "ROT02" "asked again"))))

    ;; A MISS IS NOT A CACHEABLE ANSWER - sekreto's own rule, which this
    ;; feature used to override from the layer above. DEFAULT caching here,
    ;; which is the whole point: `cache: true` is about holding a HIT (the
    ;; test above pins that half), and keeping the settled resolution after
    ;; a miss meant the chain was never asked again for the life of the
    ;; client - a secret provisioned after startup was invisible forever.
    (chk "secrets-cache-true-re-asks-after-a-miss"
         (fn []
           (let [present (atom false)
                 n (atom 0)
                 late (reify provider/Provider
                        (lookup [_ _]
                          (swap! n inc)
                          (when @present "LATEKEY01"))
                        (describe [_] "late:test"))
                 stub (counting-fetch)
                 sdk (live-sdk stub :secrets (sekopts "providers" (vs/jt late)))]
             (client/direct sdk (vs/jm "path" "/thing"))
             (t/is-nil (:auth (call-at stub 0))
                       "the chain has nothing yet, so no credential should go out")
             (let [asked @n]
               (reset! present true)
               (client/direct sdk (vs/jm "path" "/thing"))
               (t/is-eq (< asked @n) true
                        "the MISS was cached: a secret that appears later can never be picked up")
               (credential-is (:auth (call-at stub 1)) "LATEKEY01" "late secret")))))

    ;; ---- auth switched off SUPPRESSES, chain or no chain ----

    (chk "secrets-auth-off-suppresses-the-credential"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :credential "OPTKEY01" :auth-off true
                               :secrets (sekopts "providers"
                                                 (vs/jt (fixed-provider CREDID "CHAINKEY01"))))]
             (client/direct sdk (vs/jm "path" "/thing"))
             (t/is-eq (sent stub) 1 "the request still goes out")
             (t/is-nil (:auth (call-at stub 0))
                       "nothing on the wire, even though the chain resolved")
             ;; The switch SURVIVES option validation.
             (t/is-eq (t/walk (t/at-home (client/options sdk)) "auth.active") false
                      "auth off survives validate"))))

    ;; ---- THE ACCESS-TOKEN EXCHANGE ----

    (let [tokenpath "auth/token"
          tokenurl (str BASE "/" tokenpath)
          xopts (fn [] (vs/jm "active" true "path" tokenpath "method" "POST"
                              "request" "refresh_token" "response" "access_token"
                              "statuses" (vs/jt 401) "retries" 1))
          xsecrets (fn [] (sekopts "name" "refresh_token"
                                   "providers" (vs/jt (fixed-provider "refresh_token" "REFRESH01"))
                                   "exchange" (xopts)))]

      (chk "secrets-exchange-buys-a-token-and-retries-a-spent-one"
           (fn []
             (let [issued (atom 0)
                   apicalls (atom 0)
                   stub (counting-fetch
                         (fn [_n url _fd]
                           (if (str/ends-with? url tokenpath)
                             [(response 200 (vs/jm "access_token"
                                                   (str "ACCESS0" (swap! issued inc)))) nil]
                             (if (= 1 (swap! apicalls inc))
                               [(response 401 (vs/jm "err" "expired")) nil]
                               [(response 200 (vs/jm "ok" true)) nil]))))
                   sdk (live-sdk stub :secrets (xsecrets))
                   res (client/direct sdk (vs/jm "path" "/thing"))]
               (t/is-eq (vs/getprop res "ok") true (str "direct failed: " (brief res)))
               (t/is-eq (sent stub) 4 (str "token, 401, token, retry: " (wire stub)))
               (t/is-eq @issued 2 "two tokens issued")

               ;; The token endpoint is base + '/' + exchange.path, and the
               ;; refresh credential is MARSHALLED into the body.
               (let [buy (call-at stub 0)]
                 (t/is-eq (:url buy) tokenurl "token endpoint URL")
                 (t/is-eq (:method buy) "POST" "token endpoint method")
                 (t/is-eq (:redirect buy) "manual" "the exchange must follow no redirect")
                 (t/is-eq (vs/getprop (core/json-parse (str (:body buy))) "refresh_token")
                          "REFRESH01" "marshalled refresh token"))

               (credential-is (:auth (call-at stub 1)) "ACCESS01" "attempt 1")
               (credential-is (:auth (call-at stub 3)) "ACCESS02" "the retry"))))

      (chk "secrets-exchange-a-token-bought-on-a-refusal-is-placed-as-prepare-auth-places-it"
           (fn []
             (let [issued (atom 0)
                   apicalls (atom 0)
                   stub (counting-fetch
                         (fn [_n url _fd]
                           (if (str/ends-with? url tokenpath)
                             [(response 200 (vs/jm "access_token"
                                                   (str "ACCESS0" (swap! issued inc)))) nil]
                             (if (= 1 (swap! apicalls inc))
                               [(response 401 (vs/jm "err" "expired")) nil]
                               [(response 200 (vs/jm "ok" true)) nil]))))
                   sdk (live-sdk stub :secret "PASS01" :secrets (xsecrets))]
               (client/direct sdk (vs/jm "path" "/thing"))
               (t/is-eq (sent stub) 4 (str "token, 401, token, retry: " (wire stub)))
               (credential-is (:auth (call-at stub 1)) "ACCESS01" "attempt 1, the secret kept" "PASS01")
               (credential-is (:auth (call-at stub 3)) "ACCESS02" "the retry, the secret kept" "PASS01"))))

      ;; Whichever scheme the client chose, the re-placed token is what
      ;; u-prepare-auth places with it as the credential.
      (chk "secrets-exchange-a-token-bought-on-a-refusal-is-re-placed-as-prepare-auth-places-it-for-the-same-options"
           (fn []
             (let [where (fn [sch] (let [w (when (vs/ismap sch) (vs/getpath sch "auth.in"))]
                                     (if (and (string? w) (not= "" w)) w "header")))
                   schemes (let [l (vs/getprop (config/shared-config) "schemes")]
                             (if (vs/islist l) (filterv vs/ismap (vec l)) []))
                   used (when (vs/ismap SCHEME) (vs/getprop SCHEME "name"))
                   auths (into [(vs/jm)]
                               (for [sch schemes
                                     :let [nm (vs/getprop sch "name")]
                                     :when (and (string? nm) (not= "" nm) (not= nm used)
                                                (contains? (set t/PLACING) (vs/getprop sch "kind"))
                                                (= (where sch) (where (first schemes))))]
                                 (vs/jm "scheme" nm)))]
               (doseq [auth auths]
                 (let [chosen (or (first (filter #(= (vs/getprop auth "scheme") (vs/getprop % "name")) schemes))
                                  SCHEME)
                       issued (atom 0)
                       apicalls (atom 0)
                       stub (counting-fetch
                             (fn [_n url _fd]
                               (if (str/ends-with? url tokenpath)
                                 [(response 200 (vs/jm "access_token"
                                                       (str "ACCESS0" (swap! issued inc)))) nil]
                                 (if (= 1 (swap! apicalls inc))
                                   [(response 401 (vs/jm "err" "expired")) nil]
                                   [(response 200 (vs/jm "ok" true)) nil]))))
                       _ (client/direct (live-sdk stub :auth (vs/clone auth) :secrets (xsecrets)
                                                  :extra (t/credential nil "PASS01" chosen))
                                        (vs/jm "path" "/thing"))
                       fetchdef (client/prepare (client/test-sdk nil (t/at-path
                                                                         (keyed-or (doto (t/credential "ACCESS02" "PASS01" chosen)
                                                                                     (.put "auth" (vs/clone auth))))))
                                                (vs/jm "path" "/"))]
                   (t/is-eq (:auth (call-at stub 3)) (placed (vs/getprop fetchdef "url") (vs/getprop fetchdef "headers"))
                            (str "auth " (vs/jsonify auth) ": the re-placed token differs from prepare-auth's"))))
               (println (str "secrets: re-placed " (count auths) " bought token(s) in the " CREDIN
                             " as prepareAuth places one")))))

      ;; The refresh grant renews a token past its expires_in before it is
      ;; sent, as the client grant does, and keeps one still in its life.
      (chk "secrets-exchange-a-token-past-its-expires-in-is-renewed-before-it-is-sent"
           (fn []
             (let [stub (grant-fetch :expires 3600)
                   sdk (live-sdk stub :secrets (xsecrets))]
               (client/direct sdk (vs/jm "path" "/one"))
               (client/direct sdk (vs/jm "path" "/two"))
               (t/is-eq (count (token-calls stub)) 1 "a token still in its life was rebought"))
             (let [stub (grant-fetch :expires 1)
                   sdk (live-sdk stub :secrets (xsecrets))
                   _ (client/direct sdk (vs/jm "path" "/one"))
                   before (count (token-calls stub))
                   _ (Thread/sleep 1100)
                   _ (client/direct sdk (vs/jm "path" "/two"))
                   renewed (- (count (token-calls stub)) before)]
               (t/is-true (< 0 renewed) "an expired token went out instead of a new one")
               (doseq [c (token-calls stub)]
                 (t/is-eq (vs/getprop (core/json-parse (str (:body c))) "refresh_token")
                          "REFRESH01" "the renewal is bought with the refresh token"))
               (t/is-eq (count (api-calls stub)) 2 "the renewal waited for a refusal")
               (credential-is (:auth (second (api-calls stub)))
                              (str "ACCESS0" (count (token-calls stub))) "the renewed token")
               (println (str "secrets: refresh grant renewed " renewed " token(s) on expiry")))))

      ;; exchange.url is the token endpoint and path is not read, and a client
      ;; cannot be built with a url that is not absolute http(s).
      (chk "secrets-exchange-url-is-the-token-endpoint-and-one-not-absolute-http-is-refused"
           (fn []
             (let [url "https://auth.example.com/auth/token"
                   stub (grant-fetch)
                   sdk (live-sdk stub :secrets (doto (xsecrets)
                                                 (vs/setprop "exchange"
                                                             (doto (xopts)
                                                               (vs/setprop "url" url)
                                                               (vs/setprop "path" "not/here")))))
                   _ (client/direct sdk (vs/jm "path" "/thing"))
                   bad ["auth/token" "/auth/token" "ftp://auth.example.com/token" "https://"
                        "auth.example.com/token" "http://?x"]]
               (t/is-eq (mapv #(str (:url %)) (token-calls stub)) [url]
                        (str "the purchase did not go to exchange.url: " (wire stub)))
               (t/is-eq (count (api-calls stub)) 1 (str "one API call: " (wire stub)))
               (t/is-true (str/starts-with? (str (:url (first (api-calls stub)))) (str BASE "/"))
                          (str "the API left the base: " (wire stub)))
               (credential-is (:auth (first (api-calls stub))) "ACCESS01" "the token bought there")
               (doseq [b bad]
                 (let [message (try (live-sdk (grant-fetch) :secrets
                                              (doto (xsecrets)
                                                (vs/setprop "exchange" (doto (xopts) (vs/setprop "url" b)))))
                                    ""
                                    (catch Exception e (str (.getMessage e))))]
                   (t/is-true (and (str/includes? message "feature.secrets")
                                   (str/includes? message (str "url:" b)))
                              (str "exchange.url " b " was not refused at construction: " message))))
               (println (str "secrets: exchange.url bought " (count (token-calls stub))
                             " token(s) at its endpoint, and construction refused " (count bad) " url(s)")))))

      (chk "secrets-exchange-with-auth-off-never-buys-or-retries"
           (fn []
             (let [stub (counting-fetch
                         (fn [_n url _fd]
                           (if (str/ends-with? url tokenpath)
                             [(response 200 (vs/jm "access_token" "ACCESS01")) nil]
                             [(response 401 (vs/jm "err" "expired")) nil])))
                   sdk (live-sdk stub :auth-off true :secrets (xsecrets))]
               (client/direct sdk (vs/jm "path" "/thing"))
               ;; NOTHING IS BOUGHT, and the API request goes out ONCE.
               ;;
               ;; This used to read "token + one API call only": the token
               ;; WAS bought at resolution, because resolve! ran before
               ;; with-refresh's suppression check. A purchase is a
               ;; credential-bearing call - the refresh token travels to the
               ;; token endpoint in the request body - so auth switched off was
               ;; only ever half-held, and stopping the retry could not
               ;; unsend it. The suppression is now honoured before the
               ;; first purchase.
               (t/is-eq (sent stub) 1 (str "one API call, no purchase: " (wire stub)))
               (t/is-nil (:auth (call-at stub 0)) "no credential header"))))

      ;; Real listeners and core's own raw HTTP: a stub follows nothing.
      (chk "secrets-exchange-a-redirect-is-a-failure-and-nothing-follows-it"
           (fn []
             (with-origins
               (fn [{:keys [elsewhere seen base away] :as o}]
                 (let [results
                       (doall
                        (for [[status location] [[307 away] [308 away] [302 away] [307 "/api/moved/token"]]]
                          (let [res (redirect-direct o status location nil)
                                err (vs/getprop res "err")
                                message (if (some? err) (str (core/err-msg err)) (brief res))
                                followed (concat (vec elsewhere)
                                                 (remove #(= "/api/auth/token" (:path %)) (vec seen)))]
                            {:label (str status " to " location)
                             :refused (str/includes? message (str "token exchange failed: " status
                                                                  " from " base "/auth/token"))
                             :message message
                             :followed (vec followed)})))
                       refused (count (filter :refused results))
                       followed (reduce + (map (comp count :followed) results))]
                   (println (str "secrets: exchange refused " refused " redirect(s), " followed " followed"))
                   (doseq [r results]
                     (t/is-eq (:followed r) [] (str (:label r) ": followed"))
                     (t/is-true (:refused r) (str (:label r) ": not a failed exchange: " (:message r))))
                   (t/is-eq refused 4 "refused"))))))

      (chk "secrets-exchange-with-the-option-a-redirect-on-its-own-origin-is-followed-and-no-other"
           (fn []
             (with-origins
               (fn [{:keys [elsewhere seen base away origin] :as o}]
                 (let [moved (fn [path] {:method "POST" :path path
                                         :body "{\"refresh_token\":\"REFRESH01\"}"})
                       ;; Each case: the status, the Location, and the target the exchange
                       ;; is asked again at, or nil where the redirect is refused.
                       results
                       (doall
                        (for [[status location path] [[307 "/api/moved/token" "/api/moved/token"]
                                                      [308 (str origin "/api/moved/token") "/api/moved/token"]
                                                      ;; A Location of a query alone keeps the path that answered.
                                                      [307 "?step=2" "/api/auth/token?step=2"]
                                                      [307 away nil]
                                                      [302 "/api/moved/token" nil]
                                                      [307 "/api/auth/token" nil]]]
                          (let [res (redirect-direct o status location {"redirect" "same-origin"})
                                err (vs/getprop res "err")
                                message (if (some? err) (str (core/err-msg err)) (brief res))
                                mine (remove #(= "/api/auth/token" (:path %)) (vec seen))
                                verdict (cond
                                          (and path (= true (vs/getprop res "ok"))
                                               (= 2 (count mine)) (= (moved path) (first mine)))
                                          :followed
                                          (and (nil? path) (empty? mine)
                                               (str/includes? message (str "token exchange failed: " status
                                                                           " from " base "/auth/token")))
                                          :refused
                                          :else (str status " to " location ": " message " " (vec mine)))]
                            {:verdict verdict
                             :location location
                             :exchanged (count (filter #(= "/api/auth/token" (:path %)) (vec seen)))
                             :elsewhere (count elsewhere)})))
                       followed (count (filter #(= :followed (:verdict %)) results))
                       refused (count (filter #(= :refused (:verdict %)) results))
                       elsewhere (reduce + (map :elsewhere results))
                       looped (:exchanged (first (filter #(= "/api/auth/token" (:location %)) results)))]
                   (println (str "secrets: exchange opt-in followed " followed
                                 " redirect(s) on its own origin, refused " refused ", "
                                 elsewhere " elsewhere"))
                   (t/is-eq elsewhere 0 "the exchange reached another origin")
                   (t/is-eq (vec (remove keyword? (map :verdict results))) [] "wrong")
                   (t/is-eq followed 3 "followed")
                   (t/is-eq refused 3 "refused")
                   ;; A redirect to itself stops at the hop limit.
                   (t/is-eq looped 6 "the loop's exchange count"))))))

      (chk "secrets-exchange-with-no-refresh-token-fails-closed"
           (fn []
             (let [stub (counting-fetch)
                   sdk (live-sdk stub :secrets (sekopts "name" "refresh_token"
                                                        "providers" (vs/jt (miss-provider))
                                                        "exchange" (xopts)))
                   res (client/direct sdk (vs/jm "path" "/thing"))]
               (t/is-eq (vs/getprop res "ok") false (str "expected a failure, got " (brief res)))
               (t/is-eq (sent stub) 0
                        (str "nothing may reach the wire without a credential: " (wire stub)))
               (t/is-true (str/includes? (core/err-msg (vs/getprop res "err")) "no refresh token")
                          "the missing-refresh-token message")))))

    (client-grant rec)
    (own-header rec)
    (refusal-reads-bare rec)))


;; An SDK whose clients sign, and that declares no scheme to pin, places no key.
(defn- run-checks [rec]
  (if (nil? (t/keyed))
    (println (str "SKIP secrets: " t/UNKEYED))
    (placement-checks rec))
  (signing-alone rec))


;; Off by the config where it declares no auth, else by the auth.active option:
;; either way the feature places no credential, buys no token and retries
;; nothing.
(defn- auth-off [rec declared]
  (t/run-check
   rec "secrets-auth-off-places-no-credential-and-buys-no-token"
   (fn []
     (let [secrets ["OFFKEY01" "OFFKEY02" "OFFREFRESH01" "ACCESS01"]
           carries (fn [c] (or (some? (:auth c))
                               (boolean (some (fn [s] (or (str/includes? (str (:url c)) s)
                                                          (str/includes? (str (:values c)) s)))
                                              secrets))))
           tokenpath "auth/token"
           token? (fn [c] (str/ends-with? (str (:url c)) tokenpath))
           scenarios [["a key the chain resolves" nil
                       (sekopts "providers" (vs/jt (fixed-provider CREDID "OFFKEY01"))) 200]
                      ["an explicit credential" "OFFKEY02" (sekopts) 200]
                      ["a refusal" nil
                       (sekopts "name" "refresh_token"
                                "providers" (vs/jt (fixed-provider "refresh_token" "OFFREFRESH01"))
                                "exchange" (vs/jm "active" true)) 401]]
           totals (atom {:sent [] :bought 0})]
       (doseq [[what given secrets-opts status] scenarios]
         (let [stub (counting-fetch
                     (fn [_n url _fd]
                       (if (str/ends-with? url tokenpath)
                         [(response 200 (vs/jm "access_token" "ACCESS01")) nil]
                         [(response status (vs/jm "ok" (< status 400))) nil])))
               sdk (live-sdk stub :credential given :auth-off declared :secrets secrets-opts)]
           (client/direct sdk (vs/jm "path" "/thing"))
           (let [calls (deref (:calls stub))
                 api (remove token? calls)
                 bought (count (filter token? calls))]
             (t/is-eq (count api) 1 (str what ": one request, not retried"))
             (t/is-eq bought 0 (str what ": no token bought"))
             (t/is-true (not-any? carries api) (str what ": no credential sent: " (wire stub)))
             (t/is-eq (secrets/credential (secrets/of sdk)) "" (str what ": nothing resolved"))
             (swap! totals (fn [t] (-> t (update :sent into api) (update :bought + bought)))))))
       (println (str "secrets: auth off by " (if declared "option" "config") ": "
                     (count (:sent @totals)) " request(s), "
                     (count (filter carries (:sent @totals))) " credential(s), "
                     (:bought @totals) " token(s)"))))))


;; Read from the config, never from a probe: an SDK whose config declares no
;; auth places no credential, and these tests assert on the one it places.
(defn run [rec]
  (if (vs/ismap (vs/getprop (t/at-home (vs/getprop (config/shared-config) "options")) "auth"))
    (do (run-checks rec)
        (auth-off rec true))
    (do (println "SKIP secrets: this SDK's config declares no auth, so it places no credential")
        (auth-off rec false)
        :skipped)))
