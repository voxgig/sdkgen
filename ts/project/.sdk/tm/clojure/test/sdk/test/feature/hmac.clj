;; The clojure port of tm/ts/test/feature/hmac/Hmac.test.ts. Every clojure
;; SDK carries the hmac feature, so a check whose subject the SDK lacks
;; prints why it is skipped.
(ns sdk.test.feature.hmac
  (:require [clojure.string :as str]
            [sdk.client :as client]
            [sdk.config :as config]
            [sdk.core :as core]
            [sdk.features :as features]
            [sdk.test.clean :as clean]
            [sdk.test.feature :as feature]
            [sdk.testutil :as t]
            [voxgig.struct :as vs]))

;; The vendor's published example request, and the same request as a POST.
(def ^:private APIKEY "api_0c169931aa624727a6d7202ab1e9d320")
(def ^:private SECRET "6bf6b48e1794489598bbef89aab69948")
(def ^:private NONCE "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67")
(def ^:private NOW 1664932648)
(def ^:private BASE "https://api.payconex.net")
(def ^:private PATH "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1")
(def ^:private HEADER
  (str "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", "
       "nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", "
       "timestamp=\"1664932648\", "
       "response=\"9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a\""))
(def ^:private POSTED-BODY "{\"url\":\"https://example.test/hook\",\"events\":[\"payment.created\"]}")
(def ^:private POSTED-HEADER
  (str "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", "
       "nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", "
       "timestamp=\"1664932648\", "
       "response=\"71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882\""))

;; The vendor's format as the generator compiles it.
(def ^:private VENDOR-FORMAT
  {"header" "authorization"
   "value" ["Hmac id=\"" "id" "\", nonce=\"" "nonce" "\", timestamp=\"" "timestamp"
            "\", response=\"" "signature" "\""]
   "sign" ["" "method" " " "path" "\n" "nonce" "\n" "timestamp" "\n\n" "bodyhash" ""]
   "digest" "sha256" "decode" "utf8" "output" "hex"
   "body" {"digest" "sha256" "output" "hex"}
   "nonce" {"bytes" 32 "output" "hex"}
   "time" "unix" "path" "path"})

(def ^:private RFC4231
  [["sha256" "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"]
   ["sha512" (str "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99"
                  "4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737")]])

(def ^:private SCHEME
  (let [schemes (vs/getprop (config/shared-config) "schemes")]
    (first (filter #(and (vs/ismap %) (= "hmac" (vs/getprop % "kind")))
                   (if (vs/islist schemes) (vec schemes) [])))))

(def ^:private FORMAT (let [f (when SCHEME (vs/getprop SCHEME "hmac"))] (if (vs/ismap f) f (vs/jm))))

(def ^:private SIGNHEADER (let [h (vs/getprop FORMAT "header")] (if (string? h) h "authorization")))

;; Numbers parse from the config as whichever type the JSON reader picks.
(defn- plain [v]
  (cond (number? v) (long v)
        (vs/ismap v) (into {} (map (fn [k] [(str k) (plain (vs/getprop v k))]) (vs/keysof v)))
        (map? v) (into {} (map (fn [[k x]] [(str k) (plain x)]) v))
        (or (vs/islist v) (sequential? v)) (mapv plain (vec v))
        :else v))

(def ^:private VENDOR (and (some? SCHEME) (= (plain FORMAT) (plain VENDOR-FORMAT))))

;; Whether the project requires the credential of the set the scheme is sent alone in.
(def ^:private REQUIRED
  (let [sets (vs/getprop (config/shared-config) "sets")
        alone (first (filter #(let [l (when (vs/ismap %) (vs/getprop % "scheme"))]
                                (and (some? SCHEME) (vs/islist l) (= 1 (count l))
                                     (= (vs/getprop SCHEME "name") (vs/getprop (first l) "name"))))
                             (if (vs/islist sets) (vec sets) [])))
        cred (when alone (vs/getprop alone "credential"))]
    (boolean (and (vs/islist cred) (pos? (count cred))))))

