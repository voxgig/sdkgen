;; The origin rule: the API's credentials go only to the API's origins, and a
;; bare request to any other carries nothing of the client's. Through the
;; client's own fetcher, against two listeners. No check names an entity of
;; this SDK's model.
(ns sdk.test.origin
  (:require [clojure.string :as str]
            [sdk.client :as client]
            [sdk.core :as core]
            [sdk.test.clean :as clean]
            [sdk.testutil :as t]
            [voxgig.struct :as vs]))

(def ^:private KEY "APIKEY-canary-k4f8w2")
(def ^:private BEARER "BEARER-canary-b7d2x5")
(def ^:private OPT "OPTION-canary-o5h3j7")
(def ^:private COOKIE "COOKIE-canary-c2m8l6")
(def ^:private STATED "STATED-canary-l1k5m3")
(def ^:private SECRET "SECRET-canary-s9p4v1")
(def ^:private CAPSIG "CAPSIG-p9o8i7u6y5")
(def ^:private CAPKEY "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request")
(def ^:private CAPTOKEN "captok-7")
;; As a store signs a download, plain values beside the secret ones.
(def ^:private SIGNED
  (str "/file?X-Amz-Algorithm=HMAC-SHA256&X-Amz-Credential=" (vs/escurl CAPKEY)
       "&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Security-Token=" CAPTOKEN
       "&X-Amz-Signature=" CAPSIG "&response-content-type=application%2Foctet-stream"
       "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav"))
;; Under a name no scheme places its credential in.
(def ^:private CRUMB (str "origin-probe=" COOKIE))

(def ^:private arrivals (atom []))

;; The API's listener and another, which one name declares as a server and
;; another names as a different host.
(def ^:private apibase (atom nil))
(def ^:private declared (atom nil))
(def ^:private otherhost (atom nil))

(defn- answer [^com.sun.net.httpserver.HttpExchange ex where path route]
  (let [location (if (= "api" where)
                   ;; An operation's path is the SDK's own, so a call names its redirect in a header.
                   (cond (or (= "/up" path) (= "declared" route)) (str @declared "/landed")
                         (or (= "/up-other" path) (= "elsewhere" route)) (str @otherhost "/landed")
                         (= "/signed" path) (str @otherhost SIGNED))
                   (get {"/hop" (str @otherhost "/landed") "/hop-same" "/landed"} path))]
    (if location
      (do (.set (.getResponseHeaders ex) "location" location)
          (.sendResponseHeaders ex (if (= "api" where) 307 302) -1))
      (let [out (.getBytes "{}" "UTF-8")
            head (= "HEAD" (.getRequestMethod ex))]
        (.set (.getResponseHeaders ex) "content-type" "application/json")
        (when (= "/created" path) (.set (.getResponseHeaders ex) "location" (str @otherhost SIGNED)))
        (.sendResponseHeaders ex (get {"/denied" 403 "/created" 201} path 200) (if head -1 (alength out)))
        (when-not head
          (with-open [o (.getResponseBody ex)] (.write o out)))))))

(defn- listener ^com.sun.net.httpserver.HttpServer [where]
  (let [http (com.sun.net.httpserver.HttpServer/create (java.net.InetSocketAddress. "127.0.0.1" 0) 0)]
    (.createContext http "/"
                    (reify com.sun.net.httpserver.HttpHandler
                      (handle [_ ex]
                        (let [hs (.getRequestHeaders ex)
                              headers (into {} (map (fn [k] [(core/lower k) (str/join ", " (.get hs k))])
                                                    (.keySet hs)))
                              path (.getPath (.getRequestURI ex))]
                          (swap! arrivals conj {:where where :host (get headers "host")
                                                :method (.getRequestMethod ex) :path path :headers headers
                                                :body (String. (.readAllBytes (.getRequestBody ex)) "UTF-8")})
                          (answer ex where path (get headers "x-origin-route"))
                          (.close ex)))))
    (.start http)
    http))

