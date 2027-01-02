;; ProjectName SDK secrets feature behaviour tests.
;;
;; The contract under test: the credential OPTION keeps its exact old meaning
;; and always wins, because the feature places it FIRST in the provider
;; chain (a store named `options`) - explicit-beats-lookup falls out of
;; sekreto's first-hit rule rather than from special-case logic.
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

;; Whose credential a provider gives, as an application binds it for a call.
(def ^:private ^:dynamic *holder* nil)

;; Where the API's scheme signs, each client is pinned to one placing a key.
(defn- keyed-or [opts] (or (t/keyed opts) opts))

;; The scheme these clients use, the option it reads its credential from, and
;; the name a memory store holds it under.
(def ^:private SCHEME (when (some? (t/keyed)) (t/scheme-of (keyed-or (vs/jm)))))
(def ^:private CREDID (or (first (t/slot-ids SCHEME)) "apikey"))
(def ^:private CREDKEY (core/upper (str/replace CREDID #"[^A-Za-z0-9]" "_")))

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

(def ^:private OWNED (t/scheme-at CREDIN CREDNAME))

;; The credential a request carries where the scheme places it, or nil.
(defn- placed [url headers] (t/found-at url headers OWNED))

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

;; A request's headers as spelled, a map.
(defn- spelled [fetchdef]
  (let [headers (vs/getprop fetchdef "headers")]
    (into {} (map (fn [k] [(str k) (vs/getprop headers k)])) (if (vs/ismap headers) (vs/keysof headers) []))))

;; The values a request carries under a header name, however it is spelled.
(defn- values-of [call name]
  (vec (for [[k v] (:headers call) :when (= (core/lower k) (core/lower name))] (str v))))

;; What a request carried under a scheme, where that scheme places it.
(defn- carried [call scheme] (t/found-at (:url call) (:headers call) scheme))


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
                                   :headers (spelled fetchdef)
                                   :method (vs/getprop fetchdef "method")
                                   :body (vs/getprop fetchdef "body")
                                   :redirect (vs/getprop fetchdef "redirect")
                                   :ctype (when (vs/ismap headers) (vs/getprop headers "content-type"))
                                   :authz (when (vs/ismap headers) (vs/getprop headers "authorization"))})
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


;; Makes a call on a thread of its own, or on a worker of a pool, as a parallel
;; stream does. A lookup of the chain leaves only the second.
(defn- calling ^Thread [pooled ^Runnable call]
  (if-not pooled
    (doto (Thread. call) (.start))
    (let [pool (java.util.concurrent.ForkJoinPool. 1)
          worker (promise)]
      (.execute pool ^Runnable (fn []
                                 (deliver worker (Thread/currentThread))
                                 (try (.run call) (finally (.shutdown pool)))))
      @worker)))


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


;; An operation that declares the scheme's name as an argument, which its match
;; gives or not, through the steps it takes to its response.
(defn- operate
  ([sdk scheme] (operate sdk scheme (vs/jm)))
  ([sdk scheme match]
   (let [utility (client/get-utility sdk)
         where (t/where-of scheme)
         own (t/sent-as scheme)
         args (vs/jm "params" (vs/jt) where (vs/jt (vs/jm "name" own "orig" own "kind" where)))
         point (vs/jm "parts" (vs/jt "thing") "args" args "params" (vs/jt)
                      "alias" (vs/jm) "transform" (vs/jm))
         ctx ((get (deref utility) :make-context) (vs/jm "opname" "load" "point" point "reqmatch" match)
                                                  (client/get-root-ctx sdk))]
     (doseq [step [:make-spec :make-request]]
       (let [[_ err] ((get (deref utility) step) ctx)]
         (when (some? err) (throw (ex-info (str (name step) ": " (core/err-msg err)) {}))))))))


;; A value that went out as a credential is one the cleaned copies mask.
(defn- registered? [sdk value]
  (not (str/includes? (str (core/u-clean (client/get-root-ctx sdk) value)) value)))


;; The feature switched off, whatever the project's model says.
(def ^:private OFF (vs/jm "active" false))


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
  ;; Pinned, since a scheme holding `refresh` is exchanged where its definition says.
  (let [exchange (vs/jm "active" true "url" (str (:base o) "/auth/token"))]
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

;; The token endpoint, at `path` or else auth/token, answers ACCESS0<k> to the
;; k-th refresh, stating `expires` when set and answering 500 from refresh
;; `fail`; the API answers `api` of its call number.
(defn- grant-fetch [& {:keys [expires fail api path] :or {api (constantly 200)}}]
  (let [issued (atom 0)
        apicalls (atom 0)
        tail (str "/" (if (seq path) path "auth/token"))]
    (assoc
     (counting-fetch
      (fn [_n url _fd]
        (if (str/ends-with? url tail)
          (let [k (swap! issued inc)
                answer (vs/jm "access_token" (str "ACCESS0" k))]
            (when expires (vs/setprop answer "expires_in" expires))
            (if (and fail (>= k fail))
              [(response 500 (vs/jm)) nil]
              [(response 200 answer) nil]))
          (let [status (api (swap! apicalls inc))]
            [(response status (vs/jm "ok" (< status 400))) nil]))))
     :tail tail)))

(defn- token-tail [stub] (or (:tail stub) "/auth/token"))

(defn- token-calls [stub]
  (filterv #(str/ends-with? (str (:url %)) (token-tail stub)) (deref (:calls stub))))

(defn- api-calls [stub]
  (filterv #(not (str/ends-with? (str (:url %)) (token-tail stub))) (deref (:calls stub))))

;; Every refresh was the grant: this form body, and the client's own Basic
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
           refreshed (atom 0)]

       (let [stub (grant-fetch)
             res (client/direct (grant-sdk stub {} (vs/jm "client" (vs/jm "scope" "payments:read accounts"))) probe)]
         (t/is-eq (vs/getprop res "ok") true (brief res))
         (t/is-eq (count (token-calls stub)) 1 "one refresh")
         (swap! refreshed + (granted stub (str GRANTFORM "&scope=payments%3Aread+accounts") CLIENTPAIR
                                  "with a scope"))
         (credential-is (:auth (first (api-calls stub))) "ACCESS01" "the refreshed token"))

       (let [stub (grant-fetch :expires 3600)
             sdk (grant-sdk stub {})]
         (client/direct sdk probe)
         (client/direct sdk (vs/jm "path" "/next"))
         (t/is-eq (count (token-calls stub)) 1 "a token still in its life is not refreshed")
         (swap! refreshed + (granted stub GRANTFORM CLIENTPAIR "without a scope"))
         (credential-is (:auth (second (api-calls stub))) "ACCESS01" "the token serves the next request"))

       ;; The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
       (let [pair #(vs/jm "id" "EXPLICITID01" "secret" "EXPLICITSECRET01")
             met (t/set-of (vs/jm "client" (pair) "base" BASE))
             listed (when (vs/ismap met) (vs/getprop met "scheme"))
             exchange (some #(when (vs/ismap %) (vs/getprop % "exchange")) (when (vs/islist listed) listed))
             url (when (vs/ismap exchange) (vs/getprop exchange "url"))
             scope (when (vs/ismap exchange) (vs/getprop exchange "scope"))
             stub (grant-fetch :path (when (string? url)
                                       (str/replace (str (.getPath (java.net.URI. ^String url))) #"^/+" "")))
             sdk (grant-sdk stub {} (vs/jm "client" (pair)))
             res (client/direct sdk probe)]
         (t/is-eq (vs/getprop res "ok") true (brief res))
         (t/is-eq (count (token-calls stub)) 1 "explicit options: one refresh")
         (when (some? url)
           (t/is-eq (:url (first (token-calls stub))) url "explicit options: the declared exchange"))
         (swap! refreshed + (granted stub (str GRANTFORM (when (some? scope)
                                                         (str "&scope=" (java.net.URLEncoder/encode (str scope) "UTF-8"))))
                                  "EXPLICITID01:EXPLICITSECRET01" "explicit options"))
         (t/is-eq (sekreto/getfrom (secrets/sek (secrets/of sdk)) "options" "client.id") "EXPLICITID01"
                  "the explicit id seats in the options store"))

       (let [stub (grant-fetch :api (fn [n] (if (= 1 n) 401 200)))
             res (client/direct (grant-sdk stub {}) probe)
             refusal (dec (count (token-calls stub)))]
         (t/is-eq (vs/getprop res "ok") true (brief res))
         (t/is-eq (count (token-calls stub)) 2 "a refusal refreshes the token")
         (t/is-eq (count (api-calls stub)) 2 "the request is retried")
         (credential-is (:auth (second (api-calls stub))) "ACCESS02" "the retry")
         (swap! refreshed + (granted stub GRANTFORM CLIENTPAIR "on a refusal"))

         (let [stub (grant-fetch :expires 1)
               sdk (grant-sdk stub {})]
           (client/direct sdk probe)
           (Thread/sleep 1100)
           (client/direct sdk probe)
           (t/is-eq (count (token-calls stub)) 2 "an expired token is renewed before it is sent")
           (t/is-eq (count (api-calls stub)) 2 "the renewal waits for no refusal")
           (credential-is (:auth (second (api-calls stub))) "ACCESS02" "the renewed token")
           (swap! refreshed + (granted stub GRANTFORM CLIENTPAIR "on expiry"))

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
             ;; guarded. Nothing listens on port 9, so a refresh the guard
             ;; let through fails there.
             (let [out (if (= "TRUE" (System/getenv "VOXGIG_GETONLY_GUARD"))
                         (grant-getonly-probe)
                         (grant-getonly-child))
                   getonly (if (str/includes? out "[GET-ONLY GUARD] blocked POST /api/auth/token") 1 0)]
               (t/is-eq getonly 1 out)

               ;; Refreshed, refused, and the second refresh fails: the refusal
               ;; is the answer. Then the first refresh fails.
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
                 (t/is-eq (count (token-calls stub)) 2 "refreshed, then the second refresh failed")
                 (t/is-eq (vs/getprop failed "ok") false "the refusal is the answer")
                 (t/is-true (str/includes? (brief broken) "token exchange failed: 500") (brief broken))
                 (t/is-eq leaks 0 (str "a client credential was carried out: " (pr-str surfaces)))
                 (println (str "secrets: client credentials grant refreshed " @refreshed " token(s), renewed "
                               refusal " on a refusal and " expiry " on expiry, refused " getonly
                               " under GET-only, " leaks " leak(s)")))))))))))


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
                                   (if (str/ends-with? url "/auth/token")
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
         (t/is-eq (count (token-calls stub)) 2 "the first refresh and one on the refusal")
         (t/is-eq (count (api-calls stub)) 2 "retried once")
         (credential-is (:auth (second (api-calls stub))) "ACCESS02" "the retry")
         (counted 1))
       (let [stub (refused (sekopts "providers" (vs/jt (miss-provider))))]
         (t/is-true (nil? (:auth (first (api-calls stub)))) "nothing resolved, yet a credential went out")
         (counted 2))
       (let [[a b c] @seen]
         (println (str "secrets: 401 bare with a resolved credential: " a
                       ", after a refresh: " b ", with none: " c)))))))


