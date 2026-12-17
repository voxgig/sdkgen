;; The origin rule: the API's credentials go only to the API's origins, and a
;; bare request to any other carries nothing of the client's. Through the
;; client's own fetcher, against two listeners. No check names an entity of
;; this SDK's model.
(ns sdk.test.origin
  (:require [clojure.string :as str]
            [sdk.client :as client]
            [sdk.core :as core]
            [sdk.testutil :as t]
            [voxgig.struct :as vs]))

(def ^:private KEY "APIKEY-canary-k4f8w2")
(def ^:private BEARER "BEARER-canary-b7d2x5")
(def ^:private OPT "OPTION-canary-o5h3j7")
(def ^:private COOKIE "COOKIE-canary-c2m8l6")
(def ^:private STATED "STATED-canary-l1k5m3")

(def ^:private arrivals (atom []))

;; The API's listener and another, which one name declares as a server and
;; another names as a different host.
(def ^:private apibase (atom nil))
(def ^:private declared (atom nil))
(def ^:private otherhost (atom nil))

(defn- answer [^com.sun.net.httpserver.HttpExchange ex where path]
  (let [location (if (= "api" where)
                   (get {"/up" (str @declared "/landed") "/up-other" (str @otherhost "/landed")} path)
                   (get {"/hop" (str @otherhost "/landed") "/hop-same" "/landed"} path))]
    (if location
      (do (.set (.getResponseHeaders ex) "location" location)
          (.sendResponseHeaders ex (if (= "api" where) 307 302) -1))
      (let [out (.getBytes "{}" "UTF-8")
            head (= "HEAD" (.getRequestMethod ex))]
        (.set (.getResponseHeaders ex) "content-type" "application/json")
        (.sendResponseHeaders ex (if (= "/denied" path) 403 200) (if head -1 (alength out)))
        (when-not head
          (with-open [o (.getResponseBody ex)] (.write o out)))))))

(defn- listener ^com.sun.net.httpserver.HttpServer [where]
  (let [http (com.sun.net.httpserver.HttpServer/create (java.net.InetSocketAddress. "127.0.0.1" 0) 0)]
    (.createContext http "/"
                    (reify com.sun.net.httpserver.HttpHandler
                      (handle [_ ex]
                        (let [hs (.getRequestHeaders ex)
                              headers (into {} (map (fn [k] [(str/lower-case k) (str/join ", " (.get hs k))])
                                                    (.keySet hs)))
                              path (.getPath (.getRequestURI ex))]
                          (swap! arrivals conj {:where where :host (get headers "host")
                                                :method (.getRequestMethod ex) :path path :headers headers
                                                :body (String. (.readAllBytes (.getRequestBody ex)) "UTF-8")})
                          (answer ex where path)
                          (.close ex)))))
    (.start http)
    http))

