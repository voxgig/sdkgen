;; ProjectName SDK pipeline unit tests — error/edge branches of the operation
;; utilities that a happy-path op never reaches (missing spec/response/result,
;; 4xx, transport failures, feature ordering, feature-supplied short-circuits,
;; auth header shaping). API-agnostic: reached through the client utility view.
(ns sdk.test.pipeline
  (:require [sdk.core :as core]
            [sdk.client :as client]
            [sdk.features :as features]
            [sdk.config :as config]
            [sdk.binary :as binary]
            [sdk.plain :as values]
            [sdk.testutil :as t]
            [voxgig.struct :as vs]))

(defn- mget [m k] (when (instance? java.util.Map m) (.get ^java.util.Map m k)))

(defn- make-ctx [sdk opname]
  (let [utility (core/get-utility sdk)
        ctx (core/make-context (vs/jm "opname" opname "client" sdk "utility" utility) nil)]
    (when (nil? (core/oget ctx :options)) (core/oset! ctx :options (core/client-options sdk)))
    (core/oset! ctx :cleancfg (core/oget (core/client-root-ctx sdk) :cleancfg))
    ctx))

(defn- set-points! [ctx pts] (swap! (core/oget ctx :op) assoc :points pts))

(defn- spec-of [& kvs]
  (core/make-spec (apply vs/jm (concat ["step" "s" "method" "GET" "headers" (vs/jm)] kvs))))

(defn- resp [status data headers]
  (let [h (vs/jm)]
    (when (vs/ismap headers) (doseq [item (vs/items headers)] (.put ^java.util.Map h (core/lower (str (vs/getprop item 0))) (vs/getprop item 1))))
    (core/make-response (vs/jm "status" status "statusText" (if (< status 400) "OK" "ERR")
                               "body" "body" "json" (fn [] data) "headers" h))))

(defn- fake-client-opts [opts] {:options (atom (t/at-path opts)) :mode (atom "test") :features (atom []) :store (atom {})})

;; The first entity the client makes, whatever this API names it.
(defn- an-entity [sdk & [arg]]
  (some (fn [ename] (when-let [accessor (t/accessor ename)] (accessor sdk arg)))
        (vs/keysof (vs/getprop (core/oget (core/client-root-ctx sdk) :config) "entity"))))

;; A POST, then a GET, to a closed port: the guard's code and message, or
;; "sent" for a request it let through.
(defn getonly-probe []
  (let [sdk (client/make-sdk (t/at-path (vs/jm "base" "http://127.0.0.1:9" "auth" (vs/jm "active" false))))
        ctx (make-ctx sdk "create")
        url "http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01"]
    (apply str (for [method ["POST" "GET"]]
                 (let [[_ err] ((core/uget ctx :fetcher) ctx url (vs/jm "method" method "headers" (vs/jm)))]
                   (if (= "fetch_getonly_block" (:code err))
                     (str (:code err) " " (:msg err) "\n")
                     "sent\n"))))))

;; A Django route answers its slashless form with a relative Location. The
;; transport follows each hop, and answers a "manual" fetch with the 3xx.
(defn- redirect-check []
  (let [seen (java.util.Collections/synchronizedList (java.util.ArrayList.))
        moved {"/redirect/r1" [301 "/redirect/r1/"] "/redirect/r1/" [308 "done"]}
        server (com.sun.net.httpserver.HttpServer/create (java.net.InetSocketAddress. "127.0.0.1" 0) 0)]
    (.createContext server "/"
                    (reify com.sun.net.httpserver.HttpHandler
                      (handle [_ ex]
                        (let [path (.getRawPath (.getRequestURI ex))
                              [code to] (get moved path)
                              body (.getBytes (if (= path "/redirect/r1/done") "{\"id\":\"r1\"}" "") "UTF-8")
                              size (alength ^bytes body)]
                          (.add seen path)
                          (when to (.set (.getResponseHeaders ex) "Location" to))
                          (.set (.getResponseHeaders ex) "Content-Type" "application/json")
                          (.sendResponseHeaders ex (int (or code (if (pos? size) 200 404))) (long (if (pos? size) size -1)))
                          (.write (.getResponseBody ex) body)
                          (.close ex)))))
    (.start server)
    (try
      (let [base (str "http://127.0.0.1:" (.getPort (.getAddress server)))
            ;; A project may start cache for every client, which would answer the second.
            sdk (client/make-sdk (t/at-path (vs/jm "base" base "auth" (vs/jm "active" false)
                                                   "feature" (vs/jm "cache" (vs/jm "active" false)))))
            ctx (make-ctx sdk "load")
            fetch (fn [& kvs] ((core/uget ctx :fetcher) ctx (str base "/redirect/r1")
                               (apply vs/jm "method" "GET" "headers" (vs/jm) kvs)))
            [res err] (fetch)
            [manual merr] (fetch "redirect" "manual")]
        (t/is-eq err nil "error")
        (t/is-eq (mget res "status") 200 "status")
        (t/is-eq (mget res "body") "{\"id\":\"r1\"}" "body")
        (t/is-eq (vec seen) ["/redirect/r1" "/redirect/r1/" "/redirect/r1/done" "/redirect/r1"] "hops")
        (t/is-eq merr nil "manual error")
        (t/is-eq (mget manual "status") 301 "manual status"))
      (finally (.stop server 0)))))

;; A file read whose definition the transport is given twice, as a retry and a
;; renewed token send it: each time the redirect is followed.
(defn- redirect-again-check []
  (let [calls (atom [])
        answer (fn [status headers]
                 (vs/jm "status" status "statusText" "X" "headers" headers
                        "json" (fn [] nil) "body" "" "bytes" (fn [] (byte-array 0)) "unreadable" false))
        fetch (fn [url fetchdef]
                (swap! calls conj [url (vs/getprop fetchdef "redirect")])
                [(if (clojure.string/ends-with? url "/landed") (answer 200 (vs/jm)) (answer 302 (vs/jm "location" "/landed"))) nil])
        sdk (client/make-sdk (t/at-path (vs/jm "base" "http://again.example.test" "auth" (vs/jm "active" false)
                                               "system" (vs/jm "fetch" fetch))))
        ctx (make-ctx sdk "load")
        fetchdef (vs/jm "method" "GET" "headers" (vs/jm) "transfer" (vs/jm "direction" "read"))]
    (dotimes [_ 2]
      (let [[res err] ((core/uget ctx :fetcher) ctx "http://again.example.test/file" fetchdef)]
        (t/is-eq err nil "error")
        (t/is-eq (mget res "status") 200 "status")))
    (t/is-eq @calls (vec (mapcat identity (repeat 2 [["http://again.example.test/file" "manual"]
                                                     ["http://again.example.test/landed" "manual"]])))
             "hops")
    (t/is-false (vs/haskey fetchdef "redirect") "the definition given was changed")))

;; A listener that records each request, and answers it as `answer` says.
(defn- origin-server ^com.sun.net.httpserver.HttpServer [^java.util.List seen answer]
  (let [server (com.sun.net.httpserver.HttpServer/create (java.net.InetSocketAddress. "127.0.0.1" 0) 0)]
    (.createContext server "/"
                    (reify com.sun.net.httpserver.HttpHandler
                      (handle [_ ex]
                        (let [path (.getRawPath (.getRequestURI ex))
                              [code to] (answer path)
                              sent (alength (.readAllBytes (.getRequestBody ex)))
                              body (.getBytes (if to "" "{\"id\":\"r1\"}") "UTF-8")
                              size (alength ^bytes body)]
                          (.add seen {:path path
                                      :body sent
                                      :headers (into {} (for [[k v] (.getRequestHeaders ex)]
                                                          [(core/lower k) (first v)]))})
                          (when to (.set (.getResponseHeaders ex) "Location" to))
                          (.set (.getResponseHeaders ex) "Content-Type" "application/json")
                          (.sendResponseHeaders ex (int code) (long (if (pos? size) size -1)))
                          (.write (.getResponseBody ex) body)
                          (.close ex)))))
    (.start server)
    server))

(def ^:private redirect-secret "REDIRECT-SECRET-q1w2e3r4")
(def ^:private redirect-headers
  ["authorization" "cookie" "x-api-key" "private-token" "x-acme-auth" "x-tenant"])