;; What the caller set under the scheme's name: one that a call passes is kept,
;; and one of the client's options gives way to a credential the client holds.
(defn- caller-credential-checks [rec]
  (let [ways (t/ways OWNED "OWN01")
        states ["option" "empty" "key" "token"]
        ;; A client: the key as its option with the feature off, or the feature
        ;; on with a chain that resolves nothing, the key, or a refresh token
        ;; that gets one.
        client-in (fn [stub state & more]
                    (apply live-sdk stub
                           (concat
                            (case state
                              "option" [:credential "HELDKEY01" :secret "PASS01"]
                              "empty" [:secrets (sekopts "providers" (vs/jt))]
                              "key" [:secrets (sekopts "providers" (vs/jt (fixed-provider CREDID "HELDKEY01")))]
                              "token" [:secrets (sekopts "name" "refresh_token"
                                                         "providers" (vs/jt (fixed-provider "refresh_token" "REFRESH01"))
                                                         "exchange" (vs/jm "active" true))])
                            more)))]

    (t/run-check
     rec "secrets-what-a-call-passes-itself-goes-out-as-passed-and-its-refusal-refreshes-nothing"
     (fn []
       (let [kept (atom 0)
             ;; A query argument is not the call's own.
             argued (not= "query" CREDIN)
             own (if argued 3 2)]
         (doseq [state states [at value :as way] ways]
           (let [stub (grant-fetch :api (constantly 401))
                 sdk (client-in stub state)]
             (doseq [[k part] (if (= "query" CREDIN)
                                [["query" (vs/jm CREDNAME "OWN01")] ["path" (str "/thing?" CREDNAME "=OWN01")]]
                                [["ctrl" (vs/jm at value)] [at value]])]
               (client/direct sdk (vs/jm "path" "/thing" k part)))
             (when argued (operate sdk OWNED (vs/jm CREDNAME "OWN01")))
             (t/is-eq (count (token-calls stub)) 0 (str state ": a token was refreshed"))
             (t/is-eq (count (api-calls stub)) own (str state ": a refusal was retried"))
             (doseq [call (api-calls stub)]
               (t/is-eq (carried call OWNED) "OWN01"
                        (str state ": " (t/shown-way way) ": " (:url call) " " (pr-str (:headers call))))
               (swap! kept inc))))
         (println (str "secrets: the call's own " CREDIN " kept on " @kept " of "
                       (* own (count states) (count ways)) " request(s)")))))

    (t/run-check
     rec "secrets-what-the-client-sets-gives-way-to-a-credential-the-client-holds-and-to-nothing-else"
     (fn []
       (let [tally (atom {:sent 0 :replaced 0})
             ;; A query argument does as the client's own parameter.
             cases (cond-> (mapv (fn [way] [way (vs/jm)]) ways)
                     (= "query" CREDIN) (conj [nil (vs/jm CREDNAME "OWN01")]))]
         (doseq [on [true false] state states [way match] cases]
           (let [stub (grant-fetch :api (constantly 401))
                 sdk (client-in stub state :auth-off (not on) :extra (apply vs/jm way))
                 which (str "auth " (if on "on" "off") ", " state ": " (when way (t/shown-way way)))
                 refreshed (and on (= "token" state))
                 held (and on (not= "empty" state))]
             (operate sdk OWNED match)
             (t/is-eq (count (token-calls stub)) (if refreshed 2 0) which)
             (t/is-eq (count (api-calls stub)) (if refreshed 2 1) which)
             (when-not way (t/is-eq (registered? sdk "OWN01") (not held) (str which "registered")))
             (doseq [[i call] (map-indexed vector (api-calls stub))
                     :let [seen (str which ": " (:url call) " " (pr-str (:headers call)))]]
               (if held
                 (credential-is (carried call OWNED) (if refreshed (str "ACCESS0" (inc i)) "HELDKEY01") seen
                                (if (= "option" state) "PASS01" ""))
                 (t/is-eq (carried call OWNED) "OWN01" seen))
               (swap! tally update (if held :replaced :sent) inc))))
         (println (str "secrets: the client's " CREDIN " sent on " (:sent @tally) " request(s), replaced on "
                       (:replaced @tally))))))))


;; ---------------------------------------------------------------------------