(defn- at [where] (filterv #(= where (:where %)) @arrivals))

;; A live client of the API listener, its credential placed where this SDK
;; places one, beside a header and a cookie set as options.
(defn- client-of [& extra]
  (let [opts (vs/jm "base" @apibase "apikey" KEY
                    "headers" (vs/jm "x-opt" OPT "cookie" (str "sid=" COOKIE)))]
    (doseq [[k v] (partition 2 extra)] (.put ^java.util.Map opts k v))
    (client/make-sdk (t/at-path (or (t/keyed opts) (t/signed opts))))))

(defn- ctx-of [sdk point]
  (core/make-context (if point (vs/jm "opname" "load" "point" point) (vs/jm "opname" "load"))
                     (core/client-root-ctx sdk)))

(defn- status [[res _]] (vs/getprop res "status"))

(defn- stated [] (vs/jm "Content-Type" "application/octet-stream" "Range" "bytes=0-9"))

(defn- refusal [[res err] what]
  (t/is-nil res (str what ": answered"))
  (t/is-eq (core/err-code err) "binary_link_refused" what)
  err)

(defn- servers [& urls] (vs/jm "servers" (apply vs/jt (map #(vs/jm "url" %) urls))))

(defn- api-origin-checks []
  [["the base, a server the point declares and a link's origin are the API's"
    (fn []
      (let [sdk (client/test-sdk nil (t/at-path (vs/jm "base" "https://api.example.test/v1")))
            none (ctx-of sdk nil)]
        (doseq [url ["https://api.example.test/v2/x" "https://API.example.test"
                     "https://api.example.test:443/x" "HTTPS://api.example.test/v1/a?b=c#d"]]
          (t/is-true (core/api-origin none url) url))
        (t/is-true (core/api-origin (ctx-of sdk (servers "https://upload.example.test/api/2.0"
                                                         "https://{region}.example.test"))
                                    "https://upload.example.test/v1/x")
                   "a server the point declares")
        (t/is-true (core/api-origin none "https://files.example.test/a/b"
                                    (vs/jm "origins" (vs/jt "https://files.example.test")))
                   "an origin the link declares")))]

   ["another point's server, another host and an unreadable URL are not"
    (fn []
      (let [sdk (client/test-sdk nil (t/at-path (vs/jm "base" "https://api.example.test/v1")))
            none (ctx-of sdk nil)
            pointed (ctx-of sdk (servers "https://upload.example.test/api/2.0" "https://{region}.example.test"))
            local (client/test-sdk nil (t/at-path (vs/jm "base" @declared)))]
        (doseq [url ["http://api.example.test/v1/x" "https://api.example.test:8443/v1/x"
                     "https://upload.example.test/v1/x" "https://example.test/v1"
                     "https://api.example.test.evil.test/v1" "https://user:pw@api.example.test.evil.test/"
                     "//api.example.test/x" "/v1/x" "v1/x" "" "not a url" "file:///etc/passwd" 42 nil]]
          (t/is-false (core/api-origin none url) (pr-str url)))
        (t/is-false (core/api-origin (ctx-of sdk (servers)) "https://upload.example.test/v1/x")
                    "another point's server")
        (t/is-false (core/api-origin pointed "http://upload.example.test/v1/x") "another scheme")
        (t/is-false (core/api-origin pointed "https://eu.example.test/x") "a server still naming a variable")
        (t/is-false (core/api-origin none "https://files.example.test/a" (vs/jm "origins" (vs/jt)))
                    "a link that declares none")
        (t/is-false (core/api-origin none "https://files.example.test:444/a"
                                     (vs/jm "origins" (vs/jt "https://files.example.test")))
                    "another port than the link's")
        (t/is-true (core/api-origin (ctx-of local nil) (str @declared "/x")) "the local base")
        (t/is-false (core/api-origin (ctx-of local nil) (str @otherhost "/x"))
                    "127.0.0.1 and localhost are two origins")))]])

;; A test-only wrapper beneath every feature, through options.utility: it
;; changes what reaches the base transport, which a recording system.fetch
;; stands in for the network beneath.
(defn- wrapped [change sent]
  (let [recorder (fn [url fetchdef]
                   (let [headers (vs/getprop fetchdef "headers")]
                     (swap! sent conj [url (into {} (map (fn [[k v]] [k v]) (vs/items headers)))]))
                   [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm "content-type" "application/json")
                           "json" (fn [] (vs/jm)))
                    nil])
        wrapper (fn [ctx url fetchdef] (core/u-fetcher ctx url (change fetchdef)))]
    (client/make-sdk (t/at-path (vs/jm "base" @apibase "apikey" KEY "auth" nil
                                       "system" (vs/jm "fetch" recorder)
                                       "utility" (vs/jm "fetcher" wrapper))))))

(defn- headed [fetchdef headers]
  (doto (java.util.LinkedHashMap. ^java.util.Map fetchdef) (.put "headers" headers)))

(defn- plus [fetchdef name value]
  (headed fetchdef (doto (java.util.LinkedHashMap. ^java.util.Map (vs/getprop fetchdef "headers"))
                     (.put name value))))

(defn- api-headers []
  (vs/jm "authorization" (str "Bearer " BEARER) "x-api-key" KEY "cookie" (str "sid=" COOKIE) "x-opt" OPT))

(defn- bare-checks []
  [["a bare request to another origin is sent nothing of the client's"
    (fn []
      (reset! arrivals [])
      (let [sdk (client-of)
            ctx (ctx-of sdk nil)
            ;; The control: the API is sent the options' header and cookie,
            ;; and the credential where this SDK places one.
            prepared (client/prepare sdk (vs/jm "path" "/ok"))
            placed (filterv #(and (string? %) (core/ucall ctx :clean-secret "x-probe" %))
                            (map second (vs/items (vs/getprop prepared "headers"))))
            canaries (concat [KEY OPT COOKIE] placed)]
        (t/is-eq (status ((core/uget ctx :fetcher) ctx (vs/getprop prepared "url") prepared)) 200 "the API")
        (let [control (:headers (first (at "api")))]
          (t/is-eq (get control "x-opt") OPT "the API was sent the headers option")
          (t/is-true (str/includes? (str (get control "cookie")) COOKIE) "the API was sent the cookie")
          (doseq [canary placed]
            (t/is-true (some #(= canary %) (vals control)) (str "the API was not sent " canary))))

        (doseq [method ["GET" "HEAD" "PUT"]]
          (let [spec (vs/jm "method" method "headers" (stated))]
            (when (= "PUT" method) (.put ^java.util.Map spec "body" "BYTES"))
            (t/is-eq (status (core/bare-request ctx (str @declared "/denied") spec)) 403 method)))

        (let [away (at "other")]
          (t/is-eq (count away) 3 "each request reached the other origin")
          (doseq [a away
                  :let [h (:headers a) m (:method a)]]
            (t/is-eq (get h "content-type") "application/octet-stream" m)
            (t/is-eq (get h "range") "bytes=0-9" m)
            (t/is-true (not= "PROJECTUSERAGENT" (get h "user-agent")) (str m ": the SDK's user agent"))
            (doseq [name ["authorization" "cookie" "x-opt" "x-api-key"]]
              (t/is-nil (get h name) (str m " " name)))
            (doseq [canary canaries]
              (t/is-false (or (str/includes? (pr-str h) canary) (str/includes? (:path a) canary))
                          (str m " carries " canary)))))))]

   ["a credential the link states is sent as stated and masked from then on"
    (fn []
      (reset! arrivals [])
      (let [ctx (ctx-of (client-of "auth" nil) nil)]
        (t/is-false (core/ucall ctx :clean-secret "x-note" (str "Token " STATED)) "a secret before it is stated")
        (t/is-eq (status (core/bare-request ctx (str @declared "/landed")
                                            (vs/jm "method" "GET"
                                                   "headers" (vs/jm "authorization" (str "Token " STATED)
                                                                    "x-amz-meta-note" "kept"))))
                 200 "the other origin")
        (let [h (:headers (first (at "other")))]
          (t/is-eq (get h "authorization") (str "Token " STATED) "the stated credential")
          (t/is-eq (get h "x-amz-meta-note") "kept" "a stated header"))
        (t/is-true (core/ucall ctx :clean-secret "x-note" (str "Token " STATED)) "masked once stated")
        (t/is-false (str/includes? (str (core/ucall ctx :clean (vs/jm "note" (str "the token is " STATED)))) STATED)
                    "a cleaned copy carries the stated token")))]

   ["a redirected bare request keeps its credential on its own origin"
    (fn []
      (reset! arrivals [])
      (let [ctx (ctx-of (client-of "auth" nil) nil)]
        (doseq [path ["/hop-same" "/hop"]]
          (t/is-eq (status (core/bare-request ctx (str @declared path)
                                              (vs/jm "method" "GET"
                                                     "headers" (vs/jm "authorization" (str "Token " STATED)))))
                   200 path))
        (let [one (subs @declared 7)
              two (subs @otherhost 7)]
          (doseq [a (at "other")]
            (t/is-true (not= "PROJECTUSERAGENT" (get (:headers a) "user-agent")) (str (:path a) ": the SDK's user agent")))
          (t/is-eq (mapv #(str (:host %) (:path %) " " (get (:headers %) "authorization" "-")) (at "other"))
                   [(str one "/hop-same Token " STATED) (str one "/landed Token " STATED)
                    (str one "/hop Token " STATED) (str two "/landed -")]
                   "each hop"))))]

   ["a stream body reaches another origin with its bytes"
    (fn []
      (reset! arrivals [])
      (let [ctx (ctx-of (client-of "auth" nil) nil)]
        (t/is-eq (status (core/bare-request ctx (str @declared "/landed")
                                            (vs/jm "method" "PUT"
                                                   "headers" (vs/jm "content-type" "application/octet-stream")
                                                   "body" (java.io.ByteArrayInputStream.
                                                           (.getBytes "STREAMED-BYTES" "UTF-8")))))
                 200 "the other origin")
        (t/is-eq (count (at "other")) 1 "one request")
        (t/is-true (not= "PROJECTUSERAGENT" (get (:headers (first (at "other"))) "user-agent")) "the SDK's user agent")
        (t/is-eq (:body (first (at "other"))) "STREAMED-BYTES" "the bytes")))]

   ;; The transport reads a map's names in sorted order, so a lower-case name,
   ;; which every bare request's are, is the spelling it sends: a respelling
   ;; changes what it sends only where it replaces that name.
   ["a wrapper that adds, changes or respells a header fails a bare request"
    (fn []
      (doseq [[label change] [["x-added" #(plus % "x-added" "added-value")]
                              ["x-added " (fn [fd] (.put ^java.util.Map (vs/getprop fd "headers") "X-Added" "added-value") fd)]
                              ["range" #(plus % "range" "bytes=0-99999")]
                              ["range " #(plus % "range" nil)]
                              ["authorization" (fn [fd]
                                                 (headed fd (doto (java.util.LinkedHashMap. ^java.util.Map (vs/getprop fd "headers"))
                                                              (.remove "authorization")
                                                              (.put "Authorization" (str "Bearer " BEARER)))))]]]
        (let [name (str/trim label)
              sent (atom [])
              ctx (ctx-of (wrapped change sent) nil)]
          (doseq [method ["GET" "HEAD" "PUT"]]
            (let [spec (vs/jm "method" method
                              "headers" (doto (stated) (.put "authorization" (str "Token " STATED))))]
              (when (= "PUT" method) (.put ^java.util.Map spec "body" "BYTES"))
              (let [err (refusal (core/bare-request ctx (str @declared "/landed") spec) (str label method))
                    msg (str (core/err-msg err))]
                (t/is-true (str/includes? msg name) msg)
                (doseq [value ["added-value" "99999" BEARER STATED]]
                  (t/is-false (str/includes? msg value) msg)))))
          (t/is-eq @sent [] (str label ": a refused request was sent"))
          ((core/uget ctx :fetcher) ctx (str @apibase "/ok") (vs/jm "method" "GET" "headers" (vs/jm "x-opt" OPT)))
          (t/is-eq (mapv first @sent) [(str @apibase "/ok")] (str label ": the API request")))))]

   ["headers handed on in another carrier are read or refused"
    (fn []
      (let [given {"content-type" "application/octet-stream" "range" "bytes=0-9"}
            bearer (str "Bearer " BEARER)
            refused {"a hash map" #(doto (java.util.HashMap. ^java.util.Map %) (.put "authorization" bearer))
                     "a persistent map" #(assoc (into {} %) "authorization" bearer)
                     "a list of pairs" (fn [_] (vs/jt (vs/jt "authorization" bearer)))
                     "text" (fn [_] (str "authorization: " bearer))
                     "a value that is not text" #(doto (java.util.LinkedHashMap. ^java.util.Map %)
                                                   (.put "authorization" (vs/jt bearer)))}
            ;; Neither reaches the transport: it reads no value under a
            ;; keyword, and the lower-case spelling after a respelling.
            read {"a keyword name" #(assoc (into {} %) :authorization bearer)
                  "a respelling beside the name" #(doto (java.util.LinkedHashMap. ^java.util.Map %)
                                                    (.put "Range" "bytes=0-99999"))}
            send (fn [carrier sent]
                   (core/bare-request (ctx-of (wrapped #(headed % (carrier (vs/getprop % "headers"))) sent) nil)
                                      (str @declared "/landed") (vs/jm "method" "GET" "headers" (stated))))]
        (doseq [[label carrier] refused]
          (let [sent (atom [])
                err (refusal (send carrier sent) label)
                msg (str (core/err-msg err))]
            (t/is-false (str/includes? msg BEARER) msg)
            (t/is-true (or (str/includes? msg "authorization") (str/includes? msg "cannot be read"))
                       (str label ": " msg))
            (t/is-eq @sent [] (str label ": a refused request was sent"))))
        (doseq [[label carrier] read]
          (let [sent (atom [])
                [res err] (send carrier sent)]
            (t/is-nil err (str label ": refused"))
            (t/is-eq (vs/getprop res "status") 200 label)
            (t/is-eq (mapv second @sent) [given] (str label ": what was sent"))))))]])

(defn- redirect-checks []
  [["a hop to the server the point declares keeps the credential"
    (fn []
      (reset! arrivals [])
      (let [ctx (ctx-of (client-of "auth" nil) (servers (str @declared "/api/2.0")))]
        (t/is-eq (status ((core/uget ctx :fetcher) ctx (str @apibase "/up")
                          (vs/jm "method" "GET" "headers" (api-headers))))
                 200 "the declared server")
        (let [landed (at "other")
              h (:headers (first landed))]
          (t/is-eq (count landed) 1 "one hop")
          (t/is-eq (:host (first landed)) (subs @declared 7) "the declared server's name")
          (t/is-eq (get h "authorization") (str "Bearer " BEARER) "authorization")
          (t/is-eq (get h "x-api-key") KEY "x-api-key")
          (t/is-eq (get h "cookie") (str "sid=" COOKIE) "cookie")
          (t/is-eq (get h "x-opt") OPT "x-opt"))))]

   ["the same path at another host, or from a point that declares no server, carries none"
    (fn []
      (doseq [[path point] [["/up-other" (servers (str @declared "/api/2.0"))] ["/up" (vs/jm)] ["/up" nil]]]
        (reset! arrivals [])
        (let [ctx (ctx-of (client-of "auth" nil) point)]
          (t/is-eq (status ((core/uget ctx :fetcher) ctx (str @apibase path)
                            (vs/jm "method" "GET" "headers" (api-headers))))
                   200 path)
          (let [landed (at "other")
                h (:headers (first landed))]
            (t/is-eq (count landed) 1 path)
            (doseq [name ["authorization" "x-api-key" "cookie"]]
              (t/is-nil (get h name) (str path ": " name)))
            (t/is-eq (get h "x-opt") OPT path)))))]])

(defn run [rec]
  (let [api (listener "api")
        other (listener "other")
        port (fn [^com.sun.net.httpserver.HttpServer http] (.getPort (.getAddress http)))]
    (reset! apibase (str "http://127.0.0.1:" (port api)))
    (reset! declared (str "http://127.0.0.1:" (port other)))
    (reset! otherhost (str "http://localhost:" (port other)))
    (try
      (doseq [[name check] (concat (api-origin-checks) (bare-checks) (redirect-checks))]
        (t/run-check rec (str "origin: " name) check))
      (finally
        (.stop api 0)
        (.stop other 0)))))