(def ^:private HASHES
  (boolean (some #(= "bodyhash" %) (concat (vec (or (vs/getprop FORMAT "sign") []))
                                           (vec (or (vs/getprop FORMAT "value") []))))))

(defn- hex [^bytes bs] (apply str (map #(format "%02x" (bit-and % 0xff)) bs)))

(defn- skip! [why] (throw (ex-info why {::skip true})))
(defn- scheme! [] (when-not SCHEME (skip! "this SDK's API declares no hmac scheme")))
(defn- vendor! []
  (scheme!)
  (when-not VENDOR (skip! "this SDK's hmac scheme does not sign as the vendor example does")))
(defn- need! [name]
  (when-not (feature/feature-present? name)
    (skip! (str "this SDK was generated without the " name " feature"))))

(defn- hmac-on [] (vs/jm "hmac" (vs/jm "active" true)))
(defn- named [name & kvs] (apply vs/jm "name" name "active" true kvs))

;; Test mode answers from the mock unless the test feature is switched off,
;; as these clients' own transport must answer.
(defn- unmocked [feature]
  (cond
    (not (feature/feature-present? "test")) feature
    (vs/islist feature) (doto (java.util.ArrayList. ^java.util.List feature)
                          (.add (vs/jm "name" "test" "active" false)))
    :else (doto (vs/jm "test" (vs/jm "active" false)) (.putAll ^java.util.Map feature))))

;; A client of the hmac scheme, in test mode unless told otherwise, whose
;; transport records what it is sent and answers with the statuses given.
(defn- make-client [& {:keys [feature statuses seam test apikey secret]
                       :or {statuses [200] seam ["now" NOW "nonce" NONCE] test true
                            apikey APIKEY secret SECRET}}]
  (let [sent (atom [])
        fetch (fn [url fetchdef]
                (let [headers (vs/getprop fetchdef "headers")
                      n (count (swap! sent conj {:url url
                                                 :method (str (vs/getprop fetchdef "method"))
                                                 :headers (into {} (when (vs/ismap headers)
                                                                     (map (fn [k] [k (vs/getprop headers k)])
                                                                          (vs/keysof headers))))
                                                 :body (vs/getprop fetchdef "body")}))
                      status (nth statuses (dec (min n (count statuses))))]
                  [(vs/jm "status" status "statusText" (if (< status 400) "OK" "ERR")
                          "headers" (vs/jm "content-type" "application/json")
                          "json" (fn [] (vs/jm "id" "i1")))
                   nil]))
        sdk (client/make-sdk
             (t/at-path
              (doto (t/credential apikey secret SCHEME)
                (.putAll ^java.util.Map
                         (vs/jm "test" (vs/jm "active" test)
                                "base" BASE "path" (vs/jm "prefix" "" "suffix" "")
                                "auth" (vs/jm "scheme" (when SCHEME (vs/getprop SCHEME "name")))
                                "system" (apply vs/jm "fetch" fetch seam)
                                "feature" (unmocked (or feature (hmac-on))))))))]
    [sdk sent]))

(defn- hmac-of [sdk]
  (first (filter #(= "hmac" (:name @%)) @(core/client-features sdk))))

(defn- counts [sdk] (let [h @(hmac-of sdk)] [(:signed h) (:refused h)]))

(defn- direct [sdk method & [body]]
  (let [args (vs/jm "method" method "path" PATH)]
    (when (some? body) (.put ^java.util.Map args "body" body))
    (client/direct sdk args)))

(defn- sig [req] (get (:headers req) SIGNHEADER))

(defn- ok! [res & [how]]
  (let [err (vs/getprop res "err")]
    (t/is-true (true? (vs/getprop res "ok"))
               (str (when how (str how ": ")) "the call failed: " (when err (core/err-msg err))))))

;; The client signing with the format given in place of its API's.
(defn- signing-as [sdk fmt]
  (swap! (hmac-of sdk) assoc :format fmt)
  sdk)

;; A started local server recording each request in `seen`, and its base URL.
(defn- listening [seen answer]
  (let [http (com.sun.net.httpserver.HttpServer/create (java.net.InetSocketAddress. "127.0.0.1" 0) 0)
        base (str "http://127.0.0.1:" (.getPort (.getAddress http)))]
    (.createContext http "/"
                    (reify com.sun.net.httpserver.HttpHandler
                      (handle [_ ex]
                        (let [hs (.getRequestHeaders ex)]
                          (swap! seen conj {:url (str base (.getRequestURI ex))
                                            :method (.getRequestMethod ex)
                                            :headers (into {} (map (fn [k] [(core/lower k) (.getFirst hs k)])
                                                                   (.keySet hs)))
                                            :body (String. (.readAllBytes (.getRequestBody ex)) "UTF-8")}))
                        (answer ex)
                        (.close ex))))
    (.start http)
    [http base]))

;; A live client of base, signing in the vendor's format.
(defn- live-client [base]
  (signing-as (client/make-sdk
               (t/at-path
                (doto (t/credential APIKEY SECRET SCHEME)
                  (.putAll ^java.util.Map
                           (vs/jm "test" (vs/jm "active" false)
                                  "base" base "path" (vs/jm "prefix" "" "suffix" "")
                                  "auth" (vs/jm "scheme" (vs/getprop SCHEME "name"))
                                  "feature" (hmac-on))))))
              VENDOR-FORMAT))

;; A local server recording each request, and a live client of it signing in
;; the vendor's format; `body` is called with both.
(defn- serving [answer body]
  (let [seen (atom [])
        [^com.sun.net.httpserver.HttpServer http base] (listening seen answer)]
    (try
      (body (live-client base) seen)
      (finally (.stop http 0)))))

(defn- redirect [^com.sun.net.httpserver.HttpExchange ex location]
  (.set (.getResponseHeaders ex) "location" location)
  (.sendResponseHeaders ex 307 -1))

(defn- base-of [sdk] (core/option (core/client-root-ctx sdk) (core/OPTION "base")))

;; A GET of a path on the API, by an operation that declares a server.
(defn- pointed [sdk server path]
  (let [ctx (core/make-context (vs/jm "opname" "load"
                                      "point" (vs/jm "servers" (vs/jt (vs/jm "url" (str server "/api/2.0")))))
                               (core/client-root-ctx sdk))]
    ((core/uget ctx :fetcher) ctx (str (base-of sdk) path) (vs/jm "method" "GET" "headers" (vs/jm)))))

(defn- answer-ok [^com.sun.net.httpserver.HttpExchange ex]
  (let [out (.getBytes "{\"id\":\"i1\"}" "UTF-8")]
    (.set (.getResponseHeaders ex) "content-type" "application/json")
    (.sendResponseHeaders ex 200 (alength out))
    (with-open [o (.getResponseBody ex)] (.write o out))))

;; What javax.crypto signs for a request the transport received, in the vendor's format.
(defn- verify [req & [secret]]
  (let [[_ nonce timestamp response]
        (re-find #"nonce=\"([^\"]*)\", timestamp=\"([^\"]*)\", response=\"([^\"]*)\""
                 (str (get (:headers req) "authorization")))
        body (.getBytes (if (string? (:body req)) ^String (:body req) "") "UTF-8")
        signed (str (:method req) " " (.getRawPath (java.net.URI. ^String (:url req))) "\n" nonce "\n"
                    timestamp "\n\n" (hex (features/hmac-digest "sha256" body)))
        mac (javax.crypto.Mac/getInstance "HmacSHA256")]
    (.init mac (javax.crypto.spec.SecretKeySpec. (.getBytes ^String (or secret SECRET) "UTF-8") "HmacSHA256"))
    (t/is-eq response (hex (.doFinal mac (.getBytes signed "UTF-8"))) "signature")
    nonce))

;; The first operation, of those named, that completes against a plain 200:
;; with no arguments, else with every path parameter its points declare. Where
;; none does, an error not the SDK's own fails the search.
(defn- usable-op [& [only]]
  (let [failures (atom [])
        found (some (fn [c]
                      (when (or (nil? only) (some #(str/ends-with? (:name c) (str "." %)) only))
                        (some (fn [match]
                                (try ((:op c) ((:accessor c) (first (make-client :feature (vs/jm)))) match (vs/jm))
                                     (assoc c :match match)
                                     (catch Throwable e (swap! failures conj e) nil)))
                              [{} (into {} (map (fn [p] [p "p1"]) (:params c)))])))
                    clean/CANDIDATES)]
    (when-let [broken (when-not found (first (remove core/ex->sdk @failures)))]
      (throw broken))
    found))

(defn- call [sdk target] ((:op target) ((:accessor target) sdk) (:match target) (vs/jm)))

(def ^:private CHECKS
  [["a GET is signed as the vendor example is"
    (fn []
      (vendor!)
      (let [[sdk sent] (make-client)]
        (ok! (direct sdk "GET"))
        (t/is-eq (get (:headers (first @sent)) "authorization") HEADER "the vendor's header")
        (t/is-eq (counts sdk) [1 0] "signed once")))]

   ["a POST hashes its body exactly as sent"
    (fn []
      (vendor!)
      (let [[sdk sent] (make-client)]
        (ok! (direct sdk "POST" POSTED-BODY))
        (t/is-eq (:body (first @sent)) POSTED-BODY "the body as sent")
        (t/is-eq (get (:headers (first @sent)) "authorization") POSTED-HEADER "the vendor's header"))
      (doseq [body [42 2.5 true false]
              :let [[sdk sent] (make-client)]]
        (ok! (direct sdk "POST" body))
        (t/is-eq (:body (first @sent)) (str body) "the body's text as sent")
        (verify (first @sent))))]

   ["the signing primitive meets RFC 4231 test case 2"
    (fn []
      (doseq [[digest expected] RFC4231]
        (t/is-eq (hex (features/hmac-mac digest (.getBytes "Jefe" "UTF-8")
                                         (.getBytes "what do ya want for nothing?" "UTF-8")))
                 expected digest)))]

   ["a redirect on the same origin is signed afresh for its own path"
    (fn []
      (scheme!)
      (serving (fn [^com.sun.net.httpserver.HttpExchange ex]
                 (if (= "/first" (.getPath (.getRequestURI ex)))
                   (do (.set (.getResponseHeaders ex) "location" "/second")
                       (.sendResponseHeaders ex 307 -1))
                   (answer-ok ex)))
               (fn [sdk seen]
                 (ok! (client/direct sdk (vs/jm "method" "GET" "path" "/first")))
                 (t/is-eq (mapv #(.getPath (java.net.URI. ^String (:url %))) @seen) ["/first" "/second"]
                          "each path requested")
                 (t/is-true (not= (verify (first @seen)) (verify (second @seen))) "one nonce per request")
                 (t/is-eq (counts sdk) [2 0] "signed twice"))))]

   ;; A plain request and a transfer take the loop's two hop rules.
   ["a redirect chain that has left its first origin is never signed again"
    (fn []
      (scheme!)
      (doseq [[how ctrl] [["sent plainly" (vs/jm)]
                          ["as a read transfer" (vs/jm "transfer" (vs/jm "direction" "read"))]]]
        (let [seen (atom [])
              away (promise)
              path (fn [^com.sun.net.httpserver.HttpExchange ex] (.getPath (.getRequestURI ex)))
              [^com.sun.net.httpserver.HttpServer home-http home]
              (listening seen (fn [ex] (if (= "/first" (path ex)) (redirect ex (str @away "/second")) (answer-ok ex))))
              [^com.sun.net.httpserver.HttpServer away-http away-base]
              (listening seen (fn [ex] (redirect ex (if (= "/second" (path ex)) "/third" (str home "/fourth")))))]
          (deliver away away-base)
          (try
            (let [sdk (live-client home)]
              (ok! (client/direct sdk (vs/jm "method" "GET" "path" "/first" "ctrl" ctrl)) how)
              (t/is-eq (mapv :url @seen)
                       [(str home "/first") (str away-base "/second") (str away-base "/third") (str home "/fourth")]
                       (str how ": each request, in order"))
              (verify (first @seen))
              (doseq [req (rest @seen)]
                (t/is-false (contains? (:headers req) "authorization") (str how ": " (:url req) " was signed")))
              (t/is-eq (counts sdk) [1 0] (str how ": signed once")))
            (finally (.stop home-http 0) (.stop away-http 0))))))]

   ;; A request to another origin goes bare: neither it nor a hop of it is
   ;; signed, and the credential it states goes as stated.
   ["a bare request is never signed, nor is a hop of it"
    (fn []
      (scheme!)
      (let [away-seen (atom [])
            [^com.sun.net.httpserver.HttpServer away-http away]
            (listening away-seen (fn [^com.sun.net.httpserver.HttpExchange ex]
                                   (if (= "/hop" (.getPath (.getRequestURI ex))) (redirect ex "/landed") (answer-ok ex))))]
        (try
          (serving answer-ok
                   (fn [sdk seen]
                     (let [ctx (core/make-context (vs/jm "opname" "load") (core/client-root-ctx sdk))
                           [res err] (core/bare-request ctx (str away "/hop")
                                                        (vs/jm "headers" (vs/jm "Authorization" "Token STATED")))]
                       (t/is-nil err "error")
                       (t/is-eq (vs/getprop res "status") 200 "status")
                       (t/is-eq (mapv #(.getPath (java.net.URI. ^String (:url %))) @away-seen) ["/hop" "/landed"]
                                "each path requested")
                       (doseq [req @away-seen]
                         (t/is-eq (get (:headers req) "authorization") "Token STATED" (str (:url req) " was signed")))
                       (t/is-eq (counts sdk) [0 0] "neither signed nor refused")
                       (ok! (client/direct sdk (vs/jm "method" "GET" "path" "/own")))
                       (verify (first @seen))
                       (t/is-eq (counts sdk) [1 0] "the API's own request is signed"))))
          (finally (.stop away-http 0)))))]

   ;; A hop to a server the request's point declares stays on the API's
   ;; origins, so it is signed again.
   ["a hop to a server the point declares is signed again"
    (fn []
      (scheme!)
      (let [away-seen (atom [])
            [^com.sun.net.httpserver.HttpServer away-http away] (listening away-seen answer-ok)]
        (try
          (serving (fn [ex] (redirect ex (str away "/landed")))
                   (fn [sdk seen]
                     (let [[res err] (pointed sdk away "/up")]
                       (t/is-nil err "error")
                       (t/is-eq (vs/getprop res "status") 200 "status")
                       (t/is-eq (count @away-seen) 1 "one hop")
                       (t/is-true (not= (verify (first @seen)) (verify (first @away-seen)))
                                  "the hop to a declared server kept the first signature")
                       (t/is-eq (counts sdk) [2 0] "signed twice"))))
          (finally (.stop away-http 0)))))]

   ;; Once a chain leaves the API's origins no later hop is signed, one back on
   ;; the API included.
   ["a hop after the chain left the API is never signed"
    (fn []
      (scheme!)
      (let [home (atom nil)
            away-seen (atom [])
            [^com.sun.net.httpserver.HttpServer away-http away]
            (listening away-seen (fn [ex] (redirect ex (str @home "/home"))))
            shown (fn [where seen]
                    (mapv #(str where " " (.getPath (java.net.URI. ^String (:url %)))
                                (if (get (:headers %) "authorization") " signed" " -"))
                          seen))]
        (try
          (serving (fn [^com.sun.net.httpserver.HttpExchange ex]
                     (if (= "/away-back" (.getPath (.getRequestURI ex)))
                       (redirect ex (str (str/replace away "127.0.0.1" "localhost") "/back"))
                       (answer-ok ex)))
                   (fn [sdk seen]
                     (reset! home (base-of sdk))
                     (let [[res err] (pointed sdk away "/away-back")]
                       (t/is-nil err "error")
                       (t/is-eq (vs/getprop res "status") 200 "status")
                       (t/is-eq (counts sdk) [1 0] "signed once")
                       (t/is-eq (into (shown "home" @seen) (shown "away" @away-seen))
                                ["home /away-back signed" "home /home -" "away /back -"] "each hop"))))
          (finally (.stop away-http 0)))))]

   ;; java.net.http adds no Content-Type of its own, so an untyped body is
   ;; signed and sent untyped.
   ["an untyped body is signed with the type it is sent with"
    (fn []
      (scheme!)
      (serving answer-ok
               (fn [sdk seen]
                 (signing-as sdk (assoc VENDOR-FORMAT "sign" ["" "method" " " "path" "\n" "contenttype" "\n"
                                                              "nonce" "\n" "timestamp" ""]))
                 ;; The request reaches the signer untyped, whatever this SDK's default headers say.
                 (let [utility (core/client-utility sdk)
                       signing (core/oget utility :fetcher)]
                   (core/oset! utility :fetcher
                               (fn [ctx url fd]
                                 (let [headers (vs/jm)
                                       out (java.util.LinkedHashMap. ^java.util.Map fd)]
                                   (doseq [[k v] (vs/getprop fd "headers")]
                                     (when-not (= "content-type" (core/lower (str k)))
                                       (.put ^java.util.Map headers k v)))
                                   (.put out "headers" headers)
                                   (signing ctx url out)))))
                 (ok! (client/direct sdk (vs/jm "method" "POST" "path" PATH "body" POSTED-BODY)))
                 (let [sent (first @seen)
                       [_ nonce timestamp response]
                       (re-find #"nonce=\"([^\"]*)\", timestamp=\"([^\"]*)\", response=\"([^\"]*)\""
                                (str (get (:headers sent) "authorization")))]
                   (t/is-eq (:body sent) POSTED-BODY "the body as sent")
                   (t/is-nil (get (:headers sent) "content-type") "sent untyped")
                   (t/is-eq response
                            (hex (features/hmac-mac "sha256" (.getBytes ^String SECRET "UTF-8")
                                                    (.getBytes (str "POST " PATH "\n\n" nonce "\n" timestamp)
                                                               "UTF-8")))
                            "signed untyped")))))]

   ["a hex key signs as the bytes it spells"
    (fn []
      (scheme!)
      (let [headers (for [[secret decode] [["Jefe" "utf8"] ["4a656665" "hex"]]]
                      (let [[sdk sent] (make-client :secret secret)]
                        (signing-as sdk (assoc VENDOR-FORMAT "decode" decode))
                        (ok! (direct sdk "GET"))
                        (t/is-eq (counts sdk) [1 0] (str "signed once, " decode))
                        (verify (first @sent) "Jefe")
                        (get (:headers (first @sent)) "authorization")))]
        (t/is-eq (first (doall headers)) (second headers) "one signature for both")))]

   ["a retry is signed afresh, wherever hmac is activated"
    (fn []
      (scheme!)
      (need! "retry")
      (let [retry (named "retry" "delay" (vs/jm "min" 1) "jitter" false)
            hmac (named "hmac")]
        (doseq [feature [(vs/jt hmac retry) (vs/jt retry hmac)]]
          (let [[sdk sent] (make-client :feature feature :statuses [503 200] :seam ["now" NOW])]
            (ok! (direct sdk "GET"))
            (t/is-eq (count @sent) 2 "two attempts")
            (t/is-true (not= (sig (first @sent)) (sig (second @sent))) "one signature per attempt")
            (when VENDOR (t/is-true (not= (verify (first @sent)) (verify (second @sent))) "one nonce per attempt"))
            (t/is-eq (counts sdk) [2 0] "signed twice")))))]

   ["a retried write keeps its idempotency key and is signed afresh"
    (fn []
      (scheme!)
      (need! "retry")
      (need! "idempotency")
      (let [write (usable-op ["create" "update" "remove"])]
        (when-not write (skip! "no write of this SDK completes against a plain 200"))
        (let [[sdk sent] (make-client :statuses [503 200] :seam ["now" NOW]
                                      :feature (vs/jt (named "idempotency")
                                                      (named "retry" "delay" (vs/jm "min" 1) "jitter" false)
                                                      (named "hmac")))]
          (call sdk write)
          (t/is-eq (count @sent) 2 "two attempts")
          (let [k (fn [req] (get (:headers req) "Idempotency-Key"))]
            (t/is-true (and (string? (k (first @sent))) (= (k (first @sent)) (k (second @sent)))) "one key for both"))
          (t/is-true (not= (sig (first @sent)) (sig (second @sent))) "one signature per attempt"))))]

   ["a response served from the cache is never signed"
    (fn []
      (scheme!)
      (need! "cache")
      (let [[sdk sent] (make-client :feature (vs/jt (named "cache" "ttl" 10000) (named "hmac")))]
        (direct sdk "GET")
        (direct sdk "GET")
        (t/is-eq (count @sent) 1 "one request")
        (t/is-eq (counts sdk) [1 0] "signed once")))]

   ["a stream body is refused, naming it, before it is sent"
    (fn []
      (scheme!)
      (when-not HASHES (skip! "this SDK's hmac scheme does not hash the body"))
      (let [[sdk sent] (make-client)
            res (direct sdk "POST" (java.io.ByteArrayInputStream. (byte-array [1 2 3])))
            err (vs/getprop res "err")]
        (t/is-false (true? (vs/getprop res "ok")) "refused")
        (t/is-eq (core/err-code err) "hmac_body" "the refusal's code")
        (t/is-true (str/includes? (str (core/err-msg err)) "a stream body") (str (core/err-msg err)))
        (t/is-eq (count @sent) 0 "nothing sent")
        (t/is-eq (counts sdk) [0 1] "refused once")))]

   ["the time and nonce options are read in test mode only"
    (fn []
      (scheme!)
      (let [[a asent] (make-client)
            [b bsent] (make-client)]
        (direct a "GET")
        (direct b "GET")
        (t/is-eq (sig (first @asent)) (sig (first @bsent)) "the seam's signature")
        (let [[live lsent] (make-client :test false)]
          (direct live "GET")
          (t/is-true (not= (sig (first @asent)) (sig (first @lsent))) "a live signature is not the seam's")
          (t/is-false (str/includes? (str (sig (first @lsent))) NONCE) "a live nonce is not the seam's"))))]

   ["a test client without its credentials is sent unsigned"
    (fn []
      (scheme!)
      (let [[sdk sent] (make-client :apikey "" :secret "")]
        (ok! (direct sdk "GET"))
        (t/is-nil (sig (first @sent)) "unsigned")
        (t/is-eq (counts sdk) [0 0] "neither signed nor refused")))]

   ;; Switched off by name: an empty map keeps a model default that turns it on.
   ;; Where the project requires the credential the client is refused; else it
   ;; sends the request unsigned, and the refusal names the feature.
   ["a live client of the scheme without the feature is refused only where its credential is required"
    (fn []
      (scheme!)
      (let [off (vs/jm "hmac" (vs/jm "active" false))]
        (if REQUIRED
          (let [thrown (try (make-client :test false :feature off) nil (catch Throwable e e))
                err (when thrown (core/ex->sdk thrown))]
            (t/is-some err "the client was refused")
            (t/is-true (re-find #"hmac_inactive|signs every request" (str (core/err-code err) " " (core/err-msg err)))
                       (str (core/err-msg err))))
          (let [[sdk sent] (make-client :test false :feature off :statuses [401])
                point (vs/jm "parts" (java.util.ArrayList.) "args" (vs/jm "params" (java.util.ArrayList.))
                             "params" (java.util.ArrayList.) "alias" (vs/jm) "transform" (vs/jm))
                utility (client/get-utility sdk)
                ctx ((get (deref utility) :make-context) (vs/jm "opname" "list" "point" point)
                                                         (client/get-root-ctx sdk))]
            (doseq [step [:make-spec :make-request :make-response]]
              (let [[_ err] ((get (deref utility) step) ctx)]
                (when (some? err) (throw (ex-info (str (name step) ": " (core/err-msg err)) {})))))
            (let [result (core/oget ctx :result)
                  said (str (core/err-msg (core/oget result :err)))]
              (t/is-eq (count @sent) 1 "one request")
              (t/is-nil (sig (first @sent)) "unsigned")
              (t/is-eq (core/oget result :status) 401 said)
              (t/is-true (str/ends-with? said ": the hmac feature is not active") said))
            (println "hmac: a client without the feature constructed and its 401 named the feature")))))]

   ["neither a credential nor a signature reaches a diagnostic"
    (fn []
      (scheme!)
      (let [canary ["CANARY-ID-r4t7y1u3i9" "CANARY-SECRET-o2p5a8s1d4"]
            forms (mapcat (fn [v] [v (.encodeToString (java.util.Base64/getEncoder) (.getBytes ^String v "UTF-8"))
                                   (java.net.URLEncoder/encode ^String v "UTF-8")])
                          canary)
            records (atom [])
            sink (fn [rec] (swap! records conj rec) nil)
            feature (hmac-on)
            on (fn [name & kvs] (when (feature/feature-present? name)
                                  (.put ^java.util.Map feature name (apply vs/jm "active" true kvs))))]
        (on "log" "logger" sink)
        (on "debug" "trace" true "sink" sink)
        (on "audit" "sink" sink)
        (on "telemetry" "exporter" sink)
        ;; Each call is answered once with success and once with a failure.
        (let [op (usable-op)
              [sdk sent] (make-client :apikey (first canary) :secret (second canary) :feature feature
                                      :statuses [200 401 200 401])
              results (atom [])]
          (doseq [target (if op [op op] [])]
            (swap! results conj (try (call sdk target) (catch Throwable e e))))
          (doseq [body [nil POSTED-BODY]]
            (let [res (direct sdk (if body "POST" "GET") body)]
              (swap! results conj res (vs/getprop res "err"))))
          (println (str "hmac: swept " (if op 2 0) " operation call(s), 2 direct call(s)"))
          (t/is-true (and (seq @sent) (every? #(string? (sig %)) @sent)) "every request is signed")
          (when (and op (< 1 (count feature)))
            (t/is-true (seq @records) "the diagnostics recorded the calls they are swept for"))
          ;; The context an error carries stays out of every serialiser, so it is not read here.
          ;; Never a raw print of a result: an entity reaches the client, and
          ;; the client its root context.
          (let [text (fn text [v]
                       (cond (core/sdk-error? v) (str (core/err-code v) " " (core/err-msg v) " "
                                                      (pr-str (select-keys v [:code :status :spec :result])))
                             (instance? Throwable v) (str (.getMessage ^Throwable v) " "
                                                          (when-let [e (core/ex->sdk v)] (text e)))
                             (string? v) v
                             (instance? java.util.Map v) (str/join " " (map (fn [[k x]] (str k " " (text x))) (seq v)))
                             (or (sequential? v) (instance? java.util.List v)) (str/join " " (map text v))
                             :else (try (vs/jsonify v) (catch Throwable _ ""))))
                swept (str/join "\n" (concat (map text (concat @records @results)) [(pr-str sdk)]))]
            (doseq [value (concat forms (map #(str (sig %)) @sent))]
              (t/is-false (str/includes? swept value) (str "emitted: " value)))))))]])

(defn run [rec]
  (doseq [[name check] CHECKS]
    (try (check) (rec (str "hmac: " name) true nil)
         (catch Throwable e
           (if (::skip (ex-data e))
             (println (str "SKIP hmac: " name ": " (.getMessage e)))
             (rec (str "hmac: " name) false (or (.getMessage e) (str e))))))))