(defn- placement-checks [rec]
  (letfn [(chk [name thunk] (t/run-check rec name thunk))]

    ;; ---- INACTIVE COSTS NOTHING ----

    (chk "secrets-inactive-credential-unchanged"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :credential "OPTKEY01" :secret "PASS01" :secrets OFF)
                 res (client/direct sdk (vs/jm "path" "/thing"))]
             (t/is-true (= true (vs/getprop res "ok")) (str "direct failed: " (brief res)))
             (t/is-eq (sent stub) 1 "one request")
             (credential-is (:auth (call-at stub 0)) "OPTKEY01" "inactive" "PASS01")
             ;; No feature, no instance.
             (t/is-nil (feature-of sdk "secrets") "no secrets feature installed"))))

    (chk "secrets-inactive-no-credential-no-header"
         (fn []
           (let [stub (counting-fetch)
                 sdk (live-sdk stub :auth-off true :secrets OFF)]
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
             (t/is-deep (vec @asked) (t/slot-ids SCHEME) "asked for each of the scheme's records by its id"))))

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

    ;; A lookup its call's limit interrupts is no answer to the request that
    ;; waits for it, which asks the chain itself.
    (chk "secrets-an-interrupted-lookup-is-asked-again"
         (fn []
           (doseq [pooled [false true]]
             (let [where (str ", on a worker of a pool: " pooled)
                   entered (java.util.concurrent.CountDownLatch. 1)
                   asked (atom 0)
                   slow (reify provider/Provider
                          (lookup [_ n]
                            (when (= n CREDID)
                              (when (= 1 (swap! asked inc))
                                (.countDown entered)
                                (try (Thread/sleep 10000)
                                     (catch InterruptedException _
                                       (.interrupt (Thread/currentThread))
                                       (throw (sekreto/sekretoerror "the lookup was interrupted")))))
                              "WAITKEY01"))
                          (describe [_] "slow:test"))
                   stub (counting-fetch)
                   sdk (live-sdk stub :secrets (sekopts "providers" (vs/jt slow)))
                   answers (atom {})
                   asking (fn [at] (calling pooled #(swap! answers assoc at (client/direct sdk (vs/jm "path" at)))))
                   stopped (asking "/stopped")
                   _ (.await entered)
                   waiting (asking "/thing")]
               (while (= Thread$State/RUNNABLE (.getState ^Thread waiting)) (Thread/sleep 1))
               (.interrupt ^Thread stopped)
               (doseq [^Thread thread [stopped waiting]] (.join thread))
               (t/is-eq (vs/getprop (get @answers "/stopped") "ok") false (str "the interrupted request fails" where))
               (t/is-eq (vs/getprop (get @answers "/thing") "ok") true
                        (str "the request that waited" where ": " (brief (get @answers "/thing"))))
               (credential-is (:auth (call-at stub 0)) "WAITKEY01" (str "the request that waited" where))
               (t/is-eq @asked 2 (str "lookups" where))))))

    ;; A provider finds the bindings of the call, and its class loader, on
    ;; whatever thread it is asked.
    (chk "secrets-a-provider-finds-the-bindings-of-its-call"
         (fn []
           (doseq [pooled [false true]]
             (let [loader (clojure.lang.DynamicClassLoader.)
                   found (atom nil)
                   bound (reify provider/Provider
                           (lookup [_ n]
                             (when (= n CREDID)
                               (reset! found (.getContextClassLoader (Thread/currentThread)))
                               (str "KEY-" *holder*)))
                           (describe [_] "bound:test"))
                   stub (counting-fetch)
                   sdk (live-sdk stub :secrets (sekopts "providers" (vs/jt bound)))]
               (.join (calling pooled
                               #(do (.setContextClassLoader (Thread/currentThread) loader)
                                    (binding [*holder* "BOUND01"] (client/direct sdk (vs/jm "path" "/thing"))))))
               (credential-is (:auth (call-at stub 0)) "KEY-BOUND01" "the request")
               (t/is-eq (identical? loader @found) true
                        (str "the class loader of the call, on a worker of a pool: " pooled))))))

    ;; A program may hold a lock while it calls that its provider takes, or its
    ;; own fetch during a refresh: both run on the call's thread.
    (chk "secrets-a-lookup-and-a-refresh-may-take-a-lock-of-their-call"
         (fn []
           (let [^java.util.concurrent.locks.ReentrantLock held (java.util.concurrent.locks.ReentrantLock.)
                 took (atom #{})
                 take-it (fn [who]
                           (when (.tryLock held 5 java.util.concurrent.TimeUnit/SECONDS)
                             (swap! took conj who)
                             (.unlock held)))
                 locking-chain (reify provider/Provider
                                 (lookup [_ n] (take-it :lookup) (when (= n "refresh_token") "REFRESH01"))
                                 (describe [_] "locking:test"))
                 stub (grant-fetch)
                 fetch (fn [url fetchdef]
                         (take-it (if (str/includes? url "/auth/token") :refresh :request))
                         ((:fetch stub) url fetchdef))
                 sdk (live-sdk (assoc stub :fetch fetch)
                               :secrets (sekopts "name" "refresh_token"
                                                 "providers" (vs/jt locking-chain)
                                                 "exchange" (vs/jm "active" true)))]
             (.join (calling false
                             #(do (.lock held)
                                  (try (client/direct sdk (vs/jm "path" "/thing"))
                                       (finally (.unlock held))))))
             (t/is-eq @took #{:lookup :refresh :request} "what got the lock that its call holds")
             (credential-is (:auth (first (api-calls stub))) "ACCESS01" "the request"))))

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
                            (lookup [_ nm] (when (= nm CREDID) (str "ROT0" (swap! n inc))))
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
                            (lookup [_ nm] (when (= nm CREDID) (str "ROT0" (swap! n inc))))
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
                        (lookup [_ nm]
                          (when (= nm CREDID)
                            (swap! n inc)
                            (when @present "LATEKEY01")))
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

      (chk "secrets-exchange-refreshes-a-token-and-retries-a-spent-one"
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
               (let [refresh (call-at stub 0)]
                 (t/is-eq (:url refresh) tokenurl "token endpoint URL")
                 (t/is-eq (:method refresh) "POST" "token endpoint method")
                 (t/is-eq (:redirect refresh) "manual" "the exchange must follow no redirect")
                 (t/is-eq (vs/getprop (core/json-parse (str (:body refresh))) "refresh_token")
                          "REFRESH01" "marshalled refresh token"))

               (credential-is (:auth (call-at stub 1)) "ACCESS01" "attempt 1")
               (credential-is (:auth (call-at stub 3)) "ACCESS02" "the retry"))))

      ;; A body that is read once goes out again only from a fresh copy; the
      ;; calls after it carry the renewed token either way.
      (chk "secrets-exchange-a-refused-stream-goes-out-again-from-a-fresh-copy-or-not-at-all"
           (fn []
             (let [stream (fn [] (java.io.ByteArrayInputStream. (.getBytes "FILE" "UTF-8")))
                   ;; A PUT with the keys given, refused once.
                   sent-again
                   (fn [given]
                     (let [stub (grant-fetch :api (fn [n] (if (= 1 n) 401 200)))
                           bodies (atom [])
                           fetch (fn [url ^java.util.Map fetchdef]
                                   (when-not (str/ends-with? url tokenpath)
                                     (let [body (if (.containsKey fetchdef "body") (.get fetchdef "body") "none")]
                                       (swap! bodies conj (if (instance? java.io.InputStream body) (slurp body) body))))
                                   ((:fetch stub) url fetchdef))
                           sdk (live-sdk (assoc stub :fetch fetch) :secrets (xsecrets))
                           ctx (core/make-context (vs/jm "opname" "direct") (core/client-root-ctx sdk))
                           fetchdef (doto ^java.util.Map (client/prepare sdk (vs/jm "path" "/thing"))
                                      (.remove "body")
                                      (.put "method" "PUT")
                                      (.putAll given))
                           [res err] ((core/uget ctx :fetcher) ctx (.get fetchdef "url") fetchdef)]
                       {:sdk sdk :stub stub :err err
                        :came [(if (some? err) (core/err-code err) (vs/getprop res "status"))
                               @bodies (count (token-calls stub))]}))
                   whole (sent-again {"body" (stream) "duplex" "half" "reopen" stream})
                   once (sent-again {"body" (stream) "duplex" "half"})]
               (t/is-eq (:came whole) [200 ["FILE" "FILE"] 2] "a stream with a fresh copy")
               (credential-is (:auth (second (api-calls (:stub whole)))) "ACCESS02" "the second request")

               (t/is-eq (:came once) ["binary_source_spent" ["FILE"] 2] "a stream without one")
               (t/is-true (str/includes? (str (core/err-msg (:err once))) "(status 401)") "the cause")
               (client/direct (:sdk once) (vs/jm "path" "/thing"))
               (t/is-eq (count (token-calls (:stub once))) 2 "the next call refreshes no token")
               (credential-is (:auth (second (api-calls (:stub once)))) "ACCESS02" "the next call")

               (t/is-eq (pop (:came (sent-again {}))) [200 ["none" "none"]] "no body"))))

      (chk "secrets-exchange-a-token-refreshed-on-a-refusal-is-placed-as-prepare-auth-places-it"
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
      (chk "secrets-exchange-a-token-refreshed-on-a-refusal-is-re-placed-as-prepare-auth-places-it-for-the-same-options"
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
               (println (str "secrets: re-placed " (count auths) " refreshed token(s) in the " CREDIN
                             " as prepareAuth places one")))))

      ;; The refresh grant renews a token past its expires_in before it is
      ;; sent, as the client grant does, and keeps one still in its life.
      (chk "secrets-exchange-a-token-past-its-expires-in-is-renewed-before-it-is-sent"
           (fn []
             (let [stub (grant-fetch :expires 3600)
                   sdk (live-sdk stub :secrets (xsecrets))]
               (client/direct sdk (vs/jm "path" "/one"))
               (client/direct sdk (vs/jm "path" "/two"))
               (t/is-eq (count (token-calls stub)) 1 "a token still in its life was refreshed"))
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
                          "REFRESH01" "the renewal sends the refresh token"))
               (t/is-eq (count (api-calls stub)) 2 "the renewal waited for a refusal")
               (credential-is (:auth (second (api-calls stub)))
                              (str "ACCESS0" (count (token-calls stub))) "the renewed token")
               (println (str "secrets: refresh grant renewed " renewed " token(s) on expiry")))))

      (chk "secrets-exchange-a-new-refresh-token-an-answer-gives-is-the-one-sent-next-until-the-store-changes-its-own"
           (fn []
             (let [;; A stub whose token answers hold what `more` gives for the
                   ;; body of the request too, or refuse it where that is nil.
                   answering (fn [api more]
                               (let [stub (grant-fetch :api api)]
                                 (assoc stub :fetch
                                        (fn [url fetchdef]
                                          (let [[res err] ((:fetch stub) url fetchdef)]
                                            (if-not (str/ends-with? url tokenpath)
                                              [res err]
                                              (if-let [extra (more (core/json-parse (str (vs/getprop fetchdef "body"))))]
                                                [(response 200 (doto ((vs/getprop res "json")) (.putAll extra))) nil]
                                                [(response 401 (vs/jm)) nil])))))))
                   seen (atom {:held 0 :uncached 0 :changed 0 :kept 0})]
               (doseq [cache [true false]]
                 (let [;; An endpoint that takes each refresh token once, and answers with the next.
                       store (atom "REFRESH01")
                       takes (atom @store)
                       sent-tokens (atom [])
                       stub (answering #(if (odd? %) 401 200)
                                       (fn [body]
                                         (let [token (vs/getprop body "refresh_token")
                                               taken (= @takes token)]
                                           (swap! sent-tokens conj token)
                                           (when taken
                                             (vs/jm "refresh_token"
                                                    (reset! takes (str "ROTATED0" (count @sent-tokens))))))))
                       chain (reify provider/Provider
                               (lookup [_ n] (when (= n "refresh_token") @store))
                               (describe [_] "changing:test"))
                       sdk (live-sdk stub :secrets (sekopts "name" "refresh_token" "cache" cache
                                                            "providers" (vs/jt chain) "exchange" (xopts)))
                       went (fn [path] (client/direct sdk (vs/jm "path" path)))]
                   (doseq [path ["/one" "/two"]]
                     (let [res (went path)]
                       (t/is-eq (vs/getprop res "ok") true
                                (str path ", cache " cache ": sent " @sent-tokens ", " (brief res)))))
                   (t/is-eq @sent-tokens ["REFRESH01" "ROTATED01" "ROTATED02"] (str "cache " cache))
                   (swap! seen update (if cache :held :uncached) + 2)

                   (t/is-true (and (registered? sdk "ROTATED01") (registered? sdk "ROTATED02"))
                              "the clean registry lacks a new refresh token")

                   (when-not cache
                     (reset! takes (reset! store "REFRESH02"))
                     (let [res (went "/three")]
                       (t/is-eq (vs/getprop res "ok") true
                                (str "a changed store: sent " @sent-tokens ", " (brief res)))
                       (t/is-eq (nth @sent-tokens 3 nil) "REFRESH02" "a changed store")
                       (swap! seen update :changed inc)))))

               ;; What each kind of request sends next, by what the answer holds.
               (doseq [[request answer next] [["refresh" {"refresh" "NEXT01"} "NEXT01"]
                                              ["refreshToken" {"refreshToken" "NEXT01" "refresh_token" "OTHER01"} "NEXT01"]
                                              ["refreshToken" {"refresh_token" "NEXT01"} "NEXT01"]
                                              ["refresh_token" {"refresh_token" ""} "REFRESH01"]
                                              ["api_key" {"api_key" "OTHER01" "refresh_token" "OTHER01"} "REFRESH01"]]]
                 (let [stub (answering #(if (= 1 %) 401 200) (constantly answer))]
                   (client/direct (live-sdk stub :secrets (doto (xsecrets)
                                                            (vs/setprop "exchange"
                                                                        (doto (xopts) (vs/setprop "request" request)))))
                                  (vs/jm "path" "/thing"))
                   (t/is-eq (mapv #(into {} (core/json-parse (str (:body %)))) (token-calls stub))
                            [{request "REFRESH01"} {request next}]
                            (str request " answered " answer))
                   (when (= "REFRESH01" next) (swap! seen update :kept inc))))

               (println (str "secrets: rotated refresh tokens: sent next " (:held @seen) " of 2, with cache off "
                             (:uncached @seen) " of 2, a changed store's " (:changed @seen)
                             " of 1, another kind's kept " (:kept @seen) " of 2")))))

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
                        (str "the refresh did not go to exchange.url: " (wire stub)))
               (t/is-eq (count (api-calls stub)) 1 (str "one API call: " (wire stub)))
               (t/is-true (str/starts-with? (str (:url (first (api-calls stub)))) (str BASE "/"))
                          (str "the API left the base: " (wire stub)))
               (credential-is (:auth (first (api-calls stub))) "ACCESS01" "the token refreshed there")
               (doseq [b bad]
                 (let [message (try (live-sdk (grant-fetch) :secrets
                                              (doto (xsecrets)
                                                (vs/setprop "exchange" (doto (xopts) (vs/setprop "url" b)))))
                                    ""
                                    (catch Exception e (str (.getMessage e))))]
                   (t/is-true (and (str/includes? message "feature.secrets")
                                   (str/includes? message (str "url:" b)))
                              (str "exchange.url " b " was not refused at construction: " message))))
               (println (str "secrets: exchange.url refreshed " (count (token-calls stub))
                             " token(s) at its endpoint, and construction refused " (count bad) " url(s)")))))

      (chk "secrets-exchange-with-auth-off-never-refreshes-or-retries"
           (fn []
             (let [stub (counting-fetch
                         (fn [_n url _fd]
                           (if (str/ends-with? url tokenpath)
                             [(response 200 (vs/jm "access_token" "ACCESS01")) nil]
                             [(response 401 (vs/jm "err" "expired")) nil])))
                   sdk (live-sdk stub :auth-off true :secrets (xsecrets))]
               (client/direct sdk (vs/jm "path" "/thing"))
               ;; NOTHING IS REFRESHED, and the API request goes out ONCE.
               ;;
               ;; This used to read "token + one API call only": the token
               ;; WAS refreshed at resolution, because resolve! ran before
               ;; with-refresh's suppression check. A refresh is a
               ;; credential-bearing call - the refresh token travels to the
               ;; token endpoint in the request body - so auth switched off was
               ;; only ever half-held, and stopping the retry could not
               ;; unsend it. The suppression is now honoured before the
               ;; first refresh.
               (t/is-eq (sent stub) 1 (str "one API call, no refresh: " (wire stub)))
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
                          "the missing-refresh-token message"))))

      ;; An answer the exchange or its retry does not hand on is let go once:
      ;; a refusal retried, a refresh refused, a hop followed, an answer
      ;; beside an error. One read for its token is not. direct() hands on no
      ;; reader, so it lets go of the answer the call ends with.
      (chk "secrets-exchange-an-answer-it-does-not-hand-on-is-let-go-once"
           (fn []
             (let [;; The API answers with `api` in turn, then 200; the token
                   ;; endpoint issues `issue` tokens, then refuses.
                   wire (fn [api issue]
                          (let [calls (atom 0) issued (atom 0)]
                            (fn [_n url _fd]
                              (if (str/ends-with? url tokenpath)
                                (if (or (nil? issue) (< @issued issue))
                                  [(response 200 (vs/jm "access_token" (str "ACCESS0" (swap! issued inc)))) nil]
                                  [(response 500 (vs/jm "err" "refused")) nil])
                                [(response (nth api (dec (swap! calls inc)) 200) (vs/jm "ok" true)) nil]))))
                   held (fn [reply redirect]
                          (let [seen (atom [])
                                stub (counting-fetch
                                      (fn [n url fd]
                                        (let [[res err] (reply n url fd)
                                              released (atom 0)]
                                          (when (vs/ismap res)
                                            (.put ^java.util.Map res "stream"
                                                  (proxy [java.io.ByteArrayInputStream] [(byte-array 0)]
                                                    (close [] (swap! released inc))))
                                            ;; Named by its path alone: a query may carry the credential.
                                            (swap! seen conj [(str (vs/getprop res "status") " "
                                                                   (first (str/split (subs url (count BASE)) #"\?")))
                                                              released]))
                                          [res err])))
                                secrets (doto (xsecrets)
                                          (vs/setprop "exchange" (doto (xopts) (vs/setprop "redirect" redirect))))]
                            ;; The project may give every client a prefix, which the paths below leave out.
                            (client/direct (live-sdk stub :secrets secrets :extra (vs/jm "path" (vs/jm "prefix" "")))
                                           (vs/jm "path" "/thing"))
                            (mapv (fn [[nm released]] (str nm ": " @released)) @seen)))
                   moved (let [w (wire [] nil)]
                           (fn [n url fd]
                             (if (str/ends-with? url tokenpath)
                               (let [res (response 307 nil)]
                                 (.put ^java.util.Map (vs/getprop res "headers") "location" "/api/moved/token")
                                 [res nil])
                               (w n (str/replace url "/moved/token" (str "/" tokenpath)) fd))))
                   beside (let [w (wire [] nil)]
                            (fn [n url fd]
                              (let [[res err] (w n url fd)]
                                (if (str/ends-with? url tokenpath)
                                  [res (core/make-error-obj "fetch_transport" "read: connection reset by peer")]
                                  [res err]))))]
               (t/is-eq {"retried" (held (wire [401 200] nil) "refuse")
                         "refused" (held (wire [401] 1) "refuse")
                         "moved" (held moved "same-origin")
                         "beside" (held beside "refuse")}
                        {"retried" ["200 /auth/token: 0" "401 /thing: 1" "200 /auth/token: 0" "200 /thing: 1"]
                         "refused" ["200 /auth/token: 0" "401 /thing: 1" "500 /auth/token: 1"]
                         "moved" ["307 /auth/token: 1" "200 /moved/token: 0" "200 /thing: 1"]
                         "beside" ["200 /auth/token: 1"]}
                        "the answers were let go"))))

      ;; An exchange answer without json is let go once its token is taken or
      ;; found missing; one read by its json is not.
      (chk "secrets-exchange-an-answer-its-json-does-not-read-is-let-go-once-its-token-taken-or-not"
           (fn []
             (let [held (fn [shape]
                          (let [seen (atom [])
                                stub (counting-fetch
                                      (fn [_n url _fd]
                                        (if (str/ends-with? url tokenpath)
                                          (let [released (atom 0)
                                                res (response 200 (vs/jm "access_token" "ACCESS01"))]
                                            (swap! seen conj released)
                                            (.put ^java.util.Map res "stream"
                                                  (proxy [java.io.ByteArrayInputStream] [(byte-array 0)]
                                                    (close [] (swap! released inc))))
                                            (case shape
                                              "a reader" (doto ^java.util.Map res (.remove "json") (.remove "body"))
                                              "data" (doto ^java.util.Map res (.put "body" ((vs/getprop res "json"))) (.remove "json"))
                                              nil)
                                            [res nil])
                                          [(response 200 (vs/jm "ok" true)) nil])))]
                            (client/direct (live-sdk stub :secrets (xsecrets)) (vs/jm "path" "/thing"))
                            [stub (mapv deref @seen)]))
                   [data-stub data] (held "data")]
               (credential-is (:auth (first (api-calls data-stub))) "ACCESS01" "the token taken from data")
               (t/is-eq {"a reader" (second (held "a reader")) "data" data
                         "read by its json" (second (held "read by its json"))}
                        {"a reader" [1] "data" [1] "read by its json" [0]}
                        "the answers were let go"))))

      ;; A bare request to another origin carries nothing the feature resolves
      ;; or refreshes, and a refusal from there refreshes nothing.
      (chk "secrets-exchange-a-refusal-from-another-origin-refreshes-no-token-and-carries-none"
           (fn []
             (let [issued (atom 0)
                   statuses (atom [403 200 403])
                   stub (counting-fetch
                         (fn [_n url _fd]
                           (if (str/ends-with? url tokenpath)
                             [(response 200 (vs/jm "access_token" (str "ACCESS0" (swap! issued inc)))) nil]
                             (let [status (or (first @statuses) 200)]
                               (swap! statuses #(vec (rest %)))
                               [(response status (vs/jm "ok" (< status 400))) nil]))))
                   sdk (live-sdk stub :secrets (doto (xsecrets)
                                                 (vs/setprop "exchange" (doto (xopts) (vs/setprop "statuses" (vs/jt 401 403))))))]
               (client/direct sdk (vs/jm "path" "/thing"))
               (t/is-eq (count (token-calls stub)) 2 (str "the API's own refusal refreshes a token: " (wire stub)))
               (credential-is (:auth (second (api-calls stub))) "ACCESS02" "the retry")
               (let [ctx (core/make-context (vs/jm "opname" "load") (core/client-root-ctx sdk))
                     [res err] (core/bare-request ctx "http://elsewhere.test/denied"
                                                  (vs/jm "headers" (vs/jm "Range" "bytes=0-9")))
                     bare (nth (api-calls stub) 2 nil)]
                 (t/is-nil err "error")
                 (t/is-eq (vs/getprop res "status") 403 "status")
                 (t/is-eq (count (token-calls stub)) 2 (str "another origin's refusal refreshed a token: " (wire stub)))
                 (t/is-eq (count (api-calls stub)) 3 (str "another origin's refusal was sent again: " (wire stub)))
                 (t/is-nil (:auth bare) (str "a credential went to another origin: " (wire stub)))
                 (t/is-eq (:values bare) "bytes=0-9" "another origin was sent more than was stated")
                 (doseq [secret ["REFRESH01" "ACCESS01" "ACCESS02"]]
                   (t/is-false (str/includes? (str (:url bare)) secret) (str secret " went to another origin"))))))))

    (client-grant rec)
    (refusal-reads-bare rec)))


;; ---------------------------------------------------------------------------
;; Sets of schemes. The chain is asked for each record of the chosen set by
;; its own id, and a scheme that refreshes its token refreshes where its definition
;; says. Each check skips, by name, on an SDK without such a set.
;; ---------------------------------------------------------------------------

(def ^:private SETS
  (let [s (vs/getprop (config/shared-config) "sets")]
    (if (vs/islist s) (filterv vs/ismap (vec s)) [])))

(defn- set-schemes [s]
  (let [l (vs/getprop s "scheme")] (if (vs/islist l) (filterv vs/ismap (vec l)) [])))

;; The first set that sends one scheme alone, of this kind, as `also` allows.
(defn- lone-set
  ([kind] (lone-set kind (constantly true)))
  ([kind also]
   (first (filter #(let [l (set-schemes %)]
                     (and (= 1 (count l)) (= kind (vs/getprop (first l) "kind")) (also (first l))))
                  SETS))))