(defn- sent-headers [seen]
  (mapv (fn [req] (filterv #(contains? (:headers req) %) redirect-headers)) seen))

;; The API origin, and another that its /cross and /upload redirect to. The
;; check is given a fetch through a client holding the secret as its apikey,
;; and what each origin received.
(defn- with-origins [check]
  (let [api-seen (java.util.Collections/synchronizedList (java.util.ArrayList.))
        other-seen (java.util.Collections/synchronizedList (java.util.ArrayList.))
        other (origin-server other-seen (fn [_] [200 nil]))
        landed (str "http://127.0.0.1:" (.getPort (.getAddress other)) "/landed")
        moved {"/cross" [302 landed] "/same" [302 "/landed"] "/upload" [307 landed]
               "/loop" [302 "/loop"]}
        api (origin-server api-seen (fn [path] (get moved path [200 nil])))
        base (str "http://127.0.0.1:" (.getPort (.getAddress api)))
        fetch (fn [path method body & opts]
                (let [extra (apply vs/jm opts)
                      clean (doto (vs/jm "values" (vs/jt redirect-secret))
                              (.putAll ^java.util.Map (or (vs/getprop extra "clean") (vs/jm))))
                      sdk (client/make-sdk (t/at-path (doto (vs/jm "base" base "auth" (vs/jm "active" false))
                                                        (.putAll ^java.util.Map extra)
                                                        (.put "clean" clean))))
                      ctx (make-ctx sdk "load")
                      fetchdef (vs/jm "method" method
                                      "headers" (vs/jm "authorization" "Bearer abc" "cookie" "sid=abc"
                                                       "x-api-key" "K-1234" "private-token" "T-5678"
                                                       "x-acme-auth" (str "v1 " redirect-secret)
                                                       "x-tenant" "acme"))]
                  (when body (.put ^java.util.Map fetchdef "body" body))
                  (.clear api-seen)
                  (.clear other-seen)
                  ((core/uget ctx :fetcher) ctx (str base path) fetchdef)))]
    (try (check fetch api-seen other-seen)
         (finally (.stop api 0) (.stop other 0)))))

;; Another origin is sent no credential: not the names every client drops, nor
;; a header the SDK holds as a secret by its name or by a registered value.
(defn- redirect-credential-check [fetch api-seen other-seen]
  (doseq [opts [[] ["clean" (vs/jm "active" false)]]]
    (let [[res err] (apply fetch "/cross" "GET" nil opts)
          label (if (seq opts) "clean off: " "clean on: ")]
      (t/is-eq err nil (str label "error"))
      (t/is-eq (mget res "status") 200 (str label "status"))
      (t/is-eq (sent-headers api-seen) [redirect-headers] (str label "the API origin"))
      (t/is-eq (sent-headers other-seen) [["x-tenant"]] (str label "another origin")))))

(defn- redirect-same-origin-check [fetch api-seen other-seen]
  (let [[res err] (fetch "/same" "GET" nil)]
    (t/is-eq err nil "error")
    (t/is-eq (mget res "status") 200 "status")
    (t/is-eq (sent-headers api-seen) [redirect-headers redirect-headers] "every header, at each hop")
    (t/is-eq (count other-seen) 0 "another origin")))

;; A body is not sent on to another origin: the 3xx is the answer.
(defn- redirect-body-check [fetch api-seen other-seen]
  (doseq [method ["PUT" "POST"]]
    (let [[res err] (fetch "/upload" method "payload")]
      (t/is-eq err nil (str method ": error"))
      (t/is-eq (mget res "status") 307 (str method ": status"))
      (t/is-eq (mapv :body api-seen) [7] (str method ": the API origin"))
      (t/is-eq (count other-seen) 0 (str method ": another origin")))))

;; Five hops are followed, so six requests; the last 3xx is the answer.
(defn- redirect-limit-check [fetch api-seen _other-seen]
  (let [[res err] (fetch "/loop" "GET" nil)]
    (t/is-eq err nil "error")
    (t/is-eq (mget res "status") 302 "status")
    (t/is-eq (mapv :path api-seen) (vec (repeat 6 "/loop")) "requests")))

;; A JVM cannot set its own environment, so the probe runs in a child JVM.
;; It gets this JVM's heap ceiling, which a larger test heap raises.
(defn- getonly-child []
  (let [pb (ProcessBuilder. ^java.util.List
            [(.orElse (.command (.info (java.lang.ProcessHandle/current))) "java")
             (str "-Xmx" (quot (.maxMemory (Runtime/getRuntime)) 1048576) "m")
             "-XX:+UseSerialGC" "-XX:TieredStopAtLevel=1"
             "-cp" (System/getProperty "java.class.path") "clojure.main" "-e"
             "(require 'sdk.test.pipeline) (print (sdk.test.pipeline/getonly-probe)) (flush) (System/exit 0)"])
        _ (.put (.environment pb) "VOXGIG_GETONLY_GUARD" "TRUE")
        _ (.redirectError pb java.lang.ProcessBuilder$Redirect/INHERIT)
        proc (.start pb)
        text (slurp (.getInputStream proc))]
    (t/is-eq (.waitFor proc) 0 text)
    text))

;; ---- an event stream where the model gives JSON ----

(def ^:private event-type "text/event-stream")
(def ^:private event-text "event: ping\ndata: {\"id\": \"e1\"}\n\ndata: [DONE]\n\n")

;; What a supplied fetch makes of this answer.
(defn- event-answer [text & {:keys [status media json] :or {status 200 media event-type}}]
  (vs/jm "status" status "statusText" (if (< status 400) "OK" "ERR")
         "headers" (vs/jm "content-type" media)
         "json" (fn [] json) "body" text "unreadable" (and (nil? json) (not= "" text))))

;; The same body as a stream, beside how many chunks were read and how often
;; it was let go.
(defn- event-chunks [& chunks]
  (let [left (atom chunks)
        seen (atom [0 0])
        in (proxy [java.io.InputStream] []
             (read
               ([] (throw (UnsupportedOperationException.)))
               ([b] (.read ^java.io.InputStream this b 0 (alength ^bytes b)))
               ([b off _len]
                (if-let [chunk (first @left)]
                  (let [bs (.getBytes ^String chunk "UTF-8")]
                    (swap! left rest)
                    (swap! seen update 0 inc)
                    (System/arraycopy bs 0 b (int off) (alength bs))
                    (alength bs))
                  -1)))
             (close [] (swap! seen update 1 inc)))]
    [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm "content-type" event-type) "stream" in)
     seen]))

(defn- event-client [answer opts]
  (let [given (vs/jm "base" "http://events.test" "auth" (vs/jm "active" false)
                     "system" (vs/jm "fetch" (fn [_url _fetchdef] [answer nil])))]
    (when opts (.putAll ^java.util.Map given opts))
    (client/make-sdk (t/at-path given))))

;; One operation through the pipeline's own steps, whose request is answered
;; so.
(defn- event-call [opname answer & [opts]]
  (let [ctx (make-ctx (event-client answer opts) opname)]
    (core/oset! ctx :op (core/make-operation (vs/jm "name" opname)))
    (core/oset! ctx :point (vs/jm "response" (vs/jm "kind" "json" "media" "application/json")
                                  "transform" (vs/jm "res" "`body.item`")))
    (core/oset! ctx :spec (spec-of "base" "http://events.test" "path" "a"))
    (doseq [step [:make-request :make-response :make-result]]
      (t/is-nil (second ((core/uget ctx step) ctx)) (str opname step)))
    ctx))

(defn- event-result [ctx k] (core/oget (core/oget ctx :result) k))

(defn- event-record [text] (vs/jm "$body" text))

(defn- event-bound [] (vs/jm "limit" (vs/jm "buffer" 64)))

;; A server that sends one answer and, unless it closes at once, waits for its
;; client to go: what `run` gives for its base URL, and whether the client went.
(defn- held-open [head ^bytes sent run & [closes]]
  (with-open [ss (java.net.ServerSocket. 0 1 (java.net.InetAddress/getByName "127.0.0.1"))]
    (let [left (future
                 (with-open [sock (.accept ss)]
                   (.setSoTimeout sock 5000)
                   (let [in (.getInputStream sock) out (.getOutputStream sock)]
                     (let [asked (loop [asked ""]
                                   (let [b (if (clojure.string/ends-with? asked "\r\n\r\n") -1 (.read in))]
                                     (if (neg? b) asked (recur (str asked (char b))))))]
                       (.write out (.getBytes (str "HTTP/1.1 200 X\r\nX-Asked: "
                                                   (first (clojure.string/split asked #" ")) "\r\n" head "\r\n")
                                              "UTF-8")))
                     (.write out sent)
                     (.flush out)
                     (when-not closes
                       (try (neg? (.read in))
                            (catch java.net.SocketTimeoutException _ false)
                            (catch java.io.IOException _ true))))))
          got (run (str "http://127.0.0.1:" (.getLocalPort ss)))]
      [got (deref left 7000 false)])))

;; A live client that asks once and keeps no answer.
(defn- plain [base & more]
  (let [off (fn [] (vs/jm "active" false))]
    (client/make-sdk (t/at-path (apply vs/jm "base" base "auth" (off)
                                       "feature" (vs/jm "cache" (off) "retry" (off)) more)))))

;; What the SDK's own transport reads of one answer, text held to 64 bytes:
;; read-text's [text err].
(defn- text-read [base kind]
  (let [ctx (make-ctx (plain base "limit" (vs/jm "buffer" 64)) "load")
        _ (core/oset! ctx :point (vs/jm "response" (vs/jm "kind" kind)))
        [res err] ((core/uget ctx :fetcher) ctx base (vs/jm "method" "GET" "headers" (vs/jm)))]
    (if err [nil err] (core/read-text ctx (core/make-response res)))))

(defn- encoded ^bytes [encoding ^String text]
  (let [out (java.io.ByteArrayOutputStream.)]
    (with-open [to (case encoding
                     "gzip" (java.util.zip.GZIPOutputStream. out)
                     "deflate" (java.util.zip.DeflaterOutputStream. out)
                     "raw" (java.util.zip.DeflaterOutputStream. out (java.util.zip.Deflater. 6 true))
                     out)]
      (.write ^java.io.OutputStream to (.getBytes text "UTF-8")))
    (.toByteArray out)))

;; How a connection ends: the header that says where the body ends, what is
;; sent of it, and whether that is all.
(defn- endings [^String text]
  (let [data (encoded "" text) gzip (encoded "gzip" text) deflate (encoded "deflate" text)
        half (fn [^bytes all] (java.util.Arrays/copyOf all (int (quot (alength all) 2))))
        chunk (str (Integer/toHexString (alength data)) "\r\n" text "\r\n")
        length (str "Content-Length: " (alength data))
        chunked "Transfer-Encoding: chunked"]
    [["at its length" length data true]
     ["at its last chunk" chunked (encoded "" (str chunk "0\r\n\r\n")) true]
     ["with its gzip data" "Content-Encoding: gzip" gzip true]
     ["with its deflate data" "Content-Encoding: deflate" deflate true]
     ["short of its length" length (half data) false]
     ["between two chunks" chunked (encoded "" chunk) false]
     ["inside a chunk" chunked (half (encoded "" chunk)) false]
     ["inside its gzip data" "Content-Encoding: gzip" (half gzip) false]
     ["inside its deflate data" "Content-Encoding: deflate" (half deflate) false]]))

(defn- ending-checks [chk]
  (chk "an-answer-that-breaks-off-is-an-error"
       (fn [] (let [title (apply str (repeat 100 "one "))
                    lines (apply str (repeat 40 "data: one\n\n"))
                    json (str "{\"id\": \"mock01\", \"title\": \"" title "\"}")
                    codec (core/uget (make-ctx (plain "http://h") "load") :codec)]
                ;; Only an SDK with an operation that answers a text carries its reader.
                (doseq [[media kind text k value] [["application/json" "json" json "title" title]
                                                   [event-type "json" lines "$body" lines]
                                                   ["text/csv" "raw" lines "$body" lines]]
                        :when (or (= "json" kind) (get codec kind))
                        [form head sent whole] (endings text)]
                  (let [at (str media " that ends " form)
                        served (fn [run]
                                 (first (held-open (str "Content-Type: " media "\r\n" head "\r\nConnection: close\r\n")
                                                   sent run true)))
                        [result raised] (served
                                         (fn [base]
                                           (let [ctx (make-ctx (plain base) "load")]
                                             (core/oset! ctx :point (vs/jm "response" (vs/jm "kind" kind)))
                                             (core/oset! ctx :spec (spec-of "base" base "path" "a"))
                                             (t/is-nil (second ((core/uget ctx :make-request) ctx)) at)
                                             (let [[_ err] ((core/uget ctx :make-response) ctx)]
                                               [(core/oget ctx :result) err]))))
                        err (or (core/oget result :err) raised)]
                    (t/is-eq (nil? err) whole (str at ": " err))
                    (if whole
                      (t/is-eq (mget (core/oget result :body) k) value at)
                      (let [res (served (fn [base] (client/direct (plain base) (vs/jm "path" "a"))))]
                        (t/is-eq [(mget res "ok") (nil? (mget res "err"))] [false false] (str at ": direct")))))))))
  ;; A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
  (chk "a-direct-request-goes-out-under-its-own-method"
       (fn [] (let [head "Content-Type: application/json\r\nContent-Length: 11\r\nConnection: close\r\n"
                    ask (fn [method base]
                          (client/direct (plain base "allow" (vs/jm "method" (vs/jt "HEAD" "OPTIONS" "PURGE")))
                                         (vs/jm "path" "a" "method" method)))]
                (doseq [[method ^String body id] [["HEAD" "" nil] ["OPTIONS" "{\"id\":\"e1\"}" "e1"]
                                                  ["PURGE" "{\"id\":\"e1\"}" "e1"]]]
                  (let [[res _] (held-open head (.getBytes body "UTF-8") (partial ask method) true)]
                    (t/is-eq [(mget res "ok") (mget (mget res "headers") "x-asked") (mget (mget res "data") "id")]
                             [true method id] (str method ": " (mget res "err")))))
                (let [err (mget (ask "TRACE" "http://127.0.0.1") "err")]
                  (t/is-eq [(:code err) (clojure.string/includes? (str (:msg err)) "\"HEAD,OPTIONS,PURGE\"")]
                           ["spec_method_allow" true] (str err))))))
  ;; As a supplied transport's body may.
  (chk "a-text-whose-read-fails-is-a-failed-read-or-a-cancelled-call"
       (fn [] (doseq [[code cancel] [["response_body_read" false] ["request_aborted" true]]]
                (let [cancelled (atom false)
                      ctx (make-ctx (plain "http://h") "load")
                      in (proxy [java.io.InputStream] []
                           (read
                             ([] (reset! cancelled cancel) (throw (java.io.IOException. "the connection is gone")))
                             ([_] (reset! cancelled cancel) (throw (java.io.IOException. "the connection is gone")))
                             ([_ _ _] (reset! cancelled cancel) (throw (java.io.IOException. "the connection is gone")))))
                      _ (core/oset! (core/oget ctx :ctrl) :signal (fn [] @cancelled))
                      [_ err] (core/read-text ctx (core/make-response (vs/jm "status" 200 "headers" (vs/jm) "body" in)))]
                  (t/is-eq (:code err) code code)
                  (t/is-eq (instance? java.io.IOException (:cause (meta err))) (not cancel) (str code " cause"))))))
  ;; The server sends one byte past the bound, or a longer length alone.
  (chk "a-text-past-limit-buffer-is-let-go-before-its-server-ends-it"
       (fn [] (let [long-text (apply str (repeat 65 "x"))
                    packed (encoded "gzip" long-text)]
                (doseq [[media kind] [[event-type "json"] ["text/vtt" "raw"]]
                        [head sent] [["" (encoded "" long-text)]
                                     ["Transfer-Encoding: chunked\r\n" (encoded "" (str "41\r\n" long-text "\r\n"))]
                                     ["Content-Length: 65\r\n" (encoded "" "")]
                                     [(str "Content-Encoding: gzip\r\nContent-Length: " (inc (alength packed)) "\r\n") packed]]]
                  (let [[[_ err] left] (held-open (str "Content-Type: " media "\r\n" head) sent #(text-read % kind))]
                    (t/is-eq [(:code err) left] ["response_too_large" true] (str media " " head)))))))
  (chk "a-text-that-fits-limit-buffer-arrives-whole-plain-or-encoded"
       (fn [] (let [fits (apply str (repeat 64 "y"))]
                (doseq [[form encoding] [["" "identity"] ["gzip" "gzip"] ["deflate" "deflate"] ["raw" "deflate"]]]
                  (let [sent (encoded form fits)
                        head (str "Content-Type: text/vtt\r\nContent-Encoding: " encoding "\r\nContent-Length: "
                                  (alength sent) "\r\nConnection: close\r\n")
                        [got _] (held-open head sent #(text-read % "raw"))]
                    (t/is-eq got [fits nil] form)))))))

(defn- event-checks [chk]
  (chk "event-stream-its-text-is-the-record-which-no-response-transform-reads"
       (fn [] (doseq [opname ["load" "create" "update" "patch" "remove"]]
                (let [ctx (event-call opname (event-answer event-text))]
                  (t/is-true (event-result ctx :ok) opname)
                  (t/is-eq (event-result ctx :text) event-text opname)
                  (t/is-deep (event-result ctx :resdata) (event-record event-text) opname)))))
  (chk "event-stream-its-type-counts-in-any-case-and-with-parameters"
       (fn [] (doseq [media [(str event-type "; charset=utf-8") "TEXT/Event-Stream" (str event-type ";x=y")]]
                (t/is-deep (event-result (event-call "create" (event-answer event-text :media media)) :resdata)
                           (event-record event-text) media))))
  (chk "event-stream-an-empty-one-is-an-empty-text-and-a-204-has-none"
       (fn [] (let [blank (event-call "load" (event-answer ""))
                    none (event-call "load" (event-answer "" :status 204))]
                (t/is-true (event-result blank :ok) "empty")
                (t/is-deep (event-result blank :resdata) (event-record "") "empty")
                (t/is-true (event-result none :ok) "a 204")
                (t/is-nil (event-result none :resdata) "a 204"))))
  ;; A server may send plain JSON under this type, which has always given its
  ;; record.
  (chk "event-stream-a-body-that-is-one-json-value-is-its-record-not-a-text"
       (fn [] (let [json (vs/jm "item" (vs/jm "id" "e1"))
                    ctx (event-call "load" (event-answer "{\"item\": {\"id\": \"e1\"}}" :json json))]
                (t/is-deep (event-result ctx :resdata) (vs/jm "id" "e1") "record"))))
  (chk "event-stream-one-a-transport-hands-over-is-read-once-and-let-go-past-the-bound"
       (fn [] (let [[two] (event-chunks "data: one\n\n" "data: two\n\n")
                    [one] (event-chunks "{\"item\": {\"id\":" " \"e1\"}}")
                    [over seen] (apply event-chunks (repeat 3 (apply str (repeat 40 "x"))))]
                (t/is-deep (event-result (event-call "load" two) :resdata)
                           (event-record "data: one\n\ndata: two\n\n") "its chunks")
                (t/is-deep (event-result (event-call "load" one) :resdata) (vs/jm "id" "e1") "one JSON value")
                (t/is-eq (:code (event-result (event-call "load" over (event-bound)) :err))
                         "response_too_large" "past the bound")
                (t/is-eq @seen [2 1] "chunks read, and times let go"))))
  (chk "event-stream-a-list-another-type-and-a-failed-status-keep-their-errors"
       (fn [] (doseq [[opname status media code] [["list" 200 event-type "response_content_type"]
                                                  ["load" 200 "text/html" "response_content_type"]
                                                  ["load" 200 "text/plain" "response_content_type"]
                                                  ["load" 401 event-type "request_status"]]]
                (let [ctx (event-call opname (event-answer event-text :status status :media media))
                      err (event-result ctx :err)]
                  (t/is-false (event-result ctx :ok) media)
                  (t/is-eq (:code err) code media)
                  (t/is-true (clojure.string/includes? (str (:msg err)) "body: event: ping") (:msg err))))))
  (chk "event-stream-it-is-held-to-limit-buffer"
       (fn [] (let [text (apply str (repeat 64 "x"))]
                (t/is-deep (event-result (event-call "load" (event-answer text) (event-bound)) :resdata)
                           (event-record text) "at the bound")
                (t/is-eq (:code (event-result (event-call "load" (event-answer (str text "x")) (event-bound)) :err))
                         "response_too_large" "past it"))))
  (chk "event-stream-a-cleaned-copy-masks-a-secret-in-it-and-calls-it-no-file"
       (fn [] (let [secret "PIPELINE-STREAM-a1b2c3d4e5f6"
                    ctx (event-call "load" (event-answer (str "data: " secret "\n\n"))
                                    (vs/jm "clean" (vs/jm "values" (vs/jt secret) "mask" "[redacted]")))]
                (t/is-deep ((core/uget ctx :clean) ctx (event-result ctx :body))
                           (event-record "data: [redacted]\n\n") "the copy"))))
  (chk "event-stream-only-a-json-failure-of-a-transport-falls-back-to-the-text"
       (fn [] (doseq [[fails want] [[#(throw (ex-info "json: unexpected input at 0" {})) (event-record "")]
                                    [#(throw (java.io.IOException. "reset")) "response_body_read"]
                                    [#(core/sdk-throw (core/make-error-obj "boom" "boom")) "boom"]]]
                (let [ctx (event-call "load" (doto (event-answer "") (.put "json" fails)))
                      err (event-result ctx :err)]
                  (t/is-deep (if err (:code err) (event-result ctx :resdata)) want (str want))))))
  (chk "event-stream-direct-answers-its-text-as-the-data"
       (fn [] (let [direct (fn [answer]
                             (client/direct (event-client answer nil)
                                            (vs/jm "method" "POST" "path" "/thing" "body" (vs/jm "stream" true))))]
                (doseq [text [event-text ""]]
                  (let [res (direct (event-answer text :media (str event-type "; charset=utf-8")))]
                    (t/is-eq (mget res "ok") true "ok")
                    (t/is-eq (mget res "data") text "data")
                    (t/is-eq (mget res "text") text "text")
                    (t/is-nil (mget res "err") "error")))
                (t/is-deep (mget (direct (event-answer "{\"id\": \"e1\"}" :json (vs/jm "id" "e1"))) "data")
                           (vs/jm "id" "e1") "one JSON value")
                (doseq [[status media said] [[200 "text/html" "expected JSON, got text/html"]
                                             [401 event-type "request: 401: ERR"]]]
                  (let [res (direct (event-answer event-text :status status :media media))
                        msg (str (:msg (mget res "err")))]
                    (t/is-eq (mget res "ok") false media)
                    (t/is-eq (core/err-status (mget res "err")) status media)
                    (t/is-true (clojure.string/includes? msg said) msg))))))
  (chk "a-failed-graphql-request-gives-the-code-of-the-kind-its-server-names"
       (fn [] (doseq [[error code missing] [[(vs/jm "type" "NOT_FOUND" "message" "No such thing") "request_notfound" true]
                                            [(vs/jm "extensions" (vs/jm "code" "THROTTLED") "message" "Too fast")
                                             "request_ratelimit" false]
                                            [(vs/jm "message" "No kind") "request_graphql" false]]]
                (let [answer (event-answer "{}" :media "application/json" :json (vs/jm "errors" (vs/jt error)))
                      res (client/graphql (event-client answer nil) "query { a }")
                      err (mget res "err")]
                  (t/is-eq (mget res "ok") false "ok")
                  (t/is-eq [(core/err-code err) (core/err-status err) (core/not-found? err)] [code 200 missing] code)
                  (t/is-eq (core/err-msg err) (str "ProjectNameSDK: graphql: " (mget error "message")) "message"))))))

;; ---- a transform that is one path ----

(defn- path-record [] (vs/jm "id" "item0" "list" (vs/jt 1 (vs/jm "deep" 2.5)) "none" nil))

(defn- path-change! [record]
  (.put ^java.util.Map (nth (vs/getprop record "list") 1) "deep" "changed")
  (.put ^java.util.Map record "id" "changed"))

;; Gives each operation an endpoint of the test's own. Its hooks are the
;; test's alone, so no feature of the project takes a part.
(defn- path-client [& {:keys [clean res hook before record on]
                       :or {clean true res "`body.items`" hook (fn [_]) before (fn [_]) record path-record on {}}}]
  (let [off #(vs/jm "active" false)
        sent (atom [])
        asked (atom nil)
        seen (atom nil)
        fetch (fn [url fetchdef]
                (reset! asked (into [url (vs/getprop fetchdef "body")]
                                    (map #(vs/getprop (vs/getprop fetchdef "headers") %) ["v" "w"])))
                (swap! sent conj (vs/getprop fetchdef "body"))
                [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm) "json" (fn [] (vs/jm "items" (record)))) nil])
        features (doto ^java.util.Map (vs/jm "cache" (off) "retry" (off)) (.putAll on))
        sdk (client/make-sdk (t/at-path (vs/jm "base" "http://path.test" "auth" (off) "clean" (vs/jm "active" clean)
                                               "feature" features
                                               "system" (vs/jm "fetch" fetch))))]
    (reset! (:features sdk)
            [(atom {:name "driver" :active true
                    "PrePoint" (fn [ctx]
                                 (reset! seen ctx)
                                 (core/out-set! ctx "point"
                                                (vs/jm "method" (if (= "load" (core/op-name (core/oget ctx :op))) "GET" "POST")
                                                       "parts" (vs/jt "a") "params" (vs/jt) "args" (vs/jm)
                                                       "transform" (vs/jm "req" "`reqdata`" "res" res))))
                    "PreSpec" (fn [ctx] (before ctx))
                    "PreRequest" (fn [ctx] (hook ctx))})])
    {:sdk sdk :sent sent :asked asked :seen seen}))

;; The operation on the first entity that has it: that entity, or nil. match:
;; what the entity starts with, if anything.
(defn- path-run [{:keys [sdk match]} opname arg & [ctrl]]
  (let [entities (vs/getprop (core/oget (core/client-root-ctx sdk) :config) "entity")]
    (some (fn [ename]
            (when (vs/getpath entities (str ename ".op." opname))
              ((requiring-resolve (symbol (str "sdk.entity." ename) opname)) ((t/accessor ename) sdk match) arg ctrl)))
          (vs/keysof entities))))

(defn- path-checks [chk]
  (let [each-op (fn [opnames check]
                  (when-not (some true? (mapv check opnames))
                    (println (str "pipeline: one path skipped, this SDK has none of " opnames))
                    :skipped))]
    (chk "one-path-an-entity-holds-the-record-itself-and-hands-out-copies"
         #(each-op ["load" "create" "update" "patch" "remove"]
                   (fn [opname]
                     (let [run (path-client)]
                       (when-let [ent (path-run run opname (vs/jm))]
                         (t/is-true (identical? @(:_data ent) (mget (event-result @(:seen run) :body) "items"))
                                    (str opname ": the record was copied"))
                         (path-change! ((:data-get ent)))
                         (t/is-deep ((:data-get ent)) (path-record)
                                    (str opname ": a change to what data-get gave reached the entity")))))))
    ;; What a path that leads nowhere gives, and a stored null, is what transform gives.
    (chk "one-path-one-that-leads-nowhere-gives-nothing-and-a-map-is-shaped"
         #(each-op ["load"]
                   (fn [opname]
                     (every? (fn [[form want]]
                               (let [run (path-client :res form)]
                                 (when (path-run run opname nil)
                                   (t/is-deep (event-result @(:seen run) :resdata) want (str form)))))
                             [["`body.nope`" nil] ["`body.items.none`" nil] ["`body.items.list.0`" 1]
                              ["`body.items.id`" "item0"]
                              [(vs/jm "name" "`body.items.id`") (vs/jm "name" "item0")]]))))
    (chk "one-path-a-persistent-record-is-given-as-struct-nodes"
         #(each-op ["load"]
                   (fn [opname]
                     (let [run (path-client :record (fn [] {"id" "item0" "list" [1 {"deep" 2.5}] "none" nil}))]
                       (when-let [ent (path-run run opname nil)]
                         (path-change! (event-result @(:seen run) :resdata))
                         (t/is-eq (vs/getprop ((:data-get ent)) "id") "changed" "the record of the result"))))))
    (chk "one-path-a-body-is-a-copy-which-a-hook-may-write-into"
         #(each-op ["create" "update" "patch"]
                   (fn [opname]
                     (let [hook (atom (fn [_]))
                           run (path-client :hook (fn [ctx] (@hook ctx)))
                           data (path-record)]
                       (when (path-run run opname data)
                         (reset! hook (fn [ctx] (path-change! (core/oget (core/oget ctx :spec) :body))))
                         (path-run run opname data)
                         (t/is-deep data (path-record) (str opname ": a hook changed the data of the caller"))
                         (t/is-eq @(:sent run) ["{\"id\":\"item0\",\"list\":[1,{\"deep\":2.5}],\"none\":null}"
                                                "{\"id\":\"changed\",\"list\":[1,{\"deep\":\"changed\"}],\"none\":null}"]
                                  opname))))))
    (chk "one-path-an-explain-record-holds-data-of-its-own-with-clean-off-too"
         #(each-op ["load"]
                   (fn [opname]
                     (every? (fn [clean]
                               (let [explain (vs/jm)]
                                 (when-let [ent (path-run (path-client :clean clean) opname nil (vs/jm "explain" explain))]
                                   (let [held (mget explain "result")
                                         shown (fn [k] (if clean (mget held k) (core/oget held (keyword k))))]
                                     (doseq [data [(mget (shown "body") "items") (shown "resdata")]]
                                       (t/is-deep data (path-record) (str "clean " clean))
                                       (path-change! data))
                                     (t/is-deep ((:data-get ent)) (path-record)
                                                (str "clean " clean ": a change to the record reached the entity"))))))
                             [true false]))))
    ;; The cache then needs no reading of its own for a miss.
    (chk "an-answer-of-the-sdks-own-transport-holds-what-it-read-of-its-text"
         (fn []
           (let [server (origin-server (java.util.ArrayList.) (fn [_] [200 nil]))]
             (try
               (let [base (str "http://127.0.0.1:" (.getPort (.getAddress server)) "/thing")
                     sdk (client/make-sdk (t/at-path (vs/jm "base" base "auth" (vs/jm "active" false)
                                                            "feature" (vs/jm "cache" (vs/jm "active" false)
                                                                             "retry" (vs/jm "active" false)))))
                     ctx (make-ctx sdk "load")
                     [res err] ((core/uget ctx :fetcher) ctx base (vs/jm "method" "GET" "headers" (vs/jm)))]
                 (t/is-nil err "error")
                 (t/is-true (core/unread-text? res) "the text is to be read again")
                 (t/is-deep ((mget res "json")) (vs/jm "id" "r1") "the value")
                 (t/is-false (core/unread-text? res) "a value that was taken may have changed"))
               (finally (.stop server 0))))))))

;; ---- what a call passes ----

(defrecord Home [street])

(def ^:private day (java.time.Instant/parse "2026-01-02T03:04:05Z"))

;; The body a request goes out with, or its error's code and message.
(defn- sent-body [body & [point]]
  (let [ctx (make-ctx (plain "http://h") "load")]
    (when point (core/oset! ctx :point point))
    (core/oset! ctx :spec (spec-of "base" "http://h" "path" "a" "method" "POST" "body" body
                                   "headers" (vs/jm "content-type" "application/json")))
    (let [[fetchdef err] ((core/uget ctx :make-fetch-def) ctx)]
      (if err (str (:code err) " " (:msg err)) (mget fetchdef "body")))))

;; What a direct call sends, its method, its URL and one header, or its
;; error's code.
(defn- asked [args & options]
  (let [sent (atom nil)
        fetch (fn [url fetchdef]
                (reset! sent [(mget fetchdef "method") url (mget (mget fetchdef "headers") "x-a")])
                [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm) "json" (fn [] (vs/jm))) nil])
        res (client/direct (apply plain "http://h" "system" (vs/jm "fetch" fetch) options) args)]
    (if-let [err (mget res "err")] (:code err) @sent)))

(deftype Key [text] Object (toString [_] text))

;; The cookie header of a call that gives one cookie argument.
(defn- cookies [val]
  (let [ctx (make-ctx (plain "http://h") "load")]
    (core/oset! ctx :reqmatch (vs/jm "q" (values/plain val)))
    (core/oset! ctx :point (vs/jm "args" (vs/jm "cookie" (vs/jt (vs/jm "name" "q" "orig" "q" "kind" "cookie")))))
    (mget ((core/uget ctx :prepare-headers) ctx) "cookie")))

;; What a value goes out as: in the path and a query, a header and a cookie.
(defn- sent-in [val]
  (let [[_ url header] (asked {:path "x/{id}" :params {:id val} :query {:q val} :headers {:x-a val}})]
    [(subs (str url) (+ 2 (.lastIndexOf (str url) "x/"))) header (cookies val)]))

;; An error's code, and its message from the place it names.
(defn- refusal [err]
  (let [said (str (:msg err))] (str (:code err) " " (subs said (max 0 (.indexOf said "the value of "))))))

(defn- no-text [at kind]
  (str "request_param_encode the value of \"" at "\" has no text ("
       (if (string? kind) kind (.getTypeName (class kind))) ")"))

;; The query of a request whose one argument is declared so, or the refusal.
(defn- query-of [val style explode]
  (let [ctx (make-ctx (plain "http://h") "load")]
    (core/oset! ctx :point (vs/jm "args" (vs/jm "query" (vs/jt (vs/jm "name" "q" "orig" "q" "style" style
                                                                      "explode" explode)))))
    (core/oset! ctx :spec (spec-of "base" "http://h" "path" "a" "query" (vs/jm "q" val)))
    (let [[fetchdef err] ((core/uget ctx :make-fetch-def) ctx)]
      (if err (refusal err) (second (clojure.string/split (mget fetchdef "url") #"\?" 2))))))

;; What has no text, with where in it that is and what the error calls it.
(defn- without-text []
  (let [call (fn [] 1)
        self (vs/jm "n" 1)
        ring (vs/jt 1)
        stream (java.io.ByteArrayInputStream. (byte-array [1]))
        source (binary/bytes (byte-array [1]))]
    (.put ^java.util.Map self "self" self)
    (.add ^java.util.List ring ring)
    [[call "" call] [(Object.) "" "java.lang.Object"] [(atom 1) "" "clojure.lang.Atom"] [(byte-array [1]) "" "byte[]"]
     [stream "" stream] [source "" source] [self ".self" "a circular reference"] [ring ".1" "a circular reference"]
     [[self] ".0.self" "a circular reference"] [[2 call] ".1" call] [#{call} ".0" call]
     [{:a (Object.)} ".a" "java.lang.Object"] [{"a" [{:b call}]} ".a.0.b" call] [[[(->Key "r")]] ".0.0" (->Key "r")]
     [[{:k source}] ".0.k" source]]))

;; What a form or a multipart body of one field is sent as, or the error's code
;; and message. The definition declares the field named file binary.
(defn- form-of [kind name val & [style]]
  (let [ctx (make-ctx (plain "http://h") "create")]
    (core/oset! ctx :op (core/make-operation (vs/jm "name" "create" "input" "data")))
    (core/oset! ctx :point (vs/jm "transform" (vs/jm "req" "`reqdata`")
                                  "body" (vs/jm "kind" kind "fields" (vs/jt (vs/jm "name" name "style" style
                                                                                   "binary" (= "file" name))))))
    (core/oset! ctx :reqdata (vs/jm name (values/plain val)))
    (core/oset! ctx :spec (spec-of))
    (let [body ((core/uget ctx :prepare-body) ctx)]
      (cond (core/sdk-error? body) (str (:code body) " " (:msg body))
            (bytes? body) (String. ^bytes body "UTF-8")
            :else body))))

(defn- has-codec? [kind] (fn? (get (core/uget (make-ctx (plain "http://h") "create") :codec) kind)))

;; The text that sends the pairs of a row, as a query, as a form, or as the
;; multipart body that parts them where the sent one does.
(defn- pairs-text [kind pairs & [sent]]
  (if (= "multipart" kind)
    (let [edge (clojure.string/replace (first (clojure.string/split sent #"\r\n" 2)) #"--$" "")]
      (str (apply str (for [pair (re-seq #"[^&]+" pairs)
                            :let [[name text] (clojure.string/split pair #"=" 2)]]
                        (str edge "\r\nContent-Disposition: form-data; name=\"" name "\"\r\n\r\n" text "\r\n")))
           edge "--\r\n"))
    (let [text (clojure.string/replace pairs #"[^=&]+" (fn [part] (vs/escurl part)))]
      (if (= "form" kind) (clojure.string/replace text "%20" "+") text))))

(defn- text-checks [chk]
  (chk "passed-a-list-or-a-map-inside-another-goes-out-as-its-json-text"
       (fn []
         (let [held "{\"t\":\"a\\\"b, c\",\"n\":null,\"d\":\"2026-01-02T03:04:05Z\"}"]
           (doseq [[val items named] [[{:a {:b 1}} ["a" "{\"b\":1}"] [["a" "{\"b\":1}"]]]
                                      [[{:a 1} 2] ["{\"a\":1}" "2"] [["q" "{\"a\":1}"] ["q" "2"]]]
                                      [[(int-array [1 2]) #{3}] ["[1,2]" "[3]"] [["q" "[1,2]"] ["q" "[3]"]]]
                                      [{:a [1 2.5]} ["a" "[1,2.5]"] [["a" "[1,2.5]"]]]
                                      [[[] {}] ["[]" "{}"] [["q" "[]"] ["q" "{}"]]]
                                      [[(vs/jm "t" "a\"b, c" "n" nil "d" day)] [held] [["q" held]]]
                                      [[(->Key "r 2") 2] ["r 2" "2"] [["q" "r 2"] ["q" "2"]]]]
                   :let [pairs (map (fn [[name text]] (str name "=" (vs/escurl text))) named)
                         path (clojure.string/join "," (map vs/escurl items))]]
             (t/is-eq (sent-in val) [(str path "?" (clojure.string/join "&" pairs)) (clojure.string/join "," items)
                                     (clojure.string/join "; " pairs)]
                      path)))))
  (chk "passed-a-list-or-a-map-inside-another-under-each-style-of-a-query"
       (fn []
         (let [one (vs/escurl "{\"b\":1}")
               two (vs/escurl "[1,2]")
               names {:a {:b 1} :c [1 2]}
               items [{:b 1} [1 2] 3]]
           (doseq [[val style explode want]
                   [[names nil nil (str "a=" one "&c=" two)] [names "form" false (str "q=a," one ",c," two)]
                    [items "form" false (str "q=" one "," two ",3")]
                    [items "spaceDelimited" false (str "q=" one "%20" two "%203")]
                    [items "pipeDelimited" false (str "q=" one "%7C" two "%7C3")]
                    [items "tabDelimited" false (str "q=" one "%09" two "%093")]]]
             (t/is-eq (query-of val style explode) want (str style))))))
  (chk "passed-under-deep-object-a-list-of-plain-values-in-a-map-is-its-items"
       (fn []
         (doseq [[val want] [[(int-array [500 1000]) "500,1000"] [["Brand" "a, b"] "Brand,a, b"] [[1 nil true] "1,true"]
                             [[(->Key "r 2") day] "r 2,2026-01-02T03:04:05Z"] [nil ""]]]
           (t/is-eq (query-of {:a val :z 1} "deepObject" nil) (str "q%5Ba%5D=" (vs/escurl want) "&q%5Bz%5D=1") want))
         (doseq [none [[] [nil]]]
           (t/is-eq (query-of {:a none :z 1} "deepObject" nil) "q%5Bz%5D=1" "no item"))
         (t/is-eq (query-of {:a [1 (Object.)]} "deepObject" nil) (no-text "q.a.1" "java.lang.Object") "no text")))
  (chk "passed-under-deep-object-a-list-or-a-map-goes-out-in-brackets"
       (fn []
         (let [kinds (filter has-codec? ["form" "multipart"])
               source (binary/bytes (byte-array [1]))]
           ;; A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
           (doseq [[val sent asked]
                   [["x y" "q=x y"] [{:b 1 "c d" "x y"} "q[b]=1&q[c d]=x y"]
                    [{:b {:d {:e true} :c 2}} "q[b][d][e]=true&q[b][c]=2"]
                    [["x y" 2 false] "q[]=x y&q[]=2&q[]=false"] [(int-array [1 2]) "q[]=1&q[]=2"]
                    [[{:b "p" :c 2} {:b "r"}] "q[0][b]=p&q[0][c]=2&q[1][b]=r"]
                    [[1 {:b 2} "c"] "q[0]=1&q[1][b]=2&q[2]=c"] [[[1 2] [3]] "q[0][]=1&q[0][]=2&q[1][]=3"]
                    [{:b [1 "x y"]} "q[b][]=1&q[b][]=x y" "q[b]=1,x y"] [{:b {:c [1 2]}} "q[b][c][]=1&q[b][c][]=2"]
                    [{:b [{:c 1 :d [2 3]} 4]} "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4"]
                    [{:b [[1] 2]} "q[b][0][]=1&q[b][1]=2"] [[nil 1] "q[]=1"] [[nil {:b 1 :c nil}] "q[1][b]=1"]
                    [{:b nil :c {:d nil} :e [nil]} "" "q[b]="] [{} ""] [[] ""] [{:b {} :c [] :d [{}]} ""]
                    [{:b "" :c [""]} "q[b]=&q[c][]=" "q[b]=&q[c]="]
                    [{:b day :c [{:d 9007199254740993}]} "q[b]=2026-01-02T03:04:05Z&q[c][0][d]=9007199254740993"]]]
             (doseq [explode [nil false]]
               (t/is-eq (or (query-of val "deepObject" explode) "") (pairs-text "query" (or asked sent)) (str val)))
             (doseq [kind kinds :let [said (form-of kind "q" val "deepObject")]]
               (t/is-eq said (pairs-text kind sent said) (str kind " " val))))
           (t/is-eq (query-of {:b (->Key "5") :c [(->Key "6") {:d (->Key "7")}]} "deepObject" nil)
                    (pairs-text "query" "q[b]=5&q[c][0]=6&q[c][1][d]=7") "a text of its own")
           (t/is-eq (query-of {:a [{:b (Object.)}]} "deepObject" nil) (no-text "q.a.0.b" "java.lang.Object") "no text")
           (doseq [kind kinds
                   [name val at found] [["q" [{:b (Object.)}] "q.0.b" "java.lang.Object"]
                                        ["file" {:b source} "file.b" (.getTypeName (class source))]]]
             (t/is-eq (form-of kind name val "deepObject")
                      (str "request_body_encode request body: the value of \"" at "\" has no JSON form (" found ")")
                      (str kind " " at))))))
  (chk "passed-a-raw-request-refuses-a-value-without-a-text"
       (fn []
         (let [sent (atom [])
               fetch (fn [url _]
                       (swap! sent conj url)
                       [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm) "json" (fn [] (vs/jm))) nil])
               sdk (plain "http://h" "system" (vs/jm "fetch" fetch))]
           (doseq [[val at kind] (without-text)
                   :let [want (no-text (str "v" at) kind)]
                   args [{:path "x/{v}" :params {:v val}} {:path "x" :query {:q 1 :v val}}
                         {:path "x" :headers {:v val}} {:path "x" :ctrl {:headers {:v val}}}]
                   :let [res (client/direct sdk args)]]
             (t/is-eq [(mget res "ok") (refusal (mget res "err"))] [false want] (str (keys args)))
             (t/is-eq (try (client/prepare sdk args) (catch Exception e (refusal (core/ex->sdk e)))) want
                      (str "prepare " (keys args))))
           (t/is-eq @sent [] "nothing was sent"))))
  (chk "passed-an-operation-refuses-a-value-without-a-text-by-the-name-its-call-gives-it"
       (fn []
         (doseq [opname ["load" "create" "update" "patch" "remove"]
                 :let [part (atom nil)
                       declared (fn [arg] (vs/jt (vs/jm "name" arg "orig" (str "X-" arg))))
                       before (fn [ctx]
                                (doto ^java.util.Map (core/oget ctx :point)
                                  (.put "parts" (vs/jt "a" "{id}"))
                                  (.put "args" (vs/jm "params" (vs/jt (vs/jm "name" "id" "orig" "id" "reqd" true))
                                                      "query" (declared "filter") "header" (declared "trace")
                                                      "cookie" (declared "sid")))))
                       hook (fn [ctx]
                              (when-let [[place val] @part]
                                (.put ^java.util.Map (core/oget (core/oget ctx :spec) place) "v" val)))
                       run (path-client :before before :hook hook)
                       said (fn [run args & [ctrl]]
                              (try (do (path-run run opname args ctrl) "answered")
                                   (catch Exception e (refusal (core/ex->sdk e)))))]
                 :when (some? (path-run run opname (vs/jm "id" "i1")))]
           (reset! (:sent run) [])
           (doseq [[val at kind] (without-text)
                   ;; A source given as an argument is refused earlier, as one in any field that is not binary.
                   :let [refused? (fn [said name]
                                    (or (= said (no-text (str name at) kind))
                                        (clojure.string/starts-with? said "binary_source_refused ")))]]
             (doseq [name ["id" "filter" "trace" "sid"]
                     :let [args (doto (vs/jm "id" "i1") (.put name val))
                           got (said run args)]]
               (t/is-true (refused? got name) (str opname " " name ": " got)))
             (t/is-eq (said run (vs/jm "id" "i1") (vs/jm "headers" (vs/jm "x-a" val))) (no-text (str "x-a" at) kind)
                      opname)
             (doseq [place [:params :query :headers]]
               (reset! part [place val])
               (t/is-eq (said run (vs/jm "id" "i1")) (no-text (str "v" at) kind) (str opname " " place)))
             (reset! part nil)
             (let [got (said (assoc run :match {:id val}) (vs/jm))]
               (t/is-true (refused? got "id") (str opname " its own match: " got))))
           (t/is-eq @(:sent run) [] (str opname ": nothing was sent")))))
  (chk "passed-test-mode-refuses-it-too-and-retry-does-not-repeat-it"
       (fn []
         (let [waits (atom [])
               has? #(some? (vs/getpath (config/shared-config) (str "feature." %)))
               run (path-client :on (vs/jm "test" (vs/jm "active" true) "cache" (vs/jm "active" (has? "cache"))
                                           "retry" (vs/jm "active" (has? "retry") "sleep" #(swap! waits conj %))))]
           (doseq [opname ["load" "remove"]
                   :let [said (try (when (path-run run opname (vs/jm "q" (Object.))) "answered")
                                   (catch Exception e (refusal (core/ex->sdk e))))]
                   :when (some? said)]
             (t/is-eq said (no-text "q" "java.lang.Object") opname))
           (t/is-eq @waits [] "waits"))))
  (chk "passed-a-form-field-without-a-json-form-is-refused"
       (fn []
         (if-not (has-codec? "form")
           (do (println "pipeline: the fields of a form skipped, this SDK sends none") :skipped)
           (let [self (vs/jm "n" 1)
                 stream (java.io.ByteArrayInputStream. (byte-array [1]))]
             (.put ^java.util.Map self "self" self)
             (t/is-eq (form-of "form" "v" [{:a {:b "r"}} ["a" 2] "b" 5])
                      "v=%7B%22a%22%3A%7B%22b%22%3A%22r%22%7D%7D&v=%5B%22a%22%2C2%5D&v=b&v=5" "its items")
             (doseq [[val at kind] [[(Object.) "" "java.lang.Object"] [self ".self" "a circular reference"]
                                    [[1 (atom 2)] ".1" "clojure.lang.Atom"] [{:at [(byte-array [1])]} ".at.0" "byte[]"]
                                    [stream "" "java.io.ByteArrayInputStream"]]]
               (t/is-eq (form-of "form" "v" val)
                        (str "request_body_encode request body: the value of \"v" at "\" has no JSON form (" kind ")")
                        kind))))))
  (chk "passed-a-file-of-a-multipart-is-taken-or-refused-as-a-whole-body-is"
       (fn []
         (if-not (has-codec? "multipart")
           (do (println "pipeline: the files of a multipart skipped, this SDK sends none") :skipped)
           (let [text (.getBytes "hi" "UTF-8")
                 stream #(java.io.ByteArrayInputStream. text)
                 file (java.io.File. "a.txt")
                 path (.toPath file)]
             (doseq [[val want] [["hi" ["hi"]] [(StringBuilder. "hi") ["hi"]] [text ["hi"]] [(binary/bytes text) ["hi"]]
                                 [7 ["7"]] [2.5 ["2.5"]] [true ["true"]] [{:a [1]} ["{\"a\":[1]}"]] [:open ["open"]]
                                 [day ["2026-01-02T03:04:05Z"]] [["a" nil 2] ["a" "2"]]]
                     :let [body (form-of "multipart" "file" val)
                           parts (keep #(second (clojure.string/split % #"\r\n\r\n" 2))
                                       (clojure.string/split body #"\r\n--"))]]
               (t/is-eq (vec parts) want (str want)))
             (doseq [val [(stream) ["a" (stream)]]]
               (t/is-eq (form-of "multipart" "file" val)
                        (str "binary_feature_inactive The multipart field \"file\" holds a stream, which needs the "
                             "binary feature: pass bytes or a source.")
                        "a stream"))
             (doseq [[val at kind] [[file "" "java.io.File"] [path "" (.getTypeName (class path))]
                                    [(java.nio.ByteBuffer/wrap text) "" "java.nio.HeapByteBuffer"]
                                    [["a" (Object.)] ".1" "java.lang.Object"]
                                    [{:of (stream)} ".of" "java.io.ByteArrayInputStream"]]]
               (t/is-eq (form-of "multipart" "file" val)
                        (str "request_body_encode request body: the value of \"file" at "\" has no JSON form (" kind ")")
                        kind)))))))

(defn- passed-checks [chk]
  (chk "passed-a-value-is-read-as-the-one-json-has-for-it"
       (fn []
         (let [id (java.util.UUID/randomUUID)]
           (doseq [[value want]
                   [[day "2026-01-02T03:04:05Z"] [(java.util.Date/from day) "2026-01-02T03:04:05Z"]
                    [(java.time.LocalDate/of 2026 1 2) "2026-01-02"]
                    [(java.time.LocalDateTime/of 2026 1 2 3 0) "2026-01-02T03:00:00"]
                    [(.atZone ^java.time.Instant day (java.time.ZoneId/of "Asia/Tokyo")) "2026-01-02T12:04:05+09:00"]
                    [(java.time.Year/of 2026) 2026] [(java.time.Duration/ofSeconds 90) "PT1M30S"]
                    [id (str id)] [:open "open"] [:a/b "a/b"] ['sym "sym"] [\c "c"] [(StringBuilder. "text") "text"]
                    [(char-array "hi") "hi"] [java.util.concurrent.TimeUnit/DAYS "DAYS"] [1/2 0.5]
                    [(int-array [1 2]) [1 2]] [(into-array String ["a"]) ["a"]] [#{day} ["2026-01-02T03:04:05Z"]]
                    [[:a 1] ["a" 1]] [(map inc [1 2]) [2 3]] [(eduction (map inc) [1 2]) [2 3]]
                    [(->Home :s) {"street" "s"}] [{:a {:b 1}} {"a" {"b" 1}}] [{1 nil} {"1" nil}]
                    [(java.util.Optional/of :a) "a"] [(java.util.Optional/empty) nil]]]
             (t/is-deep (values/plain value) want (pr-str value))
             (t/is-deep (values/plain (vs/jm "deep" (vs/jt value nil))) {"deep" [want nil]} "within a list in a map")))))
  (chk "passed-a-value-that-needs-no-change-bytes-and-a-stream-stay-the-same-object"
       (fn []
         (let [data (byte-array [1])
               given (vs/jm "a" 1 "b" (vs/jt (vs/jm "c" 2.5)) "bytes" data
                            "stream" (java.io.ByteArrayInputStream. data) "none" nil)
               changed (values/plain (vs/jm "bytes" data "at" day))]
           (t/is-true (identical? given (values/plain given)) "the whole value")
           (t/is-true (identical? data (mget changed "bytes")) "the bytes beside a date")
           (t/is-eq (mget changed "at") "2026-01-02T03:04:05Z" "the date"))))
  (chk "passed-an-operation-reads-its-match-its-data-and-its-control-so"
       (fn []
         (let [ctx (core/make-context (vs/jm "opname" "update" "reqdata" {:due day :tags #{:a}} "reqmatch" {:id :e1}
                                             "ctrl" {:throw false :headers {:x-a 1}})
                                      (core/client-root-ctx (plain "http://h")))
               ctrl (core/oget ctx :ctrl)]
           (t/is-deep (core/oget ctx :reqdata) {"due" "2026-01-02T03:04:05Z" "tags" ["a"]} "the data")
           (t/is-deep (core/oget ctx :reqmatch) {"id" "e1"} "the match")
           (t/is-eq (core/oget ctrl :throw) false "a control value")
           (t/is-deep (core/oget ctrl :headers) {"x-a" 1} "the headers"))))
  (chk "passed-an-entity-holds-what-it-is-given-under-text-names"
       (fn []
         (if-let [ent (an-entity (plain "http://h") {:parent_id "p1"})]
           (do (t/is-deep ((:match-get ent)) {"parent_id" "p1"} "the match it starts with")
               ((:match-set ent) {:id "e1"})
               ((:data-set ent) {:name "one"})
               (t/is-deep ((:match-get ent)) {"id" "e1"} "its match")
               (t/is-deep ((:data-get ent)) {"name" "one"} "its data")
               (t/is-deep (values/plain {:near [ent]}) {"near" [{"name" "one"}]} "an entity in a record"))
           (do (println "pipeline: an entity's names skipped, this SDK has no entity") :skipped))))
  (chk "passed-a-body-of-them-is-written-as-json-and-a-text-goes-as-it-is"
       (fn []
         (doseq [[body want] [[{:at day :nums (double-array [1 0.5])} "{\"at\":\"2026-01-02T03:04:05Z\",\"nums\":[1,0.5]}"]
                              [#{5} "[5]"] [5 "5"] [false "false"] ["a=1" "a=1"] [(StringBuilder. "a=1") "a=1"]
                              [:a "\"a\""]]]
           (t/is-eq (sent-body body) want (pr-str body)))))
  (chk "passed-a-body-with-a-value-json-has-no-form-for-is-refused-and-the-error-names-the-place"
       (fn []
         (let [again (vs/jm "n" 1)]
           (.put ^java.util.Map again "self" again)
           (doseq [[body want] [[{:items [{:v (atom 1)}]} "the value of \"items.0.v\" has no JSON form (clojure.lang.Atom)"]
                                [{:file (byte-array [1])} "the value of \"file\" has no JSON form (byte[])"]
                                [{:f inc} "the value of \"f\" has no JSON form ("]
                                [again "the value of \"self\" has no JSON form (a circular reference)"]]
                   :let [said (str (sent-body body))]]
             (t/is-true (and (clojure.string/starts-with? said "request_body_encode ")
                             (clojure.string/includes? said (str "request body: " want)))
                        said)))))
  (chk "passed-each-of-many-maps-that-hold-each-other-is-read-once"
       (fn []
         ;; Maps that each hold all of them.
         (let [linked #(let [all (vec (repeatedly 40 vs/jm))]
                         (doseq [one all] (.put ^java.util.Map one "near" (java.util.ArrayList. ^java.util.Collection all)))
                         (first all))
               refused? #(and (clojure.string/starts-with? % "request_body_encode ")
                              (clojure.string/includes? % "the value of \"near.0\" has no JSON form (a circular reference)"))
               start (System/nanoTime)
               said (str (sent-body (linked)))]
           (t/is-true (refused? said) said)
           (doseq [opname ["create" "update" "patch"]
                   ;; One that a hook sets as well.
                   hooked [false true]
                   :let [run (path-client :hook (fn [ctx] (when hooked (core/oset! (core/oget ctx :spec) :body (linked)))))
                         said (try (when (path-run run opname (if hooked (vs/jm) (linked))) "sent")
                                   (catch Exception e
                                     (let [err (core/ex->sdk e)] (str (:code err) " " (:msg err)))))]]
             (t/is-true (or (nil? said) (refused? said)) (str opname ": " said)))
           (t/is-true (< (- (System/nanoTime) start) 5000000000) "in time"))))
  (chk "passed-what-a-hook-sets-is-read-as-what-a-call-passes"
       (fn []
         (let [at "2026-01-02T03:04:05Z"
               text "2026-01-02T03%3A04%3A05Z"
               query (str "?v=" text "&w=1&w=2")
               all (vec (repeatedly 40 vs/jm))
               ran (fn [run opname ctrl]
                     (try (when (path-run run opname (vs/jm) ctrl) "sent")
                          (catch Exception e (str (:msg (core/ex->sdk e))))))]
           (doseq [one all] (.put ^java.util.Map one "near" (java.util.ArrayList. ^java.util.Collection all)))
           (doseq [[place want] {:reqdata (str "{\"v\":\"" at "\",\"w\":[1,2]}") :reqmatch query :query query
                                 :params (str "/" text "/1,2") :headers (str " " at " 1,2")
                                 ;; The SDK's own transport writes the text of these.
                                 :spec-headers ""}
                   :let [held (atom {:v (java.time.Instant/parse at) :w [1 2]})
                         opname (if (= :reqdata place) "create" "load")
                         before (fn [ctx]
                                  (case place
                                    (:reqdata :reqmatch) (core/oset! ctx place @held)
                                    :headers (core/oset! (core/oget ctx :ctrl) :headers @held)
                                    nil))
                         hook (fn [ctx]
                                (let [spec (core/oget ctx :spec)]
                                  (when (#{:query :params} place) (core/oset! spec place @held))
                                  (when (= :spec-headers place) (core/oset! spec :headers (values/named @held)))
                                  (when (= :params place)
                                    (core/oset! spec :path (str (core/oget spec :path) "/{v}/{w}")))))
                         run (path-client :before before :hook hook)
                         said (ran run opname nil)]
                   :when (some? said)
                   :let [sent (clojure.string/join " " (into [said] @(:asked run)))
                         _ (swap! held assoc :v (first all))
                         start (System/nanoTime)
                         said (ran run opname (vs/jm "explain" (vs/jm "on" true)))]]
             (t/is-true (clojure.string/includes? sent want) (str place ": " sent))
             (t/is-true (clojure.string/includes? said (str "\"v.near.0\" has no " (if (= :reqdata place) "JSON form" "text")
                                                            " (a circular reference)"))
                        (str place ": " said))
             (t/is-true (< (- (System/nanoTime) start) 5000000000) (str place " in time"))))))
  (chk "passed-a-whole-body-json-has-no-form-for-is-the-transports-to-send"
       (fn []
         (let [body (java.net.http.HttpRequest$BodyPublishers/ofString "a=1")
               said (str (sent-body body (vs/jm "body" (vs/jm "kind" "json"))))
               res (client/direct (plain "http://127.0.0.1:1") {:path "a" :method "POST" :body body})]
           (t/is-true (identical? body (sent-body body)) "as given")
           (t/is-true (clojure.string/starts-with? said "request_body_encode ") said)
           (t/is-eq (:code (mget res "err")) "request_body_encode" "the SDK's own transport"))))
  (chk "passed-a-direct-call-takes-its-arguments-in-any-form-that-holds-names"
       (fn []
         (let [answered (java.net.http.HttpHeaders/of {"x-a" ["one"]}
                                                      (reify java.util.function.BiPredicate (test [_ _ _] true)))
               want (asked (vs/jm "path" "x/{id}" "method" "POST" "headers" (vs/jm "x-a" "one")
                                  "query" (vs/jm "q" (vs/jt 1 2)) "params" (vs/jm "id" 7)))]
           (t/is-true (and (clojure.string/ends-with? (str (second want)) "x/7?q=1&q=2") (= "one" (last want)))
                      (pr-str want))
           (doseq [[headers query params] [[answered [[:q 1] [:q 2]] [[:id 7]]]
                                           [{:x-a "one"} "q=1&q=2" {:id 7}]
                                           [[["x-a" :one]] "?q=1&q=2" {"id" "7"}]]
                   :let [args {:path "x/{id}" :method :post :query query :params params}]]
             (t/is-eq (asked (assoc args :headers headers)) want (pr-str headers))
             (t/is-eq (asked (assoc args :ctrl {:headers headers})) want "in its control")))))
  (chk "passed-a-query-given-as-text-follows-the-one-in-the-path"
       (fn []
         (let [url (str (second (asked {:path "x?z=0#end" :query "q=1"})))]
           (t/is-true (clojure.string/ends-with? url "?z=0&q=1#end") url))))
  (chk "passed-a-direct-call-reads-a-nil-argument-as-one-not-given"
       (fn []
         (t/is-eq (asked {:path nil :method nil :headers nil :query nil :params nil :body nil}) (asked {})
                  "each argument nil")))
  (chk "passed-a-null-in-a-list-or-a-map-of-the-query-goes-out-empty-and-a-null-alone-is-not-sent"
       (fn []
         (let [url (str (second (asked {:path "x" :query {:m {:a 1 :b nil} :q ["a" nil "b"] :z nil}})))]
           (t/is-true (clojure.string/ends-with? url "x?a=1&b=&q=a&q=&q=b") url))))
  (chk "passed-a-list-or-a-map-in-a-path-goes-out-in-the-simple-style-and-an-empty-one-fills-nothing"
       (fn []
         (doseq [[id want] [[["a" "b c"] "a,b%20c"] [(int-array [1 2]) "1,2"] [{:r 1 :g true :n nil} "g,true,r,1"]
                            ["a,b" "a%2Cb"]]
                 :let [url (str (second (asked {:path "x/{id}" :params {:id id}})))]]
           (t/is-true (clojure.string/includes? url (str "x/" want)) url))
         (t/is-eq (asked {:path "x/{id}" :params {:id []}}) "url_param_missing" "an empty list")
         (t/is-eq (asked {:path "x/{id}" :params {:id [".."]}}) "url_param_invalid" "a dot segment")))
  (chk "passed-a-header-goes-out-as-text-whatever-the-call-gives"
       (fn []
         (doseq [[value want] [[5 "5"] [2.5 "2.5"] [false "false"] [["a" 1] "a,1"] [{:a 1} "a,1"]
                               [day "2026-01-02T03:04:05Z"] [:on "on"]]]
           (t/is-eq (last (asked {:path "x" :headers {:x-a value}})) want (pr-str value)))
         (let [ctx (make-ctx (plain "http://h") "load")]
           (core/oset! (core/oget ctx :ctrl) :headers {:Cookie ["a=1" "b=2"]})
           (core/oset! ctx :reqmatch (vs/jm "tags" (vs/jt "a" "b")))
           (core/oset! ctx :point (vs/jm "args" (vs/jm "header" (vs/jt (vs/jm "name" "tags" "orig" "X-Tags"
                                                                              "kind" "header")))))
           (let [headers ((core/uget ctx :prepare-headers) ctx)]
             (t/is-eq (mget headers "Cookie") "a=1; b=2" "cookies")
             (t/is-eq (mget headers "x-tags") "a,b" "an argument")))))
  ;; A double holds 2**53 and the number after it as one.
  (chk "passed-a-number-goes-out-as-javascript-writes-it"
       (fn []
         (doseq [[value want] [[12345678.9 "12345678.9"] [0.0005 "0.0005"] [0.00005 "0.00005"] [0.000001 "0.000001"]
                               [0.0000005 "5e-7"] [-0.0000000015 "-1.5e-9"] [1767225600.123456 "1767225600.123456"]
                               [(+ 0.1 0.2) "0.30000000000000004"] [2.0 "2"] [-0.0 "0"] [1e20 "100000000000000000000"]
                               [123456789012345683968.0 "123456789012345680000"] [1e21 "1e+21"] [1.5e300 "1.5e+300"]
                               [(float 0.1) "0.1"] [1/8 "0.125"] [9007199254740993 "9007199254740993"]
                               [18446744073709551615N "18446744073709551615"] [0.00005M "0.00005"] [5E-7M "5e-7"]
                               [1E+3M "1000"] [2.50M "2.50"] [1E+30M "1e+30"]
                               [12345678901234567890.5M "12345678901234567890.5"]]
                 :let [text (vs/escurl want)
                       [_ url header] (asked {:path "x/{id}" :params {:id value} :query {:q [value 1]}
                                              :headers {:x-a value}})
                       ctx (make-ctx (plain "http://h") "load")]]
           (core/oset! ctx :reqmatch (vs/jm "sid" value))
           (core/oset! ctx :point (vs/jm "args" (vs/jm "cookie" (vs/jt (vs/jm "name" "sid" "orig" "sid"
                                                                              "kind" "cookie")))))
           (t/is-true (clojure.string/ends-with? (str url) (str "x/" text "?q=" text "&q=1")) (str want " " url))
           (t/is-eq [header (mget ((core/uget ctx :prepare-headers) ctx) "cookie") (binary/item-text value)]
                    [want (str "sid=" text) want] "a header, a cookie and a form"))))
  (chk "passed-a-number-that-is-a-credential-is-a-secret-in-each-of-its-texts"
       (fn []
         (let [ctx (make-ctx (plain "http://h") "load")]
           (core/oset! ctx :cleancfg (core/make-clean-config (vs/jm "keys" (vs/jt "apikey"))))
           (core/u-clean-add-sensitive ctx (vs/jm "apikey" 0.00005))
           (doseq [text [(str 0.00005) (vs/stringify 0.00005) "0.00005"]]
             (t/is-eq ((core/uget ctx :clean) ctx (str "q=" text)) "q=[redacted]" text)))))
  (chk "passed-a-direct-call-refuses-an-argument-that-holds-no-names"
       (fn [] (doseq [[k value] {:headers "X-A: 1" :query 5 :params ["id"]}]
                (t/is-eq (asked {:path "x" k value}) "request_args_invalid" (str k)))))
  (chk "passed-the-headers-and-params-options-take-the-same-forms"
       (fn []
         (if-not (every? #(:active (core/OPTION %)) ["headers" "params"])
           (do (println "pipeline: the forms of an option skipped, this SDK settles one of the two") :skipped)
           (let [want (asked {:path "x/{id}"} "headers" (vs/jm "x-a" "one") "params" (vs/jm "id" 7))]
             (t/is-true (and (clojure.string/ends-with? (str (second want)) "x/7") (= "one" (last want))) (pr-str want))
             (doseq [[headers params] [[{:x-a "one"} {:id 7}] [[["x-a" "one"]] [[:id 7]]]]]
               (t/is-eq (asked {:path "x/{id}"} "headers" headers "params" params) want (pr-str headers))))))))

(defn run [rec]
  (let [sdk (client/test-sdk nil nil)
        utility (core/get-utility sdk)]
    (letfn [(chk [name thunk] (t/run-check rec name thunk))]

      ;; ---- fetcher ----
      ;; Nothing listens on port 9: a request the guard let through fails there.
      (chk "fetcher-getonly-guard"
           (fn [] (let [out (if (= "TRUE" (System/getenv "VOXGIG_GETONLY_GUARD")) (getonly-probe) (getonly-child))]
                    (t/is-true (clojure.string/starts-with?
                                out "fetch_getonly_block [GET-ONLY GUARD] blocked POST /planet/p1\n") out)
                    (t/is-true (clojure.string/ends-with? (clojure.string/trim out) "\nsent") out)
                    (t/is-true (not (clojure.string/includes? out "GUARDKEY01")) out))))

      (chk "fetcher-redirect" redirect-check)
      (chk "fetcher-redirect-again" redirect-again-check)
      (chk "fetcher-redirect-credential" #(with-origins redirect-credential-check))
      (chk "fetcher-redirect-same-origin" #(with-origins redirect-same-origin-check))
      (chk "fetcher-redirect-body" #(with-origins redirect-body-check))
      (chk "fetcher-redirect-limit" #(with-origins redirect-limit-check))
      (chk "fetcher-tls-trust-reads-an-options-map"
           (fn [] (let [pin (apply str (repeat 64 "a"))
                        opts (fn [fp ca] (t/at-path (vs/jm "tls" (vs/jm "fingerprint" fp "ca" ca))))]
                    (t/is-nil (core/tls-trust (opts "" "")) "neither")
                    (t/is-eq (core/tls-trust (opts (str "sha256:" pin) "")) (core/tls-trust pin "") "pin")
                    (t/is-eq (core/tls-trust (opts "zz" "")) (core/tls-trust "zz" "") "not a pin"))))

      ;; ---- direct ----
      ;; direct() hands on no reader, so it lets go of the answer it ends with,
      ;; and of one returned beside an error.
      (chk "direct-lets-go-once-an-answer-it-does-not-read"
           (fn [] (let [answer (fn [status released & [as]]
                                 (let [in (proxy [java.io.ByteArrayInputStream] [(.getBytes "held" "UTF-8")]
                                            (close [] (swap! released inc)))]
                                   (cond-> (vs/jm "status" status "statusText" "X" (if (= :body as) "body" "stream") in
                                                  "headers" (vs/jm "content-type" "application/octet-stream"))
                                     (= :cancel as) (doto (.put "cancel" (fn [] (.close ^java.io.Closeable in)))))))
                        sent (fn [reply]
                               (let [released (atom 0)
                                     sdk (client/make-sdk (t/at-path (vs/jm "base" "http://direct.test/api"
                                                                            "auth" (vs/jm "active" false)
                                                                            ;; A cache would read the answer itself, and retry ask for another.
                                                                            "feature" (vs/jm "cache" (vs/jm "active" false) "retry" (vs/jm "active" false))
                                                                            "utility" (vs/jm "fetcher" (fn [_ _ _] (reply released))))))]
                                 (client/direct sdk (vs/jm "path" "/thing"))
                                 @released))]
                    (t/is-eq {"no content" (sent (fn [r] [(answer 204 r) nil]))
                              "a stream" (sent (fn [r] [(answer 200 r) nil]))
                              "a body" (sent (fn [r] [(answer 200 r :body) nil]))
                              "its own cancel" (sent (fn [r] [(answer 200 r :cancel) nil]))
                              "beside an error" (sent (fn [r] [(answer 200 r) (core/make-error-obj "boom" "boom")]))}
                             {"no content" 1 "a stream" 1 "a body" 1 "its own cancel" 1 "beside an error" 1}
                             "the answers were let go"))))

      ;; ---- make-point ----
      (chk "point-rejects-disallowed-op"
           (fn [] (let [ctx (make-ctx sdk "nope")
                        [_ err] ((core/uget ctx :make-point) ctx)]
                    (t/is-eq (:code err) "point_op_allow" "code"))))
      (chk "an allow list entry may name an action: <entity>.<op>:<action>"
           (fn [] (let [plain (vs/jm "method" "GET" "parts" (vs/jt "episode" "{id}") "select" (vs/jm "exist" (vs/jt "id")))
                        audio (vs/jm "method" "GET" "parts" (vs/jt "episode" "{id}" "audio")
                                     "select" (vs/jm "exist" (vs/jt "id") "$action" "audio"))
                        point (fn [allow reqmatch]
                                (let [ctx (make-ctx sdk "load")]
                                  (core/oset! ctx :op (core/make-operation
                                                        (vs/jm "name" "load" "entity" "episode" "input" "match"
                                                               "points" (vs/jt plain audio))))
                                  (core/oset! ctx :options (t/at-path (vs/jm "allow" (vs/jm "op" (vs/jt allow)))))
                                  (core/oset! ctx :reqmatch reqmatch)
                                  (core/oset! ctx :match (vs/jm))
                                  (let [[out err] ((core/uget ctx :make-point) ctx)]
                                    (if (some? err) (:code err) out))))
                        a #(vs/jm "$action" "audio" "id" "e1")
                        r #(vs/jm "id" "e1")]
                    (t/is-true (identical? audio (point "episode.load:audio" (a))) "action named")
                    (t/is-eq (point "episode.load:audio" (r)) "point_op_allow" "plain refused")
                    (t/is-true (identical? audio (point "Episode.Load:AUDIO" (a))) "any case")
                    (t/is-eq (point "episode.load:video" (a)) "point_op_allow" "other action")
                    (t/is-true (identical? audio (point "episode.load" (a))) "operation admits action")
                    (t/is-true (identical? audio (point "load" (a))) "op admits action")
                    (t/is-true (identical? plain (point "load" (r))) "op admits plain")
                    (t/is-eq (point "list" (r)) "point_op_allow" "other op"))))
      (chk "a path parameter inside a segment is one that the call must fill"
           (fn [] (let [inside (fn [path & names]
                                 (vs/jm "method" "GET" "parts" (vs/jt "air" path)
                                        "args" (vs/jm "params" (apply vs/jt (map #(vs/jm "name" % "reqd" true) names)))
                                        "select" (vs/jm "exist" (apply vs/jt (concat names ["key"])))))
                        pair (inside "at?city={city}&country={country}" "city" "country")
                        code (inside "in?code={code}" "code")
                        chosen (fn [reqmatch]
                                 (let [ctx (make-ctx sdk "list")]
                                   (core/oset! ctx :op (core/make-operation
                                                         (vs/jm "name" "list" "entity" "air" "input" "match"
                                                                "points" (vs/jt pair code))))
                                   (core/oset! ctx :options (t/at-path (vs/jm "allow" (vs/jm "op" (vs/jt "list")))))
                                   (core/oset! ctx :reqmatch reqmatch)
                                   (core/oset! ctx :match (vs/jm))
                                   ((core/uget ctx :make-point) ctx)))
                        [_ refused] (chosen (vs/jm "city" "a"))]
                    (t/is-true (identical? code (first (chosen (vs/jm "code" "c1")))) "a code")
                    (t/is-true (identical? pair (first (chosen (vs/jm "city" "a" "country" "b")))) "a city and a country")
                    (t/is-eq (:code refused) "point_no_match" "a city alone")
                    (t/is-true (clojure.string/includes? (str (:msg refused)) "(missing: country)") (str (:msg refused))))))
      (chk "point-rejects-no-endpoints"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (set-points! ctx (vs/jt))
                    (let [[_ err] ((core/uget ctx :make-point) ctx)]
                      (t/is-eq (:code err) "point_no_points" "code")))))
      (chk "point-returns-single-point"
           (fn [] (let [ctx (make-ctx sdk "load")
                        point (vs/jm "parts" (vs/jt "a") "args" (vs/jm "params" (vs/jt)))]
                    (set-points! ctx (vs/jt point))
                    (let [[out err] ((core/uget ctx :make-point) ctx)]
                      (t/is-nil err "no err")
                      (t/is-true (identical? out point) "same point")))))
      (chk "point-short-circuits-preset"
           (fn [] (let [ctx (make-ctx sdk "load")
                        preset (vs/jm "parts" (vs/jt "a"))]
                    (core/out-set! ctx "point" preset)
                    (let [[out err] ((core/uget ctx :make-point) ctx)]
                      (t/is-nil err "no err")
                      (t/is-true (identical? out preset) "preset")))))
      ;; A feature (rbac) places an error in out.point; make-point
      ;; must surface it before any network use.
      (chk "point-surfaces-feature-error"
           (fn [] (let [ctx (make-ctx sdk "load")
                        denial (core/ctx-error ctx "rbac_denied" "denied")]
                    (core/out-set! ctx "point" denial)
                    (let [[out err] ((core/uget ctx :make-point) ctx)]
                      (t/is-nil out "no point")
                      (t/is-eq (:code err) "rbac_denied" "denied")))))

      ;; ---- make-spec ----
      (chk "spec-short-circuits-preset"
           (fn [] (let [ctx (make-ctx sdk "load")
                        preset (spec-of "method" "GET")]
                    (core/out-set! ctx "spec" preset)
                    (let [[out err] ((core/uget ctx :make-spec) ctx)]
                      (t/is-nil err "no err")
                      (t/is-true (identical? out preset) "preset")))))

      ;; ---- make-response ----
      (chk "response-guards-missing"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! ctx :spec nil) (core/oset! ctx :response (resp 200 nil nil)) (core/oset! ctx :result (core/make-result (vs/jm)))
                    (t/is-eq (:code (second ((core/uget ctx :make-response) ctx))) "response_no_spec" "no spec")
                    (let [ctx2 (make-ctx sdk "load")]
                      (core/oset! ctx2 :spec (spec-of)) (core/oset! ctx2 :response nil) (core/oset! ctx2 :result (core/make-result (vs/jm)))
                      (t/is-eq (:code (second ((core/uget ctx2 :make-response) ctx2))) "response_no_response" "no resp"))
                    (let [ctx3 (make-ctx sdk "load")]
                      (core/oset! ctx3 :spec (spec-of)) (core/oset! ctx3 :response (resp 200 nil nil)) (core/oset! ctx3 :result nil)
                      (t/is-eq (:code (second ((core/uget ctx3 :make-response) ctx3))) "response_no_result" "no result")))))
      (chk "response-4xx-sets-err-copies-headers"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! ctx :spec (spec-of)) (core/oset! ctx :response (resp 404 nil (vs/jm "x-a" "1"))) (core/oset! ctx :result (core/make-result (vs/jm)))
                    (let [[_ err] ((core/uget ctx :make-response) ctx) result (core/oget ctx :result)]
                      (t/is-nil err "no err tuple")
                      (t/is-some (core/oget result :err) "result err")
                      (t/is-eq (core/oget result :status) 404 "404")
                      (t/is-eq (mget (core/oget result :headers) "x-a") "1" "header")
                      (t/is-eq (core/oget result :ok) false "not ok")))))
      (chk "response-2xx-parses-body-ok"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! ctx :spec (spec-of)) (core/oset! ctx :response (resp 200 (vs/jm "v" 1) nil)) (core/oset! ctx :result (core/make-result (vs/jm)))
                    ((core/uget ctx :make-response) ctx)
                    (t/is-eq (core/oget (core/oget ctx :result) :ok) true "ok")
                    (t/is-deep (core/oget (core/oget ctx :result) :body) (vs/jm "v" 1) "body"))))
      (chk "response-records-explain"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! (core/oget ctx :ctrl) :explain (vs/jm))
                    (core/oset! ctx :spec (spec-of)) (core/oset! ctx :response (resp 200 (vs/jm "v" 2) nil)) (core/oset! ctx :result (core/make-result (vs/jm)))
                    ((core/uget ctx :make-response) ctx)
                    (t/is-some (mget (core/oget (core/oget ctx :ctrl) :explain) "result") "explain result"))))

      ;; A failed call's answer that offers no json: no step reads its body.
      (chk "response-lets-go-once-an-unread-answer-to-a-failed-call"
           (fn [] (let [shape (fn [status kind & [as]]
                                (let [released (atom 0)
                                      ctx (make-ctx sdk "load")
                                      res (vs/jm "status" status "statusText" "X" "body" "body" "headers" (vs/jm)
                                                 "cancel" (fn [] (swap! released inc)))]
                                  (when (= :json as) (.put ^java.util.Map res "json" (fn [] (vs/jm))))
                                  (when (= :err as) (.put ^java.util.Map res "err" (core/make-error-obj "own" "own")))
                                  (core/oset! ctx :point (vs/jm "response" (vs/jm "kind" kind)))
                                  (core/oset! ctx :spec (spec-of)) (core/oset! ctx :response (core/make-response res))
                                  (core/oset! ctx :result (core/make-result (vs/jm)))
                                  ((core/uget ctx :make-response) ctx)
                                  (t/is-some (core/oget (core/oget ctx :result) :err) (str status " " kind ": the call failed"))
                                  @released))]
                    (t/is-eq {"its own error" (shape 200 "raw" :err)
                              "a failed status" (shape 503 "json")
                              "read by its json" (shape 503 "json" :json)}
                             {"its own error" 1 "a failed status" 1 "read by its json" 0}
                             "the answers were let go"))))

      ;; ---- make-result ----
      (chk "result-guards-missing"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! ctx :spec nil) (core/oset! ctx :result (core/make-result (vs/jm)))
                    (t/is-eq (:code (second ((core/uget ctx :make-result) ctx))) "result_no_spec" "no spec")
                    (let [ctx2 (make-ctx sdk "load")]
                      (core/oset! ctx2 :spec (spec-of)) (core/oset! ctx2 :result nil)
                      (t/is-eq (:code (second ((core/uget ctx2 :make-result) ctx2))) "result_no_result" "no result")))))
      (chk "result-list-wraps-into-entities"
           (fn [] (let [made (atom [])
                        ctx (core/make-context (vs/jm "opname" "list" "client" sdk "utility" utility
                                                      "entity" {:make (fn [] {:data-set (fn [d] (swap! made conj d))})}) nil)]
                    (core/oset! ctx :spec (spec-of))
                    (core/oset! ctx :result (core/make-result (vs/jm "ok" true "resdata" (vs/jt (vs/jm "a" 1) (vs/jm "a" 2)))))
                    (let [[result err] ((core/uget ctx :make-result) ctx)]
                      (t/is-nil err "no err")
                      (t/is-eq (vs/size (core/oget result :resdata)) 2 "2")
                      (t/is-eq (count @made) 2 "made 2")))))
      (chk "result-empty-list"
           (fn [] (let [ctx (core/make-context (vs/jm "opname" "list" "client" sdk "utility" utility
                                                     "entity" {:make (fn [] {:data-set (fn [_])})}) nil)]
                    (core/oset! ctx :spec (spec-of))
                    (core/oset! ctx :result (core/make-result (vs/jm "ok" true "resdata" (vs/jt))))
                    (let [[result _] ((core/uget ctx :make-result) ctx)]
                      (t/is-eq (vs/size (core/oget result :resdata)) 0 "empty")))))

      ;; ---- listed records ----
      (chk "list-record-holds-the-client-utility"
           (fn [] (let [sdk (client/test-sdk nil nil)
                        ent (an-entity sdk)]
                    (if (nil? ent)
                      (println "list-record-holds-the-client-utility: skipped, this SDK has no entity")
                      (let [fired (atom [])
                            hook (fn [name] (fn [_ctx] (swap! fired conj name)))
                            _ (swap! (core/client-features sdk) conj
                                     (atom {:name "listed" :active true
                                            "PostConstructEntity" (hook "PostConstructEntity")
                                            "SetData" (hook "SetData") "GetData" (hook "GetData")}))
                            ctx (core/make-context (vs/jm "opname" "list" "entity" ent) (core/client-root-ctx sdk))
                            items (fn [] (vs/jt (vs/jm "id" "item0") (vs/jm "id" "item1") (vs/jm "id" "item2")))]
                        (core/oset! ctx :spec (spec-of))
                        (core/oset! ctx :result (core/make-result (vs/jm "ok" true "resdata" (items))))
                        (let [[result err] ((core/uget ctx :make-result) ctx)
                              listed (vec (core/oget result :resdata))
                              counts (mapv (fn [name] (count (filter #{name} @fired)))
                                           ["PostConstructEntity" "SetData" "GetData"])]
                          (t/is-nil err "no err")
                          (t/is-eq counts [3 3 0] "PostConstructEntity, SetData and GetData for 3 records")
                          (t/is-eq (count listed) 3 "3 entities")
                          (doseq [[i e] (map-indexed vector listed)]
                            (t/is-true (identical? (core/client-utility sdk) (:_utility e))
                                       (str "listed record " i " holds a utility of its own, not the client's"))
                            (t/is-eq (vs/jsonify ((:data-get e))) (vs/jsonify (vs/getelem (items) i))
                                     (str "listed record " i)))))))))

      ;; ---- an answer and its body ----
      ;; A transport may answer with its json alone, as the README's does.
      (let [item (fn [] (vs/jm "id" "mock01"))
            fails (fn [] (core/json-parse "no json"))
            cut (fn [] (throw (java.io.IOException. "cut off")))
            outcome (fn [ok body err] (vs/jt ok body (when err (or (:code err) (ex-message err)))))
            ;; What an operation and a raw request make of an answer, twice each,
            ;; and the calls of its json.
            answered (fn [more json feature]
                       (let [calls (atom 0)
                             fetch (fn [_url _fetchdef]
                                     [(doto ^java.util.Map (vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm)
                                                                  "json" (fn [] (swap! calls inc) (json)))
                                        (.putAll ^java.util.Map more))
                                      nil])
                             live (client/make-sdk (t/at-path (vs/jm "base" "http://h" "auth" (vs/jm "active" false)
                                                                     "feature" feature "system" (vs/jm "fetch" fetch))))
                             operate (fn []
                                       (let [ctx (make-ctx live "load")]
                                         (core/oset! ctx :spec (spec-of "base" "http://h" "path" "a"))
                                         ((core/uget ctx :make-request) ctx)
                                         ((core/uget ctx :make-response) ctx)
                                         (let [result (core/oget ctx :result)]
                                           (outcome (core/oget result :ok) (core/oget result :body) (core/oget result :err)))))
                             ask (fn []
                                   (let [res (client/direct live (vs/jm "path" "b"))]
                                     (t/is-eq (mget res "status") (or (mget more "status") 200) "the status direct gives")
                                     (outcome (mget res "ok") (mget res "data") (mget res "err"))))]
                         [(vs/jt (operate) (ask) (operate) (ask)) @calls]))
            read (vs/jt true (item) nil)
            none (vs/jt true nil nil)
            refused (fn [code] (vs/jt false nil code))
            unreadable (refused "response_json_invalid")
            unread (refused "response_body_read")
            failed (refused "request_status")
            carried (some? (vs/getprop (vs/getprop (config/shared-config) "feature") "cache"))]
        ;; The calls are those without the cache and with it.
        (doseq [[name more json operation direct calls cached]
                [["names-no-body" (vs/jm) item read read 4 2]
                 ["nil-body" (vs/jm "body" nil) item none none 0 0]
                 ["status-204" (vs/jm "status" 204) item none none 0 0]
                 ["no-length" (vs/jm "headers" (vs/jm "Content-Length" "0")) item none none 0 0]
                 ["json-fails" (vs/jm) fails unreadable unreadable 4 4]
                 ["body-cut-off" (vs/jm) cut unread unread 4 4]
                 ["http-failure" (vs/jm "status" 500) fails failed failed 4 4]
                 ["http-failure-cut-off" (vs/jm "status" 500) cut failed failed 4 4]
                 ["http-failure-body" (vs/jm "status" 500 "body" "x") fails failed failed 4 4]]
                through [false true]
                :when (or carried (not through))]
          (chk (str "answer-" name (when through "-through-the-cache"))
               ;; A project may start retry or the cache for every client.
               (fn [] (let [feature (vs/jm "retry" (vs/jm "active" false) "cache" (vs/jm "active" through "ttl" 10000))
                            [got count] (answered more json feature)]
                        (t/is-deep got (vs/jt operation direct operation direct) name)
                        (t/is-eq count (if through cached calls) "calls of json"))))))

      ;; ---- make-request ----
      (chk "request-guards-missing-spec"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! ctx :spec nil)
                    (t/is-eq (:code (second ((core/uget ctx :make-request) ctx))) "request_no_spec" "no spec"))))
      (chk "request-transport-error-lands-on-response"
           (fn [] (let [boom (core/make-error-obj "boom" "boom")
                        u (core/get-utility sdk) _ (core/oset! u :fetcher (fn [_c _u _f] [nil boom]))
                        ctx (core/make-context (vs/jm "opname" "load" "client" sdk "utility" u) nil)]
                    (core/oset! ctx :options (core/client-options sdk))
                    (core/oset! ctx :spec (spec-of "base" "http://h" "path" "a"))
                    (let [[response err] ((core/uget ctx :make-request) ctx)]
                      (t/is-nil err "no err tuple")
                      (t/is-true (identical? (core/oget response :err) boom) "response err")))))
      (chk "request-nil-transport-becomes-response-error"
           (fn [] (let [u (core/get-utility sdk) _ (core/oset! u :fetcher (fn [_c _u _f] [nil nil]))
                        ctx (core/make-context (vs/jm "opname" "load" "client" sdk "utility" u) nil)]
                    (core/oset! ctx :options (core/client-options sdk))
                    (core/oset! ctx :spec (spec-of "base" "http://h" "path" "a"))
                    (let [[response err] ((core/uget ctx :make-request) ctx)]
                      (t/is-nil err "no err tuple")
                      (t/is-some (core/oget response :err) "response err")))))
      (chk "request-wraps-normal-response"
           (fn [] (let [u (core/get-utility sdk)
                        _ (core/oset! u :fetcher (fn [_c _u _f] [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm) "json" (fn [] (vs/jm "a" 1)) "body" "b") nil]))
                        ctx (core/make-context (vs/jm "opname" "load" "client" sdk "utility" u) nil)]
                    (core/oset! ctx :options (core/client-options sdk))
                    (core/oset! ctx :spec (spec-of "base" "http://h" "path" "a"))
                    (let [[response err] ((core/uget ctx :make-request) ctx)]
                      (t/is-nil err "no err")
                      (t/is-eq (core/oget response :status) 200 "200")))))
      (chk "request-fetchdef-error-surfaces"
           (fn [] (let [u (core/get-utility sdk)
                        _ (core/oset! u :make-fetch-def (fn [_ctx] [nil (core/make-error-obj "fetchdef_boom" "boom")]))
                        ctx (core/make-context (vs/jm "opname" "load" "client" sdk "utility" u) nil)]
                    (core/oset! ctx :options (core/client-options sdk))
                    (core/oset! ctx :spec (spec-of "base" "http://h" "path" "a"))
                    (let [[response err] ((core/uget ctx :make-request) ctx)]
                      (t/is-nil err "no err tuple")
                      (t/is-eq (:code (core/oget response :err)) "fetchdef_boom" "code")))))
      (chk "done-explain-keeps-the-body-size-never-a-sensitive-field"
           (fn [] (let [field "CANARY-PW-j4k8m2n6p0"
                        sent (atom nil)
                        u (core/get-utility sdk)
                        _ (core/oset! u :fetcher (fn [_c _u f]
                                                   (reset! sent (vs/getprop f "body"))
                                                   [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm) "json" (fn [] (vs/jm)) "body" "b") nil]))
                        ctx (core/make-context (vs/jm "opname" "load" "client" sdk "utility" u) nil)
                        spec (spec-of "method" "POST" "base" "http://h" "path" "a" "body" (vs/jm "password" field "title" "t"))
                        explain (vs/jm)]
                    (core/oset! ctx :options (core/client-options sdk))
                    (core/oset! ctx :cleancfg (core/oget (core/client-root-ctx sdk) :cleancfg))
                    (core/oset! (core/oget ctx :ctrl) :explain explain)
                    (core/oset! ctx :spec spec)
                    ((core/uget ctx :make-request) ctx)
                    (.put ^java.util.Map explain "spec" spec)
                    (core/oset! ctx :result (core/make-result (vs/jm "ok" true)))
                    ((core/uget ctx :done) ctx)
                    (t/is-true (and (string? @sent) (clojure.string/includes? @sent field)) "the transport was handed the field")
                    (t/is-true (not (clojure.string/includes? (pr-str explain) field)) "the explain record keeps no field")
                    (let [fetchdef (mget explain "fetchdef")]
                      (t/is-eq (mget fetchdef "bodySize") (count @sent) "the size of the body sent")
                      (t/is-true (not (.containsKey ^java.util.Map fetchdef "body")) "no body in the fetch definition")
                      (t/is-eq (mget fetchdef "method") "POST" "the method")))))

      ;; ---- make-fetch-def ----
      (chk "fetchdef-guards-missing-spec"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! ctx :spec nil)
                    (t/is-eq (:code (second ((core/uget ctx :make-fetch-def) ctx))) "fetchdef_no_spec" "no spec"))))
      (chk "fetchdef-serialises-body-inits-result"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! ctx :result nil)
                    (core/oset! ctx :spec (spec-of "method" "POST" "base" "http://h" "path" "a" "body" (vs/jm "x" 1)))
                    (let [[fetchdef err] ((core/uget ctx :make-fetch-def) ctx)]
                      (t/is-nil err "no err")
                      (t/is-true (string? (vs/getprop fetchdef "body")) "body string")
                      (t/is-some (core/oget ctx :result) "result created")))))

      ;; ---- prepare-body, and the content type of a request without one ----
      ;; The point is what the generated config holds for an update whose
      ;; definition declares no body.
      (let [arg (fn [kind name orig] (vs/jt (vs/jm "name" name "orig" orig "kind" kind)))
            ;; The headers a request goes out with: the call's own, or else the client's.
            fetched (fn [ctx method body call]
                      (core/oset! (core/oget ctx :ctrl) :headers call)
                      (core/oset! ctx :spec (spec-of "base" "http://h" "path" "a" "method" method "body" body
                                                     "headers" (if (nil? call)
                                                                 (vs/jm "content-type" "application/json")
                                                                 (vs/clone call))))
                      (let [[fetchdef err] ((core/uget ctx :make-fetch-def) ctx)]
                        (t/is-nil err "no err")
                        (vs/getprop fetchdef "headers")))
            sent (fn [method body call] (fetched (make-ctx sdk "load") method body call))
            spec-for (fn [data call]
                       (let [ctx (make-ctx sdk "update")]
                         (core/oset! ctx :op (core/make-operation (vs/jm "name" "update" "input" "data")))
                         (core/oset! ctx :point
                                     (vs/jm "method" "PUT" "parts" (vs/jt "thing" "{id}" "seen") "params" (vs/jt "id")
                                            "args" (vs/jm "params" (arg "param" "id" "id")
                                                          "header" (arg "header" "trace" "X-Trace")
                                                          "query" (arg "query" "full" "full")
                                                          "path" (vs/jt (vs/jm "name" "id")))
                                            "transform" (vs/jm "req" "`reqdata`" "res" "`body`")
                                            "body" (vs/jm "kind" "none")))
                         (core/oset! ctx :reqdata data)
                         (let [body ((core/uget ctx :prepare-body) ctx)]
                           {:params ((core/uget ctx :prepare-params) ctx)
                            :body body
                            :headers (fetched ctx "PUT" body call)})))]
        (chk "body-undeclared-sends-the-arguments-without-one"
             (fn [] (let [spec (spec-for (vs/jm "id" "t1" "trace" "a1" "full" true) nil)]
                      (t/is-nil (:body spec) "body")
                      (t/is-eq (:headers spec) (vs/jm) "headers")
                      (t/is-eq (:params spec) (vs/jm "id" "t1") "params"))))
        (chk "body-without-one-the-content-type-a-call-passes-itself-stays"
             (fn [] (let [own (vs/jm "Content-Type" "text/plain")
                          spec (spec-for (vs/jm "id" "t1") own)]
                      (t/is-nil (:body spec) "body")
                      (t/is-eq (:headers spec) own "headers"))))
        (chk "body-undeclared-is-sent-for-a-name-beyond-the-arguments"
             (fn [] (let [spec (spec-for (vs/jm "id" "t1" "trace" "a1" "note" "n") nil)]
                      (t/is-eq (:body spec) (vs/jm "note" "n") "body")
                      (t/is-eq (:headers spec) (vs/jm "content-type" "application/json") "headers"))))
        (chk "fetchdef-a-write-or-a-delete-without-a-body-states-no-content-type"
             (fn [] (doseq [method ["POST" "PUT" "PATCH" "DELETE"]]
                      (t/is-eq (sent method nil nil) (vs/jm) method))))
        (chk "fetchdef-a-delete-without-a-body-keeps-the-content-type-its-call-passes"
             (fn [] (let [own (vs/jm "Content-Type" "text/plain")]
                      (t/is-eq (sent "DELETE" nil own) own "headers"))))
        (chk "fetchdef-a-delete-with-a-body-keeps-that-of-the-client-as-a-get-or-a-head-does"
             (fn [] (let [client (vs/jm "content-type" "application/json")]
                      (t/is-eq (sent "DELETE" (vs/jm "x" 1) nil) client "with a body")
                      (t/is-eq (sent "GET" nil nil) client "a GET")
                      (t/is-eq (sent "HEAD" nil nil) client "a HEAD")))))

      ;; ---- make-url ----
      ;; With no origin in the base, a path that starts with // names a host.
      (chk "url-followed-link-is-sent-as-written-and-names-no-host"
           (fn [] (doseq [[base path url] [["http://h" "/v1//a" "http://h/v1//a"]
                                           ["http://h" "//other.test/a" "http://h//other.test/a"]
                                           ["" "//other.test/a" "/other.test/a"]]]
                    (let [ctx (make-ctx sdk "load")]
                      (core/oset! ctx :result (core/make-result (vs/jm)))
                      (core/oset! ctx :spec (spec-of "base" base "path" path "followed" true))
                      (let [[got err] ((core/uget ctx :make-url) ctx)]
                        (t/is-nil err "no err")
                        (t/is-eq got url path))))))
      (chk "url-the-parameters-follow-the-query-a-path-holds"
           (fn [] (doseq [[path query want] [["/x?page=2" (vs/jm) "http://h/x?page=2"]
                                             ["/x?page=2" (vs/jm "size" 5) "http://h/x?page=2&size=5"]
                                             ["/x?page=2" (vs/jm "api_key" "KEY01") "http://h/x?page=2&api_key=KEY01"]
                                             ["/x?page=2#top" (vs/jm "size" 5) "http://h/x?page=2&size=5#top"]
                                             ["/x?" (vs/jm "size" 5) "http://h/x?size=5"]
                                             ["/x/?next=https://a/b" (vs/jm) "http://h/x/?next=https://a/b"]
                                             ["/x/{id}?user={id}" (vs/jm) "http://h/x/u1?user=u1"]
                                             ["/x?user={name}" (vs/jm) "url_param_missing"]]]
                    (let [ctx (make-ctx sdk "load")]
                      (core/oset! ctx :result (core/make-result (vs/jm)))
                      (core/oset! ctx :spec (spec-of "base" "http://h" "path" path "params" (vs/jm "id" "u1")
                                                     "query" query))
                      (core/oset! (core/oget ctx :spec) :authquery ["api_key"])
                      (let [[got err] ((core/uget ctx :make-url) ctx)]
                        (t/is-eq (if err (:code err) got) want path)
                        (t/is-nil (vs/getprop (core/oget (core/oget ctx :result) :resmatch) "api_key")
                                  "no credential in the match"))))))

      ;; ---- done + make-error ----
      (chk "done-returns-resdata"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! ctx :result (core/make-result (vs/jm "ok" true "resdata" 42)))
                    (t/is-eq ((core/uget ctx :done) ctx) 42 "42"))))
      (chk "done-raises-when-not-ok"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! ctx :result (core/make-result (vs/jm "ok" false)))
                    (t/is-throws (fn [] ((core/uget ctx :done) ctx)) nil "raises"))))
      (chk "make-error-returns-resdata-when-throw-disabled"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! (core/oget ctx :ctrl) :throw false)
                    (core/oset! ctx :result (core/make-result (vs/jm "ok" false "resdata" "fallback")))
                    (t/is-eq ((core/uget ctx :make-error) ctx nil) "fallback" "fallback"))))
      (chk "make-error-records-explain"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! (core/oget ctx :ctrl) :throw false)
                    (core/oset! (core/oget ctx :ctrl) :explain (vs/jm))
                    (core/oset! ctx :result (core/make-result (vs/jm "ok" false)))
                    ((core/uget ctx :make-error) ctx nil)
                    (t/is-some (mget (core/oget (core/oget ctx :ctrl) :explain) "err") "explain err"))))
      (chk "make-error-preserves-code"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (t/is-throws (fn [] ((core/uget ctx :make-error) ctx (core/ctx-error ctx "rbac_denied" "denied")))
                                 "rbac_denied" "preserves code"))))

      ;; ---- feature ordering ----
      (chk "feature-add-appends-in-order"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (reset! (:features sdk) [])
                    (let [a (features/base-feature) b (features/base-feature)]
                      ((core/uget ctx :feature-add) ctx a)
                      ((core/uget ctx :feature-add) ctx b)
                      (t/is-true (= [a b] @(:features sdk)) "append order")))))
      (chk "feature-add-before-after-replace"
           (fn [] (let [ctx (make-ctx sdk "load")
                        named (fn [name] (let [f (features/base-feature)] (swap! f assoc :name name) f))
                        names (fn [] (mapv core/feature-get-name @(:features sdk)))]
                    (reset! (:features sdk) [])
                    ((core/uget ctx :feature-add) ctx (named "a"))
                    ((core/uget ctx :feature-add) ctx (named "b"))
                    (t/is-deep (names) ["a" "b"] "ab")
                    (let [before (named "z1")] (swap! before assoc :_options (vs/jm "__before__" "b")) ((core/uget ctx :feature-add) ctx before))
                    (t/is-deep (names) ["a" "z1" "b"] "before")
                    (let [after (named "z2")] (swap! after assoc :_options (vs/jm "__after__" "a")) ((core/uget ctx :feature-add) ctx after))
                    (t/is-deep (names) ["a" "z2" "z1" "b"] "after")
                    (let [replace (named "z3")] (swap! replace assoc :_options (vs/jm "__replace__" "z1")) ((core/uget ctx :feature-add) ctx replace))
                    (t/is-deep (names) ["a" "z2" "z3" "b"] "replace")
                    (let [miss (named "z4")] (swap! miss assoc :_options (vs/jm "__before__" "missing")) ((core/uget ctx :feature-add) ctx miss))
                    (t/is-deep (names) ["a" "z2" "z3" "b" "z4"] "append fallback"))))

      ;; ---- feature order ----
      ;; make-options resolves the feature add-order into the option table: a
      ;; map defaults test-first (so the test mock is the base transport), an
      ;; explicit array preserves the developer order, and a map without test
      ;; is deterministic (names sorted). The config declares each feature
      ;; named here, and the server the options name: make-options refuses any
      ;; other. The order is of the active ones, as the constructor reads it:
      ;; an option filled in names its feature too.
      (let [resolve-order
            (fn [feature]
              (let [ctx (make-ctx sdk "load")
                    options (t/at-path (vs/jm "feature" feature))
                    server (vs/jm "name" (t/walk options (t/path-of "server.name"))
                                  "url" "https://order.example.test")]
                (core/oset! ctx :options options)
                (core/oset! ctx :config (vs/jm "options" (vs/jm)
                                               "servers" (vs/jt server)
                                               "feature" (vs/jm "cache" (vs/jm) "metrics" (vs/jm)
                                                                "retry" (vs/jm) "test" (vs/jm))))
                (let [o ((core/uget ctx :make-options) ctx)]
                  [(t/at-home o) (filterv #(= true (core/feature-option ctx % "active"))
                                          (or (core/option ctx (core/DERIVED "featureorder")) []))])))]
        (chk "feature-order-map-test-first"
             (fn [] (let [[_ order] (resolve-order (vs/jm "metrics" (vs/jm "active" true) "test" (vs/jm "active" true)))]
                      (t/is-deep order ["test" "metrics"] "test-first"))))
        (chk "feature-order-array-preserves-order"
             (fn [] (let [[o order] (resolve-order (vs/jt (vs/jm "name" "metrics" "active" true)
                                                          (vs/jm "name" "test" "active" true)))]
                      (t/is-deep order ["metrics" "test"] "explicit order")
                      (t/is-eq (vs/getpath o "feature.metrics.active") true "metrics normalized")
                      (t/is-eq (vs/getpath o "feature.test.active") true "test normalized"))))
        (chk "feature-order-no-test-deterministic"
             (fn [] (let [[_ order] (resolve-order (vs/jm "retry" (vs/jm "active" true)
                                                                 "cache" (vs/jm "active" true)))]
                      (t/is-deep order ["cache" "retry"] "sorted")))))

      ;; ---- prepare-auth ----
      ;; The credential's container and name are this API's own, so the cases
      ;; read them from a probe run. A nil probe means a public API. The first
      ;; scheme decides what goes out: a key or a token as it is, HTTP Basic
      ;; the user and password joined and base64-encoded (RFC 7617). A first
      ;; set of several schemes places each where the API declares it, and
      ;; takes no auth.prefix.
      (if-let [several (let [s (vs/getprop (config/shared-config) "sets")
                             l (when (and (vs/islist s) (vs/ismap (first s))) (vs/getprop (first s) "scheme"))]
                         (when (and (vs/islist l) (< 1 (count l)))
                           "the first set of this SDK sends several schemes, each placed where the API declares it"))]
        (println (str "pipeline: prepare-auth skipped, " several))
        (let [auth-config (config/shared-config)
              first-scheme (let [s (vs/getprop auth-config "schemes")] (when (vs/islist s) (first s)))
              basic? (and (vs/ismap first-scheme) (= "basic" (vs/getprop first-scheme "kind")))
              ;; A first scheme that takes a credential option and does not sign places it.
              static? (and (vs/ismap first-scheme) (some? (vs/getprop first-scheme "kind"))
                           (not= "hmac" (vs/getprop first-scheme "kind"))
                           (let [n (vs/getprop first-scheme "needs")] (and (vs/islist n) (pos? (count n)))))
              b64 (fn [^String v] (.encodeToString (java.util.Base64/getEncoder) (.getBytes v "UTF-8")))
              sent (fn [k] (if basic? (b64 (str k ":")) k))
              with-credential (fn [value second & kvs]
                                (doto (t/credential value second) (.putAll ^java.util.Map (apply vs/jm kvs))))
              auth-ctx (fn [opts spec]
                         (let [c (fake-client-opts opts)
                               ctx (core/make-context (vs/jm "client" c "utility" utility "opname" "load"
                                                             "config" auth-config) nil)]
                           (core/oset! ctx :spec spec)
                           ctx))
              auth (fn [prefix] (vs/jm "prefix" prefix))
              bags (fn [] (core/make-spec (vs/jm "headers" (vs/jm) "query" (vs/jm) "step" "s")))
              bag (fn [spec where] (core/oget spec (if (= "query" where) :query :headers)))
              ;; A cookie credential rides the header bag as `<scheme>=K`.
              cookie-pair? (fn [v] (and (string? v) (some? (re-matches #"[^=;]+=K" v))))
              probe (fn [opts]
                      (let [spec (bags) ctx (auth-ctx opts spec)]
                        ((core/uget ctx :prepare-auth) ctx)
                        (some (fn [where]
                                (when-let [name (first (vs/keysof (bag spec where)))]
                                  (let [value (mget (bag spec where) name)]
                                    {:where where :name name :value value
                                     :pair (if (and (= "headers" where) (= "cookie" name) (cookie-pair? value))
                                             (subs value 0 (dec (count value))) "")})))
                              ["headers" "query"])))
              cred (probe (with-credential "K" nil "auth" (auth "Bearer")))
              placed (fn [opts seed]
                       (let [spec (bags)]
                         (when (and cred seed)
                           (.put ^java.util.Map (bag spec (:where cred)) (:name cred) (str (:pair cred) seed)))
                         (let [ctx (auth-ctx opts spec)]
                           ((core/uget ctx :prepare-auth) ctx)
                           (when cred (mget (bag spec (:where cred)) (:name cred))))))
              ;; Where no credential is placed, what holds the scheme's name is the
              ;; caller's and goes out.
              left (when cred (str (:pair cred) "stale"))]
          (chk "auth-guards-missing-spec"
               (fn [] (let [ctx (auth-ctx (with-credential "K" nil "auth" (auth "")) nil)]
                        (t/is-eq (:code (second ((core/uget ctx :prepare-auth) ctx))) "auth_no_spec" "no spec"))))
          ;; Without this every case below could pass on the public-API path.
          (chk "auth-probe-finds-the-credential"
               (fn [] (t/is-eq (some? cred)
                               (some? (probe (with-credential "K" "S" "auth" (auth "Bearer"))))
                               "probe")
                 (t/is-true (or (not static?) (some? cred))
                            "the first scheme is static and does not sign, and the probe finds no credential")))
          (chk "auth-apikey-placed-where-this-api-puts-it"
               (fn [] (cond
                        (nil? cred) (t/is-nil (placed (with-credential "K" nil "auth" (auth "Bearer")) nil) "public API")
                        (not= "" (:pair cred)) (t/is-true (cookie-pair? (:value cred)) (str "cookie: " (:value cred)))
                        ;; A query parameter has nowhere to put a scheme name.
                        :else (t/is-eq (:value cred) (if (= "query" (:where cred)) "K" (str "Bearer " (sent "K"))) "placed"))))
          (chk "auth-raw-apikey"
               (fn [] (t/is-eq (placed (with-credential "K" nil "auth" (auth "")) nil)
                               (when cred (str (:pair cred) (sent "K"))) "raw")))
          (chk "auth-empty-apikey-places-none"
               (fn [] (t/is-eq (placed (with-credential "" nil "auth" (auth "Bearer")) "stale") left "none placed")))
          (chk "auth-switched-off-places-none"
               (fn [] (t/is-eq (placed (with-credential "K" nil "auth" (vs/jm "active" false)) "stale") left
                               "none placed")))
          (chk "auth-missing-credential-places-none"
               (fn [] (t/is-eq (placed (vs/jm "auth" (auth "Bearer")) "stale") left "none placed")))
          ;; A header's name has no case, the header that holds the cookies included; a
          ;; cookie's and a query parameter's name has one. A query argument gives way.
          (chk "auth-replaces-the-callers-credential-and-what-a-call-passes-stays"
               (fn []
                 (when cred
                   (let [pair (:pair cred)
                         where (cond (not= "" pair) "cookie" (= "query" (:where cred)) "query" :else "header")
                         own (if (= "cookie" where) (subs pair 0 (dec (count pair))) (:name cred))
                         upper (.toUpperCase ^String own java.util.Locale/ROOT)
                         other (if (= upper own) (core/lower own) upper)
                         sends (fn [k value]
                                 (case where
                                   "query" (vs/jm "other" "1" other "2" own value)
                                   "cookie" (vs/jm k (str "other=1; " other "=2; " own "=" value))
                                   (vs/jm "x-other" "1" k value)))
                         seeded (fn [] (sends (if (= "cookie" where) "Cookie" other) "stale"))
                         replaced (sends (if (= "cookie" where) "cookie" own) (sent "K"))]
                     (doseq [passes [false true]]
                       (let [spec (bags)
                             held (bag spec (:where cred))
                             ctx (auth-ctx (with-credential "K" nil "auth" (auth "")) spec)
                             args (vs/jm where (vs/jt (vs/jm "name" "own" "orig" own)))]
                         (.putAll ^java.util.Map held (seeded))
                         (core/oset! ctx :point (vs/jm "args" args))
                         (when passes (core/oset! ctx :reqmatch (vs/jm "own" "stale")))
                         ((core/uget ctx :prepare-auth) ctx)
                         (t/is-deep held (if (and passes (not= "query" where)) (seeded) replaced)
                                    (if passes "an argument" "the caller's"))))))))
          ;; HTTP Basic joins the user with a password, which may be empty (RFC 7617).
          (chk "auth-basic-joins-user-and-password"
               (fn [] (if-not basic?
                        (println "pipeline: auth-basic skipped, the first scheme is not HTTP Basic")
                        (let [basic (auth "Basic")]
                          (t/is-eq (placed (with-credential "K" "S" "auth" basic) nil) (str "Basic " (b64 "K:S")) "both")
                          (t/is-eq (placed (with-credential "K" nil "auth" basic) nil) (str "Basic " (b64 "K:")) "no password")
                          (t/is-eq (placed (with-credential "K" "" "auth" basic) nil) (str "Basic " (b64 "K:")) "an empty password")
                          (t/is-eq (placed (with-credential "" "S" "auth" basic) "stale") "stale" "no user")))))))

      ;; ---- result helpers ----
      (chk "result-headers-non-hash-empty"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! ctx :response (core/make-response (vs/jm "status" 200)))
                    (core/oset! ctx :result (core/make-result (vs/jm)))
                    ((core/uget ctx :result-headers) ctx)
                    (t/is-eq (vs/size (core/oget (core/oget ctx :result) :headers)) 0 "empty"))))
      (chk "result-body-skips-a-nil-body"
           (fn [] (let [ctx (make-ctx sdk "load")]
                    (core/oset! ctx :response (core/make-response (vs/jm "status" 200 "json" (fn [] (vs/jm "a" 1)) "body" nil)))
                    (core/oset! ctx :result (core/make-result (vs/jm)))
                    ((core/uget ctx :result-body) ctx)
                    (t/is-nil (core/oget (core/oget ctx :result) :body) "no body"))))
      (chk "result-body-reads-a-file-points-json-error-past-a-byte-order-mark"
           (fn [] (let [ctx (make-ctx sdk "load")
                        body (java.io.ByteArrayInputStream. (.getBytes "\uFEFF{\"id\":\"e1\"}" "UTF-8"))]
                    (core/oset! ctx :point (vs/jm "response" (vs/jm "kind" "raw" "binary" true)))
                    (core/oset! ctx :response (core/make-response (vs/jm "status" 422 "stream" body)))
                    (core/oset! ctx :result (core/make-result (vs/jm "status" 422)))
                    ((core/uget ctx :result-body) ctx)
                    (t/is-eq (vs/getprop (core/oget (core/oget ctx :result) :body) "id") "e1"
                             "the record of the error"))))
      (event-checks chk)
      (ending-checks chk)
      (path-checks chk)
      (passed-checks chk)
      (text-checks chk)
      nil)))