(defn- at [where] (filterv #(= where (:where %)) @arrivals))

(defn- sdk-of [opts] (client/make-sdk (t/at-path (or (t/keyed opts) (t/signed opts)))))

;; Whether this SDK's credential is itself a header named Cookie, which the API
;; is then sent in place of the options'.
(defn- replaced []
  (let [keyed (t/keyed (t/credential KEY SECRET))
        auth (when keyed (vs/getprop (t/scheme-of keyed) "auth"))]
    (and (not (#{"query" "cookie"} (vs/getprop auth "in")))
         (= "cookie" (core/lower (str (vs/getprop auth "name")))))))

;; A live client of the API listener, its credential placed where this SDK
;; places one, beside a header and a cookie set as options.
(defn- client-of [& extra]
  (let [opts (doto ^java.util.Map (t/credential KEY SECRET)
               (.put "base" @apibase)
               (.put "headers" (vs/jm "x-opt" OPT "cookie" CRUMB)))]
    (doseq [[k v] (partition 2 extra)] (.put ^java.util.Map opts k v))
    (sdk-of opts)))

(defn- ctx-of [sdk point]
  (core/make-context (if point (vs/jm "opname" "load" "point" point) (vs/jm "opname" "load"))
                     (core/client-root-ctx sdk)))

;; What the client masks in every call.
(defn- kept [sdk] (vec (vs/getprop (core/oget (core/client-root-ctx sdk) :cleancfg) "values")))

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
    (client/make-sdk (t/at-path (doto ^java.util.Map (t/credential KEY SECRET)
                                  (.put "base" @apibase)
                                  (.put "auth" (vs/jm "active" false))
                                  (.put "system" (vs/jm "fetch" recorder))
                                  (.put "utility" (vs/jm "fetcher" wrapper)))))))

(defn- headed [fetchdef headers]
  (doto (java.util.LinkedHashMap. ^java.util.Map fetchdef) (.put "headers" headers)))

(defn- plus [fetchdef name value]
  (headed fetchdef (doto (java.util.LinkedHashMap. ^java.util.Map (vs/getprop fetchdef "headers"))
                     (.put name value))))

(defn- api-headers []
  (vs/jm "authorization" (str "Bearer " BEARER) "x-api-key" KEY "cookie" CRUMB "x-opt" OPT))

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
          (t/is-true (or (replaced) (str/includes? (str (get control "cookie")) CRUMB)) "the API was sent the cookie")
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
      (let [ctx (ctx-of (client-of "auth" (vs/jm "active" false)) nil)]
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

   ["a credential the link states ends with its call"
    (fn []
      (let [sdk (client-of "auth" (vs/jm "active" false))
            before (kept sdk)
            note (str "Token " STATED)
            ctx (ctx-of sdk nil)]
        (t/is-eq (status (core/bare-request ctx (str @declared "/landed")
                                            (vs/jm "method" "GET" "headers" (vs/jm "authorization" note))))
                 200 "the other origin")
        (t/is-true (core/ucall ctx :clean-secret "x-note" note) "masked once stated")
        (t/is-false (core/ucall (ctx-of sdk nil) :clean-secret "x-note" note) "a later call masks it")
        (t/is-eq (kept sdk) before "the client keeps it")))]

   ["a redirected bare request keeps its credential on its own origin"
    (fn []
      (reset! arrivals [])
      (let [ctx (ctx-of (client-of "auth" (vs/jm "active" false)) nil)]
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
      (let [ctx (ctx-of (client-of "auth" (vs/jm "active" false)) nil)]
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
      (let [ctx (ctx-of (client-of "auth" (vs/jm "active" false)) (servers (str @declared "/api/2.0")))]
        (t/is-eq (status ((core/uget ctx :fetcher) ctx (str @apibase "/up")
                          (vs/jm "method" "GET" "headers" (api-headers))))
                 200 "the declared server")
        (let [landed (at "other")
              h (:headers (first landed))]
          (t/is-eq (count landed) 1 "one hop")
          (t/is-eq (:host (first landed)) (subs @declared 7) "the declared server's name")
          (t/is-eq (get h "authorization") (str "Bearer " BEARER) "authorization")
          (t/is-eq (get h "x-api-key") KEY "x-api-key")
          (t/is-eq (get h "cookie") CRUMB "cookie")
          (t/is-eq (get h "x-opt") OPT "x-opt"))))]

   ["the same path at another host, or from a point that declares no server, carries none"
    (fn []
      (doseq [[path point] [["/up-other" (servers (str @declared "/api/2.0"))] ["/up" (vs/jm)] ["/up" nil]]]
        (reset! arrivals [])
        (let [ctx (ctx-of (client-of "auth" (vs/jm "active" false)) point)]
          (t/is-eq (status ((core/uget ctx :fetcher) ctx (str @apibase path)
                            (vs/jm "method" "GET" "headers" (api-headers))))
                   200 path)
          (let [landed (at "other")
                h (:headers (first landed))]
            (t/is-eq (count landed) 1 path)
            (doseq [name ["authorization" "x-api-key" "cookie"]]
              (t/is-nil (get h name) (str path ": " name)))
            (t/is-eq (get h "x-opt") OPT path)))))]

   ["what a redirect names is masked for its call, and the client keeps none of it"
    (fn []
      (reset! arrivals [])
      (let [sdk (client-of)
            before (kept sdk)
            seen (str/join " " ["CAPSIG" CAPSIG CAPKEY CAPTOKEN (str @otherhost SIGNED)])
            plain "host 3600 application/octet-stream attachment; filename=talk.wav"
            download (ctx-of sdk nil)
            ;; An answer that names a resource there, as the create of an upload session does.
            create (doto (ctx-of sdk (vs/jm))
                     (core/oset! :spec (core/make-spec (vs/jm "base" @apibase "path" "created" "method" "POST"))))]
        (t/is-eq (status ((core/uget download :fetcher) download (str @apibase "/signed")
                          (vs/jm "method" "GET" "headers" (api-headers)
                                 "transfer" (vs/jm "slot" "file" "direction" "read"))))
                 200 "the download")
        (t/is-eq (count (at "other")) 1 "one hop")
        (t/is-eq (core/oget (first (core/ucall create :make-request)) :status) 201 "the create")
        (doseq [call [download create]]
          (t/is-eq (core/ucall call :clean seen) (str "CAPSIG" (str/join (repeat 4 " [redacted]"))) "a secret")
          (t/is-eq (core/ucall call :clean plain) plain "a plain word"))
        (t/is-eq (core/ucall (ctx-of sdk nil) :clean seen) seen "a later call masks it")
        (t/is-eq (kept sdk) before "the client keeps it")))]])

;; A live client of no credential, which a project may require, and of a base
;; where none is given, since the API's own may name a variable.
(defn- open [opts]
  (client/make-sdk (t/at-path (doto ^java.util.Map (vs/jm "base" @apibase "auth" (vs/jm "active" false))
                                (.putAll opts)))))

(defn- live [opts] (ctx-of (open (or opts (vs/jm))) nil))

;; The answer names the URL it came from, and a point its servers.
(defn- answer-checks []
  [["the answer names the URL it came from"
    (fn []
      (let [ctx (ctx-of (client-of "auth" (vs/jm "active" false)) (servers (str @declared "/api/2.0")))]
        (doseq [[path headers url] [["/up" (api-headers) (str @declared "/landed")]
                                    ["/ok" (vs/jm) (str @apibase "/ok")]]]
          (t/is-eq (vs/getprop (first ((core/uget ctx :fetcher) ctx (str @apibase path)
                                       (vs/jm "method" "GET" "headers" headers)))
                               "url")
                   url path))))]

   ["a point carries the servers it declares"
    (fn []
      (let [point (servers "https://upload.example.test/api/2.0" "https://eu.upload.example.test")]
        (t/is-eq (vs/getprop (core/oget (ctx-of (client-of) point) :point) "servers")
                 (vs/getprop point "servers") "the servers")))]

   ["without a base, neither the base nor a relative server names an origin"
    (fn []
      (let [sdk (open (vs/jm "base" ""))]
        (t/is-false (core/api-origin (ctx-of sdk nil) (str @apibase "/x")) "no base")
        (t/is-false (core/api-origin (ctx-of sdk (servers "/relative")) (str @apibase "/x")) "a relative server")))]

   ["without a base, the URL a direct call was given names one"
    (fn []
      (doseq [[base given? away?] [["" true false] [@apibase false true]]]
        (let [ctx (live (vs/jm "base" base))]
          (core/out-set! ctx "direct" (vs/jm "path" (str @otherhost "/direct") "query" (vs/jm)))
          (t/is-eq (core/api-origin ctx (str @otherhost "/elsewhere")) given? (str "base " base))
          (t/is-eq (core/api-origin ctx (str @apibase "/elsewhere")) away? (str "base " base)))))]

   ["the tls trust holds there, and where a request that is not bare began"
    (fn []
      (let [sdk (open (vs/jm "base" "https://api.example.test"))
            api "https://api.example.test/x"
            files "https://files.example.test/f"
            moved "https://eu.example.test/x"
            bare (core/mark-bare files (vs/jm "headers" (vs/jm)))]
        (doseq [[url from fetchdef point held?]
                [[api api (vs/jm) nil true] [files api (vs/jm) nil false]
                 ["http://api.example.test/x" api (vs/jm) nil false]
                 ;; A chain that comes back, and a server that the operation declares.
                 [api files (vs/jm) nil true]
                 [files api (vs/jm) (servers "https://files.example.test") true]
                 ;; A request that a feature sent elsewhere, credentials and all.
                 [moved moved (vs/jm) nil true] [files moved (vs/jm) nil false]
                 [files files bare nil false] [api files bare nil true]]]
          (t/is-eq (core/trust-holds? (ctx-of sdk point) url from fetchdef) held?
                   (str url " after " from)))))]])

(def ^:private SERVER
  {"url" "https://eu.files.example.test/v1" "template" "https://{region}.files.example.test/{version}"
   "variables" {"region" "eu" "version" "v1"}})

(defn- variables [& kvs] (vs/jm "server" (vs/jm "variable" (apply vs/jm kvs))))

(defn- based [base opts] (doto ^java.util.Map opts (.put "base" base)))

(defn- reached [url & missing] {:url url :missing (vec missing)})

(defn- server-checks []
  [["each variable takes the server option's value by its name, else its default"
    (fn []
      (t/is-eq (core/server-url (live nil) SERVER) (reached "https://eu.files.example.test/v1") "the default")
      (let [given (live (variables "region" "us" "other" "x"))]
        (t/is-eq (core/server-url given SERVER) (reached "https://us.files.example.test/v1") "the caller's")
        ;; Without the template, only a variable the URL still names can be given.
        (t/is-eq (core/server-url given (dissoc SERVER "template")) (reached "https://eu.files.example.test/v1")
                 "no template")))]

   ;; A map has no inherited entries, so the ts case of a variable on the
   ;; option's prototype has no counterpart here.
   ["a variable with neither is missing, and a stand-in in test mode"
    (fn []
      (let [open {"url" "https://{tenant}.example.test" "variables" {}}]
        (t/is-eq (core/server-url (live nil) open) (reached "https://{tenant}.example.test" "tenant") "live")
        (t/is-eq (core/server-url (ctx-of (client/test-sdk nil (t/at-path (vs/jm))) nil) open)
                 (reached "https://test-tenant.example.test") "test mode")))]

   ["a relative server resolves against the base"
    (fn []
      (let [ctx (live (vs/jm "base" "https://api.example.test/v2/"))
            bare (live (vs/jm "base" "https://api.example.test/v2"))]
        (t/is-eq (:url (core/server-url ctx {"url" "/upload"})) "https://api.example.test/upload" "rooted")
        (t/is-eq (:url (core/server-url ctx {"url" "upload"})) "https://api.example.test/v2/upload" "relative")
        (t/is-eq (:url (core/server-url ctx {"url" "/open?next=https://files.example.test/a"}))
                 "https://api.example.test/open?next=https://files.example.test/a" "a URL in its query")
        (t/is-eq (:url (core/server-url bare {"url" "?version=2"})) "https://api.example.test/v2?version=2" "a query alone")))]

   ["a variable that opens the URL is its origin, given https where its value names no scheme"
    (fn []
      (let [lead {"url" "https://files.example.test/files" "template" "{origin}/files"
                  "variables" {"origin" "files.example.test"}}
            base "https://api.example.test/v2/"
            host {"url" "{host}/v1"}]
        (t/is-eq (core/server-url (live nil) lead) (reached "https://files.example.test/files") "the default")
        (t/is-eq (:url (core/server-url (live (variables "origin" "http://localhost:9000")) lead))
                 "http://localhost:9000/files" "a value with a scheme")
        (t/is-eq (:url (core/server-url (live (based base (variables "host" "eu.example.test:8443"))) host))
                 "https://eu.example.test:8443/v1" "a host and a port")
        (t/is-eq (:url (core/server-url (live (based base (variables "host" "/up"))) host))
                 "https://api.example.test/up/v1" "a path")
        (t/is-eq (core/server-url (live nil) host) (reached "{host}/v1" "host") "no value")))]

   ["a variable whose name has a hyphen is filled too"
    (fn []
      (let [box {"url" "https://upload.box.test/api/2.0" "template" "https://{box-upload-server}/api/2.0"
                 "variables" {"box-upload-server" "upload.box.test"}}]
        (t/is-eq (core/server-url (live nil) box) (reached "https://upload.box.test/api/2.0") "the default")
        (t/is-eq (:url (core/server-url (live (variables "box-upload-server" "eu.box.test")) box))
                 "https://eu.box.test/api/2.0" "the caller's")
        (t/is-eq (:missing (core/server-url (live nil) {"url" "https://{tenant-id}.example.test"})) ["tenant-id"]
                 "no value")))]

   ["a server is an origin of the API as filled, and none while a variable is missing"
    (fn []
      (let [base "https://api.example.test"
            at (fn [opts server url]
                 (core/api-origin (ctx-of (open (based base opts)) {"servers" [server]}) url))]
        (t/is-true (at (variables "region" "us") SERVER "https://us.files.example.test/f") "as filled")
        (t/is-false (at (variables "region" "us") SERVER "https://eu.files.example.test/f") "the default")
        (t/is-false (at (vs/jm) {"url" "https://{tenant}.example.test"} "https://acme.example.test/f") "missing")))]])

;; A client whose transport, beneath every feature, is the given wrapper of
;; the client's own.
(defn- wrapping [wrapper]
  (client/make-sdk (t/at-path (doto ^java.util.Map (t/credential KEY SECRET)
                                (.put "base" @apibase)
                                (.put "auth" (vs/jm "active" false))
                                (.put "utility" (vs/jm "fetcher" wrapper))))))

(defn- rebuilt [change & [inner]]
  (fn [ctx url fetchdef]
    ((or inner core/u-fetcher) ctx url
     (vs/jm "method" (vs/getprop fetchdef "method")
            "headers" (change (java.util.LinkedHashMap. ^java.util.Map (vs/getprop fetchdef "headers")))))))

;; A signer as the hmac feature is one, which not every SDK carries: it leaves
;; a bare request alone.
(defn- signing [signed]
  (fn [ctx url fetchdef]
    (if (core/bare-of ctx url fetchdef)
      (core/u-fetcher ctx url fetchdef)
      (do (swap! signed conj url)
          (core/u-fetcher ctx url (plus fetchdef "x-hmac" "signed"))))))

(defn- wrapper-checks []
  [["a wrapper that moves a bare request to another URL or method fails it"
    (fn []
      (doseq [[what wrapper]
              [["URL" (fn [ctx _ fetchdef] (core/u-fetcher ctx (str @otherhost "/moved") fetchdef))]
               ["method" (fn [ctx url fetchdef]
                           (core/u-fetcher ctx url (doto (java.util.LinkedHashMap. ^java.util.Map fetchdef)
                                                     (.put "method" "POST"))))]]]
        (reset! arrivals [])
        (let [err (refusal (core/bare-request (ctx-of (wrapping wrapper) nil) (str @declared "/landed")
                                              (vs/jm "method" "GET"))
                           what)]
          (t/is-true (str/includes? (str (core/err-msg err)) what) (str (core/err-msg err)))
          (t/is-eq @arrivals [] (str what ": a refused request was sent")))))]

   ["a wrapper that rebuilds a bare request without its mark leaves it bare"
    (fn []
      (reset! arrivals [])
      (let [ctx (ctx-of (wrapping (rebuilt identity)) nil)]
        (t/is-eq (status (core/bare-request ctx (str @declared "/denied")
                                            (vs/jm "method" "GET" "headers" (vs/jm "range" "bytes=0-9"))))
                 403 "status")
        (let [away (at "other") h (:headers (first away))]
          (t/is-eq (count away) 1 "one request")
          (t/is-eq (get h "range") "bytes=0-9" "range")
          (doseq [name ["authorization" "cookie" "x-api-key"]] (t/is-nil (get h name) name))
          (t/is-true (not= "PROJECTUSERAGENT" (get h "user-agent")) "the SDK's user agent"))
        (t/is-eq (vec (core/out-get ctx "bare")) [] "the call still holds the record of a finished request"))
      (reset! arrivals [])
      (let [ctx (ctx-of (wrapping (rebuilt #(doto ^java.util.Map % (.put "authorization" (str "Bearer " BEARER))))) nil)
            err (refusal (core/bare-request ctx (str @declared "/landed") (vs/jm "method" "GET")) "added")
            msg (str (core/err-msg err))]
        (t/is-true (and (str/includes? msg "authorization") (not (str/includes? msg BEARER))) msg)
        (t/is-eq @arrivals [] "a refused request was sent")))]

   ["a wrapper that rebuilds a bare request and moves it fails it"
    (fn []
      (doseq [[label move] [["adds a query" #(str % "?added=1")] ["another host" (fn [_] (str @otherhost "/moved"))]]
              added [{} {"authorization" (str "Bearer " BEARER)}]]
        (reset! arrivals [])
        (let [signed (atom [])
              wrapper (fn [ctx url fetchdef]
                        ((rebuilt #(doto ^java.util.Map % (.putAll added)) (signing signed)) ctx (move url) fetchdef))
              err (refusal (core/bare-request (ctx-of (wrapping wrapper) nil) (str @declared "/landed")
                                              (vs/jm "method" "GET"))
                           label)
              msg (str (core/err-msg err))]
          (t/is-true (and (str/includes? msg "URL") (not (str/includes? msg BEARER))) msg)
          (t/is-eq @signed [] (str label ": a request to another origin was signed"))
          (t/is-eq @arrivals [] (str label ": a refused request was sent")))))]

   ["a request to the API beside a bare one of the same call is the API's"
    (fn []
      (reset! arrivals [])
      (let [signer (signing (atom []))
            wrapper (fn [ctx url fetchdef]
                      (t/is-eq (status (signer ctx (str @apibase "/ok") (vs/jm "method" "GET" "headers" (vs/jm))))
                               200 "the API's")
                      (signer ctx url fetchdef))]
        (t/is-eq (status (core/bare-request (ctx-of (wrapping wrapper) nil) (str @declared "/landed")
                                            (vs/jm "method" "GET")))
                 200 "the bare one")
        (t/is-eq (mapv #(str (:where %) " " (:path %) (when (get (:headers %) "x-hmac") " signed")) @arrivals)
                 ["api /ok signed" "other /landed"] "what was sent")))]])

(defn- plain-answer []
  [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm "content-type" "application/json") "json" (fn [] (vs/jm)))
   nil])

(defn- drive [sdk target] ((:op target) ((:accessor target) sdk) (:match target) (vs/jm)))

;; An operation of this SDK that the API answers, or one that also sends no
;; body, found by driving each in turn, since no check names an entity.
(def ^:private usable
  (memoize
   (fn [bodiless]
     (let [probe (client-of)]
       (some (fn [c]
               (some (fn [match]
                       (reset! arrivals [])
                       (let [target (assoc c :match match)]
                         (when (and (try (drive probe target) true (catch Throwable _ false))
                                    (= 1 (count @arrivals))
                                    (or (not bodiless) (= "" (:body (first @arrivals)))))
                           target)))
                     [{} (into {} (map (fn [p] [p "p1"]) (:params c)))]))
             clean/CANDIDATES)))))

(defn- driving [check]
  (fn [] (if-let [target (usable false)] (check target) (println "origin: skipped, no operation of this SDK completes"))))

;; A redirect to another origin is not followed with a body, which every
;; operation of a GraphQL API sends.
(defn- hopping [check]
  (fn []
    (if-let [target (usable true)]
      (check target)
      (println "origin: skipped, no operation of this SDK completes and sends no body"))))

;; The point each call selects, with the server added, as a model that
;; declares it for the operation would give.
(defn- serving [server]
  (fn [ctx]
    (let [[point err] (core/u-make-point ctx)]
      (if err
        [nil err]
        (let [point (doto (java.util.LinkedHashMap. ^java.util.Map point) (.put "servers" (vs/jt server)))]
          (core/oset! ctx :point point)
          [point nil])))))

;; A live client, its credential placed where this SDK places one, beside a
;; header and a cookie set as options. Without a base it has none, whatever
;; the model's default.
(defn- bearing [base route url & [extra]]
  (let [headers (vs/jm "x-opt" OPT "cookie" CRUMB)
        opts (doto ^java.util.Map (t/credential BEARER SECRET) (.put "headers" headers) (.put "base" (or base "")))]
    (when route (.put ^java.util.Map headers "x-origin-route" route))
    (when url (.put opts "utility" (vs/jm "makePoint" (serving (vs/jm "url" url)))))
    (when extra (.putAll opts extra))
    (sdk-of opts)))

;; The headers this client sends the API that carry a credential, and its
;; cookie, which a scheme may place one beside.
(defn- credentials [sdk]
  (let [ctx (ctx-of sdk nil)
        prepared (vs/getprop (client/prepare sdk (vs/jm "path" "/ok" "method" "GET")) "headers")
        held (into {} (for [[k v] (vs/items prepared)
                            :when (and (string? v)
                                       (or (= "cookie" (core/lower k)) (core/ucall ctx :clean-secret "x-probe" v)))]
                        [(core/lower k) v]))]
    (t/is-true (or (replaced) (str/includes? (str (get held "cookie")) CRUMB)) (str (get held "cookie")))
    held))

(defn- carries [arrival sdk]
  (let [h (:headers arrival)]
    (doseq [[name value] (credentials sdk)] (t/is-eq (get h name) value name))
    (t/is-eq (get h "x-opt") OPT "x-opt")))

(defn- sent-once [where] (let [got (at where)] (t/is-eq (count got) 1 (str "requests to " where)) (first got)))

;; The path an operation adds to its server's own: none for a GraphQL one.
(defn- route [target]
  (reset! arrivals [])
  (drive (bearing (str @apibase "/control") nil nil) target)
  (let [path (str (:path (sent-once "api")))]
    (t/is-true (str/starts-with? path "/control") path)
    (subs path (count "/control"))))

(defn- variable-refused [target sdk name]
  (reset! arrivals [])
  (let [err (try (drive sdk target) nil (catch Throwable e (core/ex->sdk e)))
        msg (str (some-> err core/err-msg))]
    (t/is-eq (some-> err core/err-code) "server_var_required" "code")
    (t/is-true (str/includes? msg (str "'" name "'")) msg)
    (t/is-true (str/includes? msg (:path (core/OPTION "server.variable"))) msg)
    (t/is-eq @arrivals [] "a refused call was sent")))

(defn- client-checks []
  [["direct() with an absolute URL and no base sends the credential to that origin"
    (fn []
      (reset! arrivals [])
      (let [sdk (bearing nil nil nil)
            res (client/direct sdk (vs/jm "path" (str @otherhost "/direct") "method" "GET"))
            got (sent-once "other")]
        (t/is-true (vs/getprop res "ok") "ok")
        (t/is-eq (count (at "api")) 0 "the API")
        (t/is-eq (:host got) (subs @otherhost 7) "host")
        (carries got sdk)))]

   ["direct() with an absolute URL and a base stays on the base's origin"
    (fn []
      (reset! arrivals [])
      (client/direct (bearing @apibase nil nil) (vs/jm "path" (str @otherhost "/direct") "method" "GET"))
      (t/is-eq (count (at "other")) 0 "the other origin")
      (t/is-true (str/ends-with? (:path (sent-once "api")) "/direct") "path"))]

   ["an operation redirected to its point's declared server carries the credential"
    (hopping
     (fn [target]
       (reset! arrivals [])
       (let [sdk (bearing @apibase "declared" @declared)]
         (drive sdk target)
         (let [got (sent-once "other")]
           (t/is-eq (str (:host got) (:path got)) (str (subs @declared 7) "/landed") "where")
           (carries got sdk)))))]

   ["an operation that declares a server goes to it unless the caller gives a base"
    (driving
     (fn [target]
       (reset! arrivals [])
       (let [sdk (bearing nil nil @declared)]
         (drive sdk target)
         (let [got (sent-once "other")]
           (t/is-eq (:host got) (subs @declared 7) "host")
           (t/is-eq (count (at "api")) 0 "the API")
           (carries got sdk)))
       (reset! arrivals [])
       (drive (bearing @apibase nil @declared) target)
       (sent-once "api")
       (t/is-eq (count (at "other")) 0 "the caller's base wins")))]

   ["a server variable takes the server option, and a call fails where it has no value"
    (driving
     (fn [target]
       (let [added (route target)]
         (reset! arrivals [])
         (drive (bearing nil nil (str @declared "/{ver}") (variables "ver" "v9")) target)
         (t/is-eq (:path (sent-once "other")) (str "/v9" added) "path"))
       (variable-refused target (bearing nil nil (str @declared "/{ver}")) "ver")))]

   ["the server.variable option's own default fills a server unless the caller sets the option"
    (driving
     (fn [target]
       (if-let [[name dflt] (first (:default (core/OPTION "server.variable")))]
         (let [url (str @declared "/{" name "}")
               added (route target)]
           (doseq [[extra value] [[nil dflt] [(variables name "given-value") "given-value"]]]
             (reset! arrivals [])
             (drive (bearing nil nil url extra) target)
             (t/is-eq (:path (sent-once "other")) (str "/" value added) value))
           (variable-refused target (bearing nil nil url (variables (str "not-" name) "v9")) name))
         (println "origin: skipped, the server.variable option has no default in this SDK's model"))))]

   ["the check of a bare request sits in front of a caller's transport and the mock"
    (fn []
      (let [sent (atom [])
            built (fn [& [added]]
                    (vs/jm "method" "GET" "headers" (cond-> (vs/jm "range" "bytes=0-9")
                                                      added (doto (.put "authorization" (str "Bearer " BEARER))))
                           "bare" {"url" (str @declared "/file") "method" "GET" "headers" {"range" "bytes=0-9"}}))
            mine (fn [_ url fetchdef]
                   (swap! sent conj [url (into {} (vs/getprop fetchdef "headers"))])
                   (plain-answer))
            own (bearing @apibase nil nil (vs/jm "utility" (vs/jm "fetcher" mine)))
            fetch (fn [sdk url fetchdef] (let [ctx (ctx-of sdk nil)] ((core/uget ctx :fetcher) ctx url fetchdef)))]
        (doseq [sdk [own (client/test-sdk nil (t/at-path (vs/jm)))]]
          (refusal (fetch sdk (str @declared "/file") (built true)) "headers")
          (refusal (fetch sdk (str @otherhost "/file") (built)) "URL"))
        (t/is-eq @sent [] "a refused request was sent")
        (t/is-eq (status (fetch own (str @declared "/file") (built))) 200 "status")
        (t/is-eq @sent [[(str @declared "/file") {"range" "bytes=0-9"}]] "what was sent")))]

   ["redirected elsewhere, or from a point that declares no server, it carries none but the headers option"
    (hopping
     (fn [target]
       (doseq [sdk [(bearing @apibase "elsewhere" @declared) (bearing @apibase "declared" nil)]]
         (reset! arrivals [])
         (drive sdk target)
         (let [h (:headers (sent-once "other"))]
           (doseq [name (cons "cookie" (keys (credentials sdk)))] (t/is-nil (get h name) name))
           (t/is-eq (get h "x-opt") OPT "x-opt")))))]])

(defn run [rec]
  (let [api (listener "api")
        other (listener "other")
        port (fn [^com.sun.net.httpserver.HttpServer http] (.getPort (.getAddress http)))]
    (reset! apibase (str "http://127.0.0.1:" (port api)))
    (reset! declared (str "http://127.0.0.1:" (port other)))
    (reset! otherhost (str "http://localhost:" (port other)))
    (try
      (doseq [[name check] (concat (api-origin-checks) (bare-checks) (redirect-checks) (answer-checks)
                                   (server-checks) (wrapper-checks) (client-checks))]
        (t/run-check rec (str "origin: " name) check))
      (finally
        (.stop api 0)
        (.stop other 0)))))