(defn- formed [scheme value]
  (let [prefix (vs/getpath scheme "auth.prefix")]
    (if (and (= "header" (t/where-of scheme)) (string? prefix) (seq prefix)) (str prefix " " value) value)))

(defn- base64 [^String text]
  (.encodeToString (java.util.Base64/getEncoder) (.getBytes text "UTF-8")))

;; A transport that keeps each request as it was sent, answering the token
;; endpoint at `path` with ACCESS01 and the API with each status in turn.
(defn- set-fetch [& {:keys [path statuses] :or {path "auth/token" statuses [200]}}]
  (let [calls (atom [])
        apicalls (atom 0)
        token? (fn [url] (str/ends-with? (str url) (str "/" path)))]
    {:calls calls
     :token token?
     :fetch (fn [url fetchdef]
              (swap! calls conj {:url (str url) :headers (spelled fetchdef) :body (vs/getprop fetchdef "body")})
              (if (token? url)
                [(response 200 (vs/jm "access_token" "ACCESS01")) nil]
                (let [n (swap! apicalls inc)
                      status (nth statuses (dec (min n (count statuses))))]
                  [(response status (vs/jm "ok" (< status 400))) nil])))}))

(defn- api-of [stub] (filterv #(not ((:token stub) (:url %))) @(:calls stub)))
(defn- refreshed-of [stub] (filterv #((:token stub) (:url %)) @(:calls stub)))

;; The chain: a memory store holding each value under the name it is asked by.
(defn- chain [entries & kvs]
  (apply sekopts "providers"
         (vs/jt (vs/jm "kind" "memory" "name" "chain"
                       "values" (apply vs/jm (mapcat (fn [[id v]] [(sekreto/envkey id) v]) entries))))
         kvs))

;; A live client of the named set, holding each given value at its record.
(defn- set-sdk [stub setname base given secrets]
  (let [opts (vs/jm "base" base
                    "allow" (vs/jm "op" (allowop))
                    "auth" (vs/jm "scheme" setname)
                    "system" (vs/jm "fetch" (:fetch stub))
                    "feature" (vs/jm "secrets" secrets))]
    (doseq [[id v] given] (t/place opts (t/setting-path id) v))
    (client/make-sdk (t/at-path opts))))

;; The token endpoint a declared exchange names, as the transport sees it.
(defn- token-path [exchange]
  (let [url (vs/getprop exchange "url")]
    (if (string? url) (str/replace (.getPath (java.net.URI. ^String url)) #"^/+" "") "auth/token")))

(defn- set-skip [why]
  (println (str "SKIP secrets: " why))
  :skipped)

;; The kinds of scheme that send a key as given, and those that refresh a token.
(def ^:private RAWKINDS #{"apikey" "bearer"})
(def ^:private REFRESHING #{"client" "refresh"})

;; A set of several schemes, each placing a key as given.
(defn- raw-set? [s]
  (let [l (set-schemes s)] (and (< 1 (count l)) (every? #(RAWKINDS (vs/getprop % "kind")) l))))

(defn- distinct-env? [s]
  (let [ids (t/set-ids s)] (= (count ids) (count (distinct (map sekreto/envkey ids))))))

;; A field of a form-encoded body.
(defn- form-field [body name]
  (let [decode (fn [s] (java.net.URLDecoder/decode (str s) "UTF-8"))]
    (some (fn [pair] (let [[k v] (str/split pair #"=" 2)] (when (= name (decode k)) (decode (or v "")))))
          (str/split (str body) #"&"))))

(defn- set-checks [rec]
  (let [seen (atom {:records 0 :several 0 :basic 0 :signing 0 :first 0 :refresh 0 :credname 0
                    :given 0 :scope 0 :again 0 :beside 0 :gave 0 :stood 0})
        count! (fn [& kvs] (doseq [[k n] (partition 2 kvs)] (swap! seen update k + n)))]

    (t/run-check
     rec "secrets-sets-each-record-of-a-set-of-several-schemes-is-asked-of-the-chain-by-its-own-id"
     (fn []
       ;; Records that meet as environment names are one key in a memory store.
       (if-let [set (first (filter #(and (raw-set? %) (distinct-env? %)) SETS))]
         (let [ids (t/set-ids set)
               value (fn [id] (str "CHAINED0" (.indexOf ^java.util.List ids id)))
               stub (set-fetch)
               res (client/direct (set-sdk stub (vs/getprop set "name") BASE []
                                           (chain (map (fn [id] [id (value id)]) ids)))
                                  (vs/jm "path" "/thing"))]
           (t/is-eq (vs/getprop res "ok") true (brief res))
           (doseq [scheme (set-schemes set)]
             (t/is-eq (carried (first @(:calls stub)) scheme)
                      (formed scheme (value (first (t/slot-ids scheme)))) (vs/getprop scheme "name")))
           (count! :records (count ids) :several 1))
         (set-skip "no set of this SDK sends several schemes that each place a key"))))

    (t/run-check
     rec "secrets-sets-feature-secrets-name-is-refused-where-the-chosen-set-asks-for-several-records"
     (fn []
       (if-let [set (first (filter #(< 1 (count (set-schemes %))) SETS))]
         (let [thrown (try (set-sdk (set-fetch) (vs/getprop set "name") BASE [] (chain [] "name" "zzname"))
                           nil
                           (catch Throwable e e))
               err (when thrown (core/ex->sdk thrown))]
           (t/is-some err "the client was refused")
           (t/is-eq (core/err-code err) "secrets_name" (str (core/err-msg err)))
           (t/is-true (str/includes? (str (core/err-msg err)) (str "'" (vs/getprop set "name") "'"))
                      (str (core/err-msg err))))
         (set-skip "every set of this SDK holds one scheme"))))

    (t/run-check
     rec "secrets-sets-a-basic-set-asks-the-chain-for-its-user-and-its-password-by-their-ids"
     (fn []
       (if-let [set (lone-set "basic")]
         (let [scheme (first (set-schemes set))
               [user pass] (t/slot-ids scheme)
               stub (set-fetch)
               res (client/direct (set-sdk stub (vs/getprop set "name") BASE []
                                           (chain [[user "CHAINUSER01"] [pass "CHAINPASS01"]]))
                                  (vs/jm "path" "/thing"))]
           (t/is-eq (vs/getprop res "ok") true (brief res))
           (t/is-eq (carried (first @(:calls stub)) scheme)
                    (formed scheme (base64 "CHAINUSER01:CHAINPASS01")) "the pair the chain holds")
           (count! :records 2 :basic 1))
         (set-skip "no set of this SDK sends HTTP Basic alone"))))

    (t/run-check
     rec "secrets-sets-the-signer-asks-the-chain-for-its-key-by-each-records-id"
     (fn []
       (let [set (lone-set "hmac")
             config (config/shared-config)]
         (if (or (nil? set) (nil? (vs/getpath config "feature.hmac")))
           (set-skip "no set of this SDK signs alone with the hmac feature generated")
           (let [scheme (first (set-schemes set))
                 [id secret] (t/slot-ids scheme)
                 header (let [h (vs/getpath scheme "hmac.header")]
                          (core/lower (if (string? h) h "authorization")))
                 ;; What a client sends: each request's headers.
                 signed-by (fn [given secrets]
                             (let [sent (atom [])
                                   fetch (fn [_url fetchdef]
                                           (swap! sent conj {:headers (spelled fetchdef)})
                                           [(response 200 (vs/jm)) nil])
                                   feature (vs/jm "hmac" (vs/jm "active" true))
                                   opts (vs/jm "test" (vs/jm "active" true)
                                               "base" "http://sign.test" "path" (vs/jm "prefix" "" "suffix" "")
                                               "allow" (vs/jm "op" (allowop))
                                               "auth" (vs/jm "scheme" (vs/getprop set "name"))
                                               "system" (vs/jm "fetch" fetch "now" 1664932648 "nonce" "n0")
                                               "feature" feature)]
                               (when secrets (.put feature "secrets" secrets))
                               (when (some? (vs/getpath config "feature.test"))
                                 (.put feature "test" (vs/jm "active" false)))
                               (doseq [[k v] given] (t/place opts k v))
                               (client/direct (client/make-sdk (t/at-path opts)) (vs/jm "method" "GET" "path" "/thing"))
                               @sent))
                 signature (fn [requests] (first (values-of (first requests) header)))
                 given (signed-by [[id "SIGNID01"] [secret "SIGNSECRET01"]] nil)
                 chained (signed-by [] (chain [[id "SIGNID01"] [secret "SIGNSECRET01"]]))
                 ;; With the exchange on, the set has no scheme to place a refreshed
                 ;; token: it refreshes none, and its request goes out signed as before.
                 exchanged (signed-by [[id "SIGNID01"] [secret "SIGNSECRET01"] ["refresh" "REFRESH01"]]
                                      (vs/jm "active" true "exchange" (vs/jm "active" true)))
                 requests (concat given chained exchanged)
                 beside (vec (for [request requests
                                   [k v] (:headers request)
                                   :let [name (core/lower k)]
                                   :when (and (not= header name)
                                              (or (= "authorization" name)
                                                  (some #(str/includes? (str v) %) ["SIGNID01" "SIGNSECRET01" "ACCESS"])))]
                               name))]
             (t/is-true (seq (signature given)) "the signer signed nothing with its key given")
             (t/is-eq (signature chained) (signature given) "the chain's key signs as the given one")
             (t/is-eq (signature exchanged) (signature given)
                      "with the exchange on, the signing set did not sign as without it")
             (t/is-eq (count requests) 3 "one request of each client")
             (t/is-eq beside [] "a header beside the signature carried a credential")
             (println (str "secrets: signed " (count requests) " request(s) in " header ", " (count beside)
                           " credential header(s) beside it"))
             (count! :records 2 :signing 1))))))

    (t/run-check
     rec "secrets-sets-a-client-scheme-spends-the-callers-token-first-then-refreshes-with-its-declared-exchange"
     (fn []
       (if-let [set (lone-set "client" #(vs/ismap (vs/getprop % "exchange")))]
         (let [scheme (first (set-schemes set))
               exchange (vs/getprop scheme "exchange")
               url (vs/getprop exchange "url")
               slot (vs/getprop scheme "slot")
               stub (set-fetch :path (token-path exchange) :statuses [401 200])
               res (client/direct (set-sdk stub (vs/getprop set "name") "http://grant.test/api"
                                           [[(vs/getprop slot "token") "CALLER01"]
                                            [(vs/getprop slot "id") "CLIENT01"]
                                            [(vs/getprop slot "secret") "SECRET01"]]
                                           (sekopts "providers" (vs/jt) "exchange" (vs/jm "active" true)))
                                  (vs/jm "path" "/thing"))
               api (api-of stub)
               refreshed (refreshed-of stub)]
           (t/is-eq (vs/getprop res "ok") true (brief res))
           (t/is-eq (count api) 2 "the refused request and its retry")
           (t/is-eq (carried (first api) scheme) (formed scheme "CALLER01") "the caller's token")
           (t/is-eq (carried (second api) scheme) (formed scheme "ACCESS01") "the refreshed token")
           (t/is-eq (count refreshed) 1 "one refresh, on the refusal")
           (when (string? url) (t/is-eq (:url (first refreshed)) url "the declared exchange"))
           (t/is-true (str/starts-with? (str (:body (first refreshed))) "grant_type=client_credentials")
                      (str (:body (first refreshed))))
           (t/is-eq (get (:headers (first refreshed)) "authorization") (str "Basic " (base64 "CLIENT01:SECRET01"))
                    "the client's own Basic credentials")
           (count! :first 1))
         (set-skip "no set of this SDK sends a client credentials scheme with a declared exchange"))))

    (t/run-check
     rec "secrets-sets-a-refresh-scheme-asks-the-chain-for-its-refresh-token-by-that-records-id"
     (fn []
       (if-let [set (lone-set "refresh" #(and (vs/ismap (vs/getprop % "exchange"))
                                             (string? (vs/getpath % "slot.refresh"))))]
         (let [scheme (first (set-schemes set))
               exchange (vs/getprop scheme "exchange")
               token (vs/getpath scheme "slot.token")
               refresh (vs/getpath scheme "slot.refresh")
               field (let [r (vs/getprop exchange "request")] (if (string? r) r "refresh_token"))
               sent (fn [call] (vs/getprop (core/json-parse (str (:body call))) field))
               sending (fn [entries]
                     (let [stub (set-fetch :path (token-path exchange) :statuses [401 200])
                           res (client/direct (set-sdk stub (vs/getprop set "name") "http://grant.test/api"
                                                       [[token "CALLER01"]]
                                                       (chain entries "exchange" (vs/jm "active" true)))
                                              (vs/jm "path" "/thing"))]
                       (t/is-eq (vs/getprop res "ok") true (brief res))
                       (t/is-eq (count (refreshed-of stub)) 1 "one refresh, on the refusal")
                       stub))
               stub (sending [[refresh "CHAINREFRESH01"] [token "WRONGREFRESH01"]])
               api (api-of stub)]
           (t/is-eq (count api) 2 "the refused request and its retry")
           (t/is-eq (carried (first api) scheme) (formed scheme "CALLER01") "the caller's token")
           (t/is-eq (carried (second api) scheme) (formed scheme "ACCESS01") "the refreshed token")
           (t/is-eq (sent (first (refreshed-of stub))) "CHAINREFRESH01" "refreshed with the refresh record's own")
           (count! :refresh 1)
           ;; Where the chain holds it under the credential's name alone, as
           ;; 5.1.0 asked for it, the exchange still finds it.
           (let [stub (sending [[token "OLDREFRESH01"]])]
             (t/is-eq (sent (first (refreshed-of stub))) "OLDREFRESH01" "refreshed with the credential's name")
             (count! :credname 1)))
         (set-skip "no set of this SDK sends a refresh scheme with a declared exchange"))))

    (t/run-check
     rec "secrets-sets-each-value-given-in-code-reaches-its-own-scheme-where-two-records-meet-as-environment-names"
     (fn []
       (if-let [set (first (filter #(and (raw-set? %) (not (distinct-env? %))) SETS))]
         (let [ids (t/set-ids set)
               value (fn [id] (str "GIVEN0" (.indexOf ^java.util.List ids id)))
               stub (set-fetch)
               res (client/direct (set-sdk stub (vs/getprop set "name") BASE (map (fn [id] [id (value id)]) ids)
                                           (sekopts "providers" (vs/jt)))
                                  (vs/jm "path" "/thing"))]
           (t/is-eq (vs/getprop res "ok") true (brief res))
           (doseq [scheme (set-schemes set)]
             (t/is-eq (carried (first @(:calls stub)) scheme)
                      (formed scheme (value (first (t/slot-ids scheme)))) (vs/getprop scheme "name")))
           (count! :given (count ids)))
         (set-skip "no set of this SDK sends two keys whose records meet as environment names"))))

    (t/run-check
     rec "secrets-sets-each-client-scheme-asks-for-its-token-with-the-scope-its-own-exchange-declares"
     (fn []
       (let [sets (filterv (fn [s] (let [l (set-schemes s)]
                                     (and (= 1 (count l)) (= "client" (vs/getprop (first l) "kind"))
                                          (let [scope (vs/getpath (first l) "exchange.scope")]
                                            (and (string? scope) (seq scope))))))
                           SETS)]
         (if (empty? sets)
           (set-skip "no set of this SDK sends a client scheme whose exchange declares a scope")
           (doseq [set sets]
             (let [scheme (first (set-schemes set))
                   exchange (vs/getprop scheme "exchange")
                   label (vs/getprop set "name")
                   stub (set-fetch :path (token-path exchange))
                   res (client/direct (set-sdk stub label "http://grant.test/api"
                                               [[(vs/getpath scheme "slot.id") "CLIENT01"]
                                                [(vs/getpath scheme "slot.secret") "SECRET01"]]
                                               (sekopts "providers" (vs/jt) "exchange" (vs/jm "active" true)))
                                      (vs/jm "path" "/thing"))
                   refreshed (refreshed-of stub)]
               (t/is-eq (vs/getprop res "ok") true (str label ": " (brief res)))
               (t/is-eq (count refreshed) 1 (str label ": expected one refresh"))
               (t/is-eq (form-field (:body (first refreshed)) "scope") (vs/getprop exchange "scope")
                        (str label ": " (:body (first refreshed))))
               (count! :scope 1)))))))

    (t/run-check
     rec "secrets-sets-a-set-the-chain-resolves-in-part-is-asked-again-on-the-next-request"
     (fn []
       (let [sets (filterv (fn [s] (let [l (set-schemes s)]
                                     (and (= 2 (count l))
                                          (some #(and (REFRESHING (vs/getprop % "kind"))
                                                      (vs/ismap (vs/getprop % "exchange")))
                                                l)
                                          (some #(RAWKINDS (vs/getprop % "kind")) l))))
                           SETS)]
         (if (empty? sets)
           (set-skip "no set of this SDK sends a key beside a scheme that refreshes its token")
           (doseq [set sets]
             (let [schemes (set-schemes set)
                   refresher (first (filter #(REFRESHING (vs/getprop % "kind")) schemes))
                   key (first (filter #(RAWKINDS (vs/getprop % "kind")) schemes))
                   keyid (first (t/slot-ids key))
                   label (vs/getprop set "name")
                   given (if (= "client" (vs/getprop refresher "kind"))
                           [[(vs/getpath refresher "slot.id") "CLIENT01"] [(vs/getpath refresher "slot.secret") "SECRET01"]]
                           [[(vs/getpath refresher "slot.refresh") "REFRESH01"]])
                   ;; The JVM cannot set an environment variable, so the key reaches
                   ;; the chain through a provider of the test's own between the requests.
                   late (atom nil)
                   chained (reify provider/Provider
                             (lookup [_ n] (when (= n keyid) @late))
                             (describe [_] "late:test"))
                   stub (set-fetch :path (token-path (vs/getprop refresher "exchange")))
                   sdk (set-sdk stub label "http://grant.test/api" given
                                (sekopts "providers" (vs/jt chained) "exchange" (vs/jm "active" true)))
                   one (client/direct sdk (vs/jm "path" "/one"))
                   _ (reset! late "LATEKEY01")
                   two (client/direct sdk (vs/jm "path" "/two"))
                   api (api-of stub)]
               (t/is-eq (vs/getprop one "ok") true (str label ": " (brief one)))
               (t/is-eq (vs/getprop two "ok") true (str label ": " (brief two)))
               (t/is-eq (count api) 2 (str label ": expected two requests"))
               (t/is-nil (carried (first api) key) label)
               (t/is-eq (carried (second api) key) (formed key "LATEKEY01") (str label ": the second request"))
               (t/is-eq (carried (second api) refresher) (formed refresher "ACCESS01") label)
               (count! :again 1)))))))

    ;; As u-prepare-auth has it for the options' own credentials: what the caller
    ;; sets stands in for the scheme it names, and under the first set's name
    ;; gives way to another set the chain resolves.
    (t/run-check
     rec "secrets-sets-what-the-caller-sets-goes-out-beside-a-set-the-chain-resolves-in-part-and-not-beside-another"
     (fn []
       (let [ours (t/placers (first SETS))
             raw (filterv #(and (distinct-env? %) (every? (fn [x] (RAWKINDS (vs/getprop x "kind"))) (set-schemes %)))
                          SETS)
             several (filterv #(< 1 (count (set-schemes %))) raw)
             others (filterv #(and (seq ours) (not (t/shares-name? ours (set-schemes %)))) raw)
             ;; The one request of a client of a set, with what the caller set and
             ;; a chain that holds these options.
             called (fn [s scheme way ids]
                      (let [stub (set-fetch)
                            held (chain (map (fn [id] [id "CHAINED01"]) ids))]
                        (operate (set-sdk stub (vs/getprop s "name") BASE [way] held) scheme)
                        (t/is-eq (count (api-of stub)) 1 "one request")
                        (first (api-of stub))))
             shown (fn [way call] (str (t/shown-way way) ": " (:url call) " " (pr-str (:headers call))))]
         (if (and (empty? several) (empty? others))
           (set-skip "no set of this SDK leaves a name for the caller to set")
           (do
             (doseq [s several
                     [at scheme] (map-indexed vector (set-schemes s))
                     :let [partners (vec (keep-indexed (fn [i x] (when (not= i at) x)) (set-schemes s)))]
                     way (t/ways scheme "CALLER01")
                     :let [call (called s scheme way (mapcat t/slot-ids partners))]]
               (t/is-eq (carried call scheme) "CALLER01" (shown way call))
               (doseq [partner partners]
                 (t/is-eq (carried call partner) (formed partner "CHAINED01") (shown way call)))
               (count! :beside 1))
             (doseq [s others scheme ours way (t/ways scheme "CALLER01")]
               (let [call (called s scheme way (t/set-ids s))]
                 (t/is-nil (carried call scheme) (str "beside the set: " (shown way call)))
                 (count! :gave 1))
               (let [call (called s scheme way [])]
                 (t/is-eq (carried call scheme) "CALLER01" (shown way call))
                 (count! :stood 1))))))))

    (let [s @seen]
      (println (str "secrets: sets asked the chain for " (:records s) " record(s) of " (:several s)
                    " set(s) of several schemes, " (:basic s) " Basic set(s) and " (:signing s)
                    " signing set(s), and spent the caller's token first in " (:first s) " client set(s)"))
      (println (str "secrets: refresh sets asked the chain for the refresh token by its own id in "
                    (:refresh s) " set(s), and by the credential's name where that held none in "
                    (:credname s)))
      (println (str "secrets: " (:given s) " value(s) given in code reached their own scheme, "
                    (:scope s) " token request(s) carried their scheme's scope, and " (:again s)
                    " set(s) resolved in part were asked again"))
      (println (str "secrets: the caller's credential went out beside " (:beside s)
                    " set(s) resolved in part, gave way to " (:gave s) " other set(s), and went out for "
                    (:stood s) " that resolved none")))))


;; An SDK whose clients sign, and that declares no scheme to pin, places no key.
(defn- run-checks [rec]
  (if (nil? (t/keyed))
    (println (str "SKIP secrets: " t/UNKEYED))
    (do (placement-checks rec)
        (caller-credential-checks rec)
        (set-checks rec))))


;; Off by the config where it declares no auth, else by the auth.active option:
;; either way the feature places no credential, refreshes no token and retries
;; nothing.
(defn- auth-off [rec declared]
  (t/run-check
   rec "secrets-auth-off-places-no-credential-and-refreshes-no-token"
   (fn []
     (let [secrets ["OFFKEY01" "OFFKEY02" "OFFREFRESH01" "ACCESS01"]
           carries (fn [c] (or (some? (:auth c))
                               (boolean (some (fn [s] (or (str/includes? (str (:url c)) s)
                                                          (str/includes? (str (:values c)) s)))
                                              secrets))))
           tokenpath "auth/token"
           token? (fn [c] (str/ends-with? (str (:url c)) tokenpath))
           ;; An unnamed exchange names its secret as with auth on, by the
           ;; scheme's credential option, or not at all where the API declares
           ;; no scheme.
           scenarios [["a key the chain resolves" nil
                       (sekopts "providers" (vs/jt (fixed-provider CREDID "OFFKEY01"))) 200]
                      ["an explicit credential" "OFFKEY02" (sekopts) 200]
                      ["a refusal" nil
                       (sekopts "name" "refresh_token"
                                "providers" (vs/jt (fixed-provider "refresh_token" "OFFREFRESH01"))
                                "exchange" (vs/jm "active" true)) 401]
                      ["an unnamed refresh exchange" nil
                       (sekopts "exchange" (vs/jm "active" true)) 401
                       (vs/jm "refresh" "OFFREFRESH01")]
                      ["an unnamed client credentials exchange" nil
                       (sekopts "exchange" (vs/jm "active" true "grant" "client_credentials")) 401
                       (vs/jm "client" (vs/jm "id" "OFFKEY01" "secret" "OFFKEY02"))]]
           totals (atom {:sent [] :refreshed 0 :unnamed 0})]
       (doseq [[what given secrets-opts status extra] scenarios]
         (let [stub (counting-fetch
                     (fn [_n url _fd]
                       (if (str/ends-with? url tokenpath)
                         [(response 200 (vs/jm "access_token" "ACCESS01")) nil]
                         [(response status (vs/jm "ok" (< status 400))) nil])))
               sdk (live-sdk stub :credential given :auth-off declared :secrets secrets-opts :extra extra)]
           (client/direct sdk (vs/jm "path" "/thing"))
           (let [calls (deref (:calls stub))
                 api (remove token? calls)
                 refreshed (count (filter token? calls))]
             (t/is-eq (count api) 1 (str what ": one request, not retried"))
             (t/is-eq refreshed 0 (str what ": no token refreshed"))
             (t/is-true (not-any? carries api) (str what ": no credential sent: " (wire stub)))
             (t/is-eq (secrets/credential (secrets/of sdk)) "" (str what ": nothing resolved"))
             (swap! totals (fn [t] (-> t (update :sent into api) (update :refreshed + refreshed)
                                       (update :unnamed + (if (str/starts-with? what "an unnamed") 1 0))))))))
       (println (str "secrets: auth off by " (if declared "option" "config") ": "
                     (count (:sent @totals)) " request(s), "
                     (count (filter carries (:sent @totals))) " credential(s), "
                     (:refreshed @totals) " token(s)"))
       (println (str "secrets: auth off with an unnamed exchange: " (:unnamed @totals) " client(s) built"))))))


;; Read from the config, never from a probe: an SDK whose config declares no
;; auth places no credential, and these tests assert on the one it places.
(defn run [rec]
  (if (vs/ismap (vs/getprop (t/at-home (vs/getprop (config/shared-config) "options")) "auth"))
    (do (run-checks rec)
        (auth-off rec true))
    (do (println "SKIP secrets: this SDK's config declares no auth, so it places no credential")
        (auth-off rec false)
        :skipped)))
