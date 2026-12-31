;; ProjectName SDK codec suite.
;;
;; Every form, multipart and raw point this SDK has, driven through a real
;; entity operation against a local listener that decodes what arrives. The
;; cases come from the client's own config, so no case names an entity.
(ns sdk.test.codec-test
  (:require [voxgig.struct :as vs]
            [clojure.string :as str]
            [sdk.core :as core]
            [sdk.config :as config]
            [sdk.client :as client]
            [sdk.binary :as binary]
            [sdk.testutil :as t])
  (:import [com.sun.net.httpserver HttpServer HttpHandler HttpExchange]
           [java.net InetSocketAddress]))

;; The handle codec ships only with a model that declares a slot; this suite
;; ships with any codec, so it finds the handle's functions when a case uses them.
(defn- handle-bytes [& args] (apply (requiring-resolve 'sdk.codec.handle/bytes) args))
(defn- handle-put [& args] (apply (requiring-resolve 'sdk.codec.handle/put) args))

(def ^:private WRITES #{"create" "update" "patch"})

(defn- latin1 ^String [^bytes bs] (String. bs "ISO-8859-1"))
(defn- bytes-of ^bytes [^String s] (.getBytes s "ISO-8859-1"))
(defn- content [name] (bytes-of (str "file:" name "\u0000ÿ\r\n--")))

(defn- entries [node] (if (vs/ismap node) (sort-by key (into {} node)) []))

(declare session? slot-of slot? transfer-header)

(defn- points-of [op] (let [p (vs/getprop op "points")] (if (vs/islist p) (vec p) [])))

(defn- label-of [ename opname point]
  (let [action (vs/getprop (vs/getprop point "select") "$action")]
    (str ename "." opname (when action (str ":" action)))))

(defn- coded? [side] (contains? #{"form" "multipart" "raw"} (vs/getprop side "kind")))

;; Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
;; sends the body of a write and reads the answer of a load.
(defn- coded []
  (vec (for [[ename ent] (entries (vs/getprop (config/shared-config) "entity"))
             [opname op] (entries (vs/getprop ent "op"))
             point (points-of op)
             :let [sends (coded? (vs/getprop point "body"))
                   answers (coded? (vs/getprop point "response"))]
             :when (or sends answers)]
         {:label (label-of ename opname point)
          :driven (boolean (or (and sends (WRITES opname)) (and answers (= "load" opname))))})))

;; The label of each endpoint left out with a line that names it.
(defn- left-out []
  (vec (for [[ename ent] (entries (vs/getprop (config/shared-config) "entity"))
             [opname op] (entries (vs/getprop ent "op"))
             point (points-of op)
             :let [wire (transfer-header op point)
                   label (label-of ename opname point)]
             :when (and wire (or (coded? (vs/getprop point "body")) (coded? (vs/getprop point "response"))))]
         {:label label :line (str "codec: " label " left out, its endpoint requires " wire)})))

;; Each case: {:label :kind :entity :op :point}. A raw body of bytes that is
;; no slot's write is the operation's own, :rawbody.
(defn- cases []
  (vec (for [[ename ent] (entries (vs/getprop (config/shared-config) "entity"))
             [opname op] (entries (vs/getprop ent "op"))
             point (points-of op)
             :when (nil? (transfer-header op point))
             [kind side] [[:encoded "body"] [:rawsend "body"] [:bare "body"] [:rawread "response"]]
             :let [code (vs/getprop (vs/getprop point side) "kind")
                   action (vs/getprop (vs/getprop point "select") "$action")]
             :when (case kind
                     :encoded (and (#{"form" "multipart"} code) (WRITES opname))
                     ;; An upload session's append is its driver's, not a slot.
                     :rawsend (and (= "raw" code) (WRITES opname) (not (session? ename)))
                     :bare (and (= "raw" code) (WRITES opname))
                     :rawread (and (= "raw" code) (= "load" opname)))]
         (let [kind (if (and (= :rawsend kind) (true? (vs/getprop (vs/getprop point "body") "binary"))
                             (not (slot? ename "write" opname action)))
                      :rawbody kind)]
           {:label (str (label-of ename opname point) " " (name kind))
            :kind kind :entity ename :op opname :action action :point point}))))

;; The test feature's byte store, offline: each slot that answers bytes, each
;; write to such a slot, and each multipart field that fills one.
(defn- store-cases []
  (let [pts (fn [ent opname] (let [op (vs/getpath ent (str "op." opname))]
                               (filterv #(nil? (transfer-header op %)) (points-of op))))
        bin? (fn [node] (and (= "raw" (vs/getprop node "kind")) (true? (vs/getprop node "binary"))))
        slot (fn [point] (or (vs/getprop (vs/getprop point "select") "$action") ""))]
    (vec (for [[ename ent] (entries (vs/getprop (config/shared-config) "entity"))
               :let [reads (distinct (for [p (pts ent "load") :when (bin? (vs/getprop p "response"))] (slot p)))]
               c (concat
                  (when (seq reads) [{:label (str ename ": data-set refuses a binary source") :kind :refuse :entity ename}])
                  (for [sl reads]
                    {:label (str ename ": slot \"" sl "\" answers 404 until seeded") :kind :store-read :entity ename
                     :action (when (not= "" sl) sl)
                     :point (some #(when (and (bin? (vs/getprop % "response")) (= sl (slot %))) %) (pts ent "load"))})
                  (for [opname ["create" "update" "patch"] p (pts ent opname)
                        :when (and (bin? (vs/getprop p "body")) (some #{(slot p)} reads)
                                   (slot? ename "write" opname (vs/getprop (vs/getprop p "select") "$action")))]
                    {:label (str ename "." opname ": slot \"" (slot p) "\" round-trips offline") :kind :store-write
                     :entity ename :op opname :action (vs/getprop (vs/getprop p "select") "$action") :point p
                     :read (some #(when (and (bin? (vs/getprop % "response")) (= (slot p) (slot %))) %) (pts ent "load"))})
                  ;; A raw binary body that is no slot is the operation's own: in test
                  ;; mode it answers as declared, a record or text, and no bytes are kept.
                  (for [opname ["create" "update" "patch"] :when (not (session? ename))
                        p (pts ent opname)
                        :let [action (vs/getprop (vs/getprop p "select") "$action")]
                        :when (and (bin? (vs/getprop p "body")) (nil? (slot-of ename action)))]
                    {:label (str ename "." opname ": a plain raw binary body answers a record offline")
                     :kind :store-plain :entity ename :op opname :action action :point p})
                  (for [p (pts ent "create") :when (= "multipart" (vs/getprop (vs/getprop p "body") "kind"))
                        field (let [f (vs/getprop (vs/getprop p "body") "fields")] (if (vs/islist f) (vec f) []))
                        :when (and (true? (vs/getprop field "binary")) (some #{(vs/getprop field "name")} reads))]
                    {:label (str ename ".create: multipart field \"" (vs/getprop field "name") "\" fills its slot offline")
                     :kind :store-parts :entity ename :op "create" :action (vs/getprop field "name") :point p
                     :media (vs/getprop field "media")
                     :read (some #(when (= (vs/getprop field "name") (slot %)) %) (pts ent "load"))})
                  ;; A record created where nothing was seeded is read back by
                  ;; the entity's plain load, where it has one and the create
                  ;; answers a record.
                  (when-let [load (some #(when (and (= "" (slot %)) (not= "raw" (vs/getpath % "response.kind"))
                                                    (not (false? (vs/getprop % "active")))) %)
                                        (pts ent "load"))]
                    (for [p (pts ent "create")
                          :when (and (= "multipart" (vs/getprop (vs/getprop p "body") "kind"))
                                     (not= "raw" (vs/getpath p "response.kind")))]
                      {:label (str ename ".create: a record created where nothing was seeded is kept")
                       :kind :store-kept :entity ename :op "create"
                       :action (vs/getprop (vs/getprop p "select") "$action") :point p :read load})))]
           c))))

(defn- ens [ename sym] (requiring-resolve (symbol (str "sdk.entity." ename) sym)))

;; An upload session entity, by the definition its namespace carries.
(defn- session? [ename] (some? (some-> (ens ename "SESSION") deref)))

(defn- named [list]
  (filterv string? (map #(if (string? %) % (vs/getprop % "name")) (if (vs/islist list) (vec list) []))))

;; Headers that state a transfer's length, coding, range or condition. A value of a
;; test's own there would spoil it, so a point that requires one goes without.
(def ^:private TRANSFER-HEADERS
  #{"accept-encoding" "content-length" "if-match" "if-none-match" "if-range" "range" "transfer-encoding"})

;; A value for each path parameter a point names and each field its selector
;; requires; every call on a point is given these.
(defn- params [point]
  (let [gone (set (for [arg (core/declared-args point "header")
                        :let [nm (vs/getprop arg "name")]
                        :when (TRANSFER-HEADERS (core/lower (or (vs/getprop arg "orig") nm)))]
                    nm))]
    (mapv (fn [n] [n "p1"])
          (remove gone (distinct (concat (named (vs/getprop (vs/getprop point "args") "params"))
                                         (named (vs/getprop (vs/getprop point "select") "exist"))))))))

;; The transfer header a call must give to reach an endpoint. The suite has no value for
;; one, so it leaves the endpoint out and says so. A call reaches its operation's only
;; endpoint, and the only one without an action, whatever it lacks.
(defn- transfer-header [op point]
  (let [action #(vs/getprop (vs/getprop % "select") "$action")
        rivals (filter #(or (action point) (nil? (action %))) (points-of op))
        needed (set (named (vs/getprop (vs/getprop point "select") "exist")))]
    (when (< 1 (count rivals))
      (first (for [arg (core/declared-args point "header")
                   :let [nm (vs/getprop arg "name")
                         wire (or (vs/getprop arg "orig") nm)]
                   :when (and (needed nm) (TRANSFER-HEADERS (core/lower wire)))]
               wire)))))

;; Whether a point of op moves the bytes of slot action, by the table the
;; generator writes on the entity's namespace; every block reads slots here.
(defn- slot-of [ename action]
  (get (some-> (try (ens ename "BINARY-SLOTS") (catch Exception _ nil)) deref) (or action "")))

(defn- slot? [ename way opname action] (= opname (get (slot-of ename action) way)))

(defn- jmap [pairs] (let [m (vs/jm)] (doseq [[k v] pairs] (.put ^java.util.Map m k v)) m))

(defn- select [action] (if (nil? action) [] [["$action" action]]))

(defn- handle-of [ename ent action]
  (if (nil? action) ((ens ename "binary") ent) ((ens ename "binary") ent action)))

;; The data a form or multipart point is sent, and the parts it must arrive
;; as, every value in latin1.
(defn- plan [body]
  (let [form (= "form" (vs/getprop body "kind"))]
    (reduce
     (fn [[data expect] field]
       (let [n (vs/getprop field "name")]
         (cond
           (true? (vs/getprop field "binary"))
           (let [type (when-not form (or (vs/getprop field "media") "application/octet-stream"))]
             [(conj data [n (binary/bytes (content n) {:name (str "/local/dir/" n ".bin") :type type})])
              (conj expect (if form [n (latin1 (content n))] [n (latin1 (content n)) (str (last (str/split n #"[/\\]" -1)) ".bin") type]))])

           (= "deepObject" (vs/getprop field "style"))
           (if (true? (vs/getprop field "list"))
             [(conj data [n (vs/jt "a" "b c")]) (conj expect [(str n "[]") "a"] [(str n "[]") "b c"])]
             [(conj data [n (vs/jm "a" "b c" "d" (vs/jt (vs/jm "e" (vs/jt "f"))))])
              (conj expect [(str n "[a]") "b c"] [(str n "[d][0][e][]") "f"])])

           (true? (vs/getprop field "list"))
           [(conj data [n (vs/jt "a" "b c")]) (conj expect [n "a"] [n "b c"])]

           (string? (vs/getprop field "join"))
           [(conj data [n (vs/jt "a" "b")]) (conj expect [n (str "a" (vs/getprop field "join") "b")])]

           :else
           [(conj data [n (str "v\"" n "\r\n")]) (conj expect [n (str "v\"" n "\r\n")])])))
     [[] []]
     (let [f (vs/getprop body "fields")] (if (vs/islist f) (vec f) [])))))

(defn- multipart [arrived]
  (let [type (get-in arrived [:headers "content-type"])
        boundary (second (re-find #"boundary=([^;]+)" (str type)))
        text (latin1 (:body arrived))]
    (t/is-some boundary (str "no boundary in " type))
    (t/is-true (str/ends-with? text (str "--" boundary "--\r\n")) "the body does not close")
    (vec (for [chunk (butlast (rest (str/split text (re-pattern (java.util.regex.Pattern/quote (str "--" boundary))) -1)))]
           (let [at (str/index-of chunk "\r\n\r\n")
                 head (subs chunk 2 at)
                 body (subs chunk (+ at 4) (- (count chunk) 2))
                 [_ n filename] (or (re-find #"(?m)^Content-Disposition: form-data; name=\"([^\"]*)\"(?:; filename=\"([^\"]*)\")?\r?$" head)
                                    (t/fail! (str "a part without a disposition: " (pr-str head))))
                 ctype (second (re-find #"(?m)^Content-Type: ([^\r\n]*)" head))]
             (if (nil? filename) [n body] [n body filename ctype]))))))

(defn- form-pairs [arrived]
  (let [text (latin1 (:body arrived))]
    (vec (for [pair (str/split text #"&") :when (not= "" pair)
               :let [[k v] (str/split pair #"=" 2)]]
           [(java.net.URLDecoder/decode ^String k "ISO-8859-1") (java.net.URLDecoder/decode ^String (or v "") "ISO-8859-1")]))))

(defn- offline
  ([ename point] (offline ename point nil))
  ([ename point binary]
   (let [ids (jmap (params point))
         opts (vs/jm "entity" (vs/jm ename (vs/jm "p1" ids)))
         _ (when binary (.put ^java.util.Map opts "binary" binary))
         sdk (client/test-sdk opts nil)
         ent ((ens ename "make") sdk nil)]
     ((:data-set ent) (jmap (params point)))
     ((:match-set ent) (jmap (params point)))
     [sdk ent])))

(defn- test-feature [sdk]
  (some #(when (= "test" (core/feature-get-name %)) %) @(core/client-features sdk)))

(defn- run-case [{:keys [kind entity op action point] :as c} net base]
  (let [sdk (client/make-sdk (t/at-path (vs/jm "base" base "auth" (vs/jm "active" false))))
        ent ((ens entity "make") sdk nil)
        opfn (when op (ens entity op))
        answer (fn [type body] (reset! (:answer net) {:type type :body body}))
        arrived (fn [] (or (last @(:arrivals net)) (t/fail! "nothing arrived")))]
    (case kind
      :encoded
      (let [rb (vs/getprop point "body")
            [data expect] (plan rb)
            names (set (map first expect))]
        (answer "application/json" (bytes-of "{\"id\":\"p1\"}"))
        (opfn ent (jmap (concat (params point) (select action) data)) nil)
        (let [got (if (= "form" (vs/getprop rb "kind"))
                    (do (t/is-eq (get-in (arrived) [:headers "content-type"]) (vs/getprop rb "media") "content type")
                        (form-pairs (arrived)))
                    (multipart (arrived)))]
          (t/is-eq (filterv #(names (first %)) got) expect "the parts that arrived")))

      :rawsend
      (let [rb (vs/getprop point "body")]
        (answer "application/json" (bytes-of "{\"id\":\"p1\"}"))
        ((:data-set ent) (jmap (params point)))
        ((:match-set ent) (jmap (params point)))
        (if (true? (vs/getprop rb "binary"))
          (let [got (handle-put (handle-of entity ent action)
                                (binary/bytes (content op) {:type (vs/getprop rb "media")}))]
            (t/is-true (identical? got ent) "put resolves to the entity")
            (t/is-eq (vec (:body (arrived))) (vec (content op)) "the bytes that arrived"))
          (let [text (str "text \"" op "\"\n")]
            (opfn ent (jmap (concat (select action) [["$body" text]])) nil)
            (t/is-eq (String. ^bytes (:body (arrived)) "UTF-8") text "the text that arrived")))
        (t/is-eq (get-in (arrived) [:headers "content-type"]) (vs/getprop rb "media") "content type"))

      :rawbody
      (let [rb (vs/getprop point "body")
            bytes (content op)]
        (answer "application/json" (bytes-of "{\"id\":\"p1\"}"))
        (t/is-true (identical? ent (opfn ent (jmap (concat (params point) (select action)
                                                          [["$body" (binary/bytes bytes {:type (vs/getprop rb "media")})]])) nil))
                   "the operation resolves to the entity")
        (t/is-eq (vec (:body (arrived))) (vec bytes) "the bytes that arrived")
        (t/is-eq (get-in (arrived) [:headers "content-type"]) (vs/getprop rb "media") "content type"))

      :bare
      (let [small (client/make-sdk (t/at-path (vs/jm "base" base "auth" (vs/jm "active" false) "limit" (vs/jm "buffer" 1024))))
            ent ((ens entity "make") small nil)
            pulled (atom 0)
            stream (proxy [java.io.InputStream] []
                     (read
                       ([] (throw (UnsupportedOperationException.)))
                       ([b] (.read ^java.io.InputStream this b 0 (alength ^bytes b)))
                       ([b off len] (if (>= @pulled 64) -1 (do (swap! pulled inc) (min (int len) 512))))))
            call #(opfn ent (jmap (concat (params point) (select action) [["$body" %]])) nil)]
        ((:data-set ent) (jmap (params point)))
        ((:match-set ent) (jmap (params point)))
        (let [e (try (call stream) nil (catch clojure.lang.ExceptionInfo e (core/ex->sdk e)))]
          (t/is-eq (:code e) "binary_too_large" "refused")
          (t/is-true (str/includes? (:msg e) "binary-stream") (:msg e))
          (t/is-true (<= @pulled 4) (str "the stream was read on to chunk " @pulled))
          (t/is-eq @(:arrivals net) [] "nothing arrived"))
        (answer "application/json" (bytes-of "{\"id\":\"p1\"}"))
        (call (java.io.ByteArrayInputStream. (byte-array 1024)))
        (t/is-eq (alength ^bytes (:body (arrived))) 1024 "sent whole"))

      :refuse
      (let [lost (vs/jm "title" "lost" "meta" (vs/jm "file" (binary/bytes (bytes-of "x"))))]
        ((:data-set ent) (vs/jm "title" "kept"))
        (let [e (try ((:data-set ent) lost) nil (catch clojure.lang.ExceptionInfo e (core/ex->sdk e)))]
          (t/is-eq (:code e) "binary_source_refused" "refused")
          (t/is-true (str/includes? (:msg e) "meta.file") (:msg e))
          (t/is-deep ((:data-get ent)) (vs/jm "title" "kept") "the record it had")))

      :store-read
      (let [sl (or action "")
            [_ ent] (offline entity point)
            e (try (handle-bytes (handle-of entity ent action)) nil (catch clojure.lang.ExceptionInfo e (core/ex->sdk e)))
            seed (bytes-of (str "seed\u0000" sl))
            [_ seeded] (offline entity point (vs/jm entity (vs/jm "p1" (vs/jm (if (= "" sl) "$body" sl)
                                                                                (vs/jm "data" seed "type" (vs/getprop (vs/getprop point "response") "media"))))))]
        (t/is-eq (core/err-status e) 404 "never written")
        (t/is-eq (vec (handle-bytes (handle-of entity seeded action))) (vec seed) "the seed"))

      :store-write
      (let [sl (or action "")
            [sdk ent] (offline entity point)
            bytes (content (str "offline " sl))
            h (handle-of entity ent action)]
        ((:match-set ent) (jmap (concat (params (:read c)) (params point))))
        (t/is-true (identical? ent (handle-put h (binary/bytes bytes {:type (vs/getprop (vs/getprop point "body") "media")})))
                   "put resolves to the entity")
        (t/is-eq (vec (handle-bytes h)) (vec bytes) "read back")
        (t/is-false (str/includes? (vs/jsonify ((:data-get ent))) "offline") "the bytes reached the record")
        (let [store (-> ((get @(test-feature sdk) "slots")) (vs/getprop entity) (vs/getprop "p1") (vs/getprop (if (= "" sl) "$body" sl)))]
          (t/is-eq (sort (vs/keysof store)) ["etag" "size" "type"] "slots")
          (t/is-eq (vs/getprop store "size") (alength bytes) "size")))

      :store-plain
      (let [match (params point)
            sdk (client/test-sdk (vs/jm "entity" (vs/jm entity (vs/jm "p1" (jmap match)))) nil)
            ent ((ens entity "make") sdk nil)
            bytes (content (str "plain " op))]
        (when (not= "create" op)
          ((:data-set ent) (jmap match))
          ((:match-set ent) (jmap match)))
        (t/is-true (identical? ent (opfn ent (jmap (concat match (select action)
                                                          [["$body" (binary/bytes bytes {:type (vs/getprop (vs/getprop point "body") "media")})]])) nil))
                   "the operation resolves to the entity")
        (let [made ((:data-get ent))
              kept (vs/getprop ((get @(test-feature sdk) "slots")) entity)]
          (t/is-true (vs/ismap made) "no record was answered")
          (when (not= "raw" (vs/getpath point "response.kind"))
            (t/is-some (vs/getprop made "id") (str "the record has no id: " (vs/jsonify made))))
          (t/is-false (str/includes? (vs/jsonify made) "plain ") "the bytes reached the record")
          (t/is-true (or (nil? kept) (zero? (vs/size kept))) "the bytes were kept")))

      :store-parts
      (let [sdk (client/test-sdk (vs/jm "entity" (vs/jm entity (vs/jm))) nil)
            ent ((ens entity "make") sdk nil)
            bytes (content (str "part " action))]
        (opfn ent (jmap (concat (params point) [[action (binary/bytes bytes {:type (:media c)})]])) nil)
        (let [made ((:data-get ent))]
          (t/is-false (str/includes? (vs/jsonify made) "part ") "the bytes reached the record")
          ((:match-set ent) (jmap (for [[n _] (params (:read c))] [n (or (vs/getprop made n) (vs/getprop made "id"))])))
          (t/is-eq (vec (handle-bytes (handle-of entity ent action))) (vec bytes) "the part read back")))

      :store-kept
      (let [sdk (client/test-sdk (vs/jm "entity" (vs/jm entity (vs/jm))) nil)
            ent ((ens entity "make") sdk nil)]
        (opfn ent (jmap (concat (remove #(= "id" (first %)) (params (:read c)))
                                (params point) (select action) [["title" "kept"]])) nil)
        (let [made ((:data-get ent))
              loaded ((ens entity "load") ent (jmap (concat (params (:read c)) [["id" (vs/getprop made "id")]])) nil)]
          (t/is-eq (vs/getprop ((:data-get loaded)) "title") "kept" "load finds it")))

      :rawread
      (let [rs (vs/getprop point "response")
            reqmatch (jmap (concat (params point) (select action)))]
        ((:data-set ent) (jmap (params point)))
        ((:match-set ent) (jmap (params point)))
        (if (true? (vs/getprop rs "binary"))
          (do (answer (vs/getprop rs "media") (content op))
              (t/is-eq (vec (handle-bytes (handle-of entity ent action))) (vec (content op)) "the bytes read")
              (t/is-throws #(opfn ent reqmatch nil) "binary_sink_required" "the plain op is refused"))
          (let [text (str "café " op)
                explain (vs/jm)]
            (answer (vs/getprop rs "media") (.getBytes text "UTF-8"))
            (t/is-true (identical? (opfn ent reqmatch (vs/jm "explain" explain)) ent)
                       "load resolves to the entity")
            (t/is-eq (vs/getprop ((:data-get ent)) "$body") text "the text read")
            (t/is-eq (vs/getprop (vs/getprop explain "result") "text") text "the result's text")))))))

(defn- listen [net]
  (let [server (HttpServer/create (InetSocketAddress. "127.0.0.1" 0) 0)]
    (.createContext server "/"
                    (reify HttpHandler
                      (handle [_ ex]
                        (let [^HttpExchange ex ex
                              sent (.readAllBytes (.getRequestBody ex))
                              headers (into {} (for [[k hv] (.getRequestHeaders ex)] [(core/lower k) (first hv)]))
                              {:keys [type ^bytes body] :or {type "application/json" body (byte-array 0)}} @(:answer net)]
                          (swap! (:arrivals net) conj {:method (.getRequestMethod ex) :headers headers :body sent})
                          (.add (.getResponseHeaders ex) "Content-Type" type)
                          (.sendResponseHeaders ex 200 (alength body))
                          (with-open [out (.getResponseBody ex)] (.write out body))))))
    (.start server)
    server))

(declare run-origins run-limits)

(declare run-core-read)

(defn run [rec]
  (let [all (into (cases) (store-cases))
        left (left-out)
        points (coded)
        missed (filterv (fn [label] (not-any? #(or (= label (:label %)) (str/starts-with? (:label %) (str label " ")))
                                              (concat left all)))
                        (map :label (filter :driven points)))
        net {:answer (atom {}) :arrivals (atom [])}
        server (listen net)
        base (str "http://127.0.0.1:" (.getPort (.getAddress ^HttpServer server)))
        ran (atom 0)
        failed (atom 0)]
    (t/run-check rec "codec: this SDK has a point to drive"
                 #(do (t/is-true (seq points) "no form, multipart or raw point was found")
                      (t/is-eq missed [] "no case drives these")))
    (when (and (seq points) (not-any? :driven points))
      (println (str "codec: skipped, the suite sends what a write sends and reads what a load reads, "
                    "so it drives none of " (str/join ", " (map :label points)))))
    (try
      (doseq [c all]
        (reset! (:answer net) {})
        (reset! (:arrivals net) [])
        (swap! ran inc)
        (t/run-check (fn [name ok? msg] (when-not ok? (swap! failed inc)) (rec name ok? msg))
                     (str "codec: " (:label c))
                     #(run-case c net base)))
      (finally (.stop ^HttpServer server 0)))
    (run! println (map :line left))
    (println (str "codec: ran " @ran " case(s), " @failed " failed"))
    (run-origins rec)
    (run-limits rec)
    (run-core-read rec)))


;; ---- other origins -------------------------------------------------------------
;;
;; A slot's transfer and other origins, through the client's own handle and
;; its fetcher: the API redirects, a second origin records what reaches it. A
;; download follows bare of every credential, an upload is refused, and the
;; Location's query never reaches a diagnostic.

(def ^:private SECRET "ORIGIN-SECRET-w2e3r4t5")
(def ^:private CAPABILITY "CAPSIG-q1w2e3r4t5")

(defn- origin-slots []
  (vec (for [[ename ent] (entries (vs/getprop (config/shared-config) "entity"))
             opname ["load" "update" "patch" "create"]
             :let [op (vs/getpath ent (str "op." opname))]
             point (points-of op)
             :when (nil? (transfer-header op point))
             :let [rs (vs/getprop point "response") rb (vs/getprop point "body")
                   way (cond
                         (and (= "load" opname) (= "raw" (vs/getprop rs "kind")) (true? (vs/getprop rs "binary"))) :read
                         (and (not= "load" opname) (= "raw" (vs/getprop rb "kind")) (true? (vs/getprop rb "binary"))) :write)]
             :let [action (vs/getprop (vs/getprop point "select") "$action")]
             :when (and way (not (session? ename)) (slot? ename (name way) opname action))]
         {:entity ename :way way :point point :action (vs/getprop (vs/getprop point "select") "$action")
          :media (vs/getprop (if (= :read way) rs rb) "media")})))

(defn- origin-listener [where net]
  (let [server (HttpServer/create (InetSocketAddress. "127.0.0.1" 0) 0)]
    (.createContext server "/"
                    (reify HttpHandler
                      (handle [_ ex]
                        (let [^HttpExchange ex ex
                              sent (.readAllBytes (.getRequestBody ex))
                              headers (into {} (for [[k hv] (.getRequestHeaders ex)] [(core/lower k) (first hv)]))
                              method (.getRequestMethod ex)
                              path (.getPath (.getRequestURI ex))
                              url (str (.getRequestURI ex))
                              other @(:other net)
                              reply (fn [status hs ^bytes body]
                                      (doseq [[k v] hs] (.add (.getResponseHeaders ex) k v))
                                      (.sendResponseHeaders ex status (if (zero? (alength body)) -1 (alength body)))
                                      (when (pos? (alength body)) (with-open [out (.getResponseBody ex)] (.write out body)))
                                      (.close ex))]
                          (swap! (:arrivals net) conj {:where where :method method :path path :url url :headers headers :body sent})
                          (cond
                            (= "other" where)
                            (reply 200 [["Content-Type" (get headers "x-want" "application/octet-stream")]]
                                   (bytes-of (if (= "GET" method) "FAR-BYTES" "{}")))
                            (= "/up-landed" path) (reply 200 [["Content-Type" "application/json"]] (bytes-of "{}"))
                            (= "/up-in" path) (reply 307 [["Location" "/up-landed"]] (byte-array 0))
                            (= "/dl-out" path) (reply 302 [["Location" (str other "/file?sig=" CAPABILITY "&x=1")]] (byte-array 0))
                            (= "/up-out" path) (reply 307 [["Location" (str other "/up")]] (byte-array 0))
                            :else (reply (if (= "GET" method) 302 307) [["Location" (str other "/far?sig=" CAPABILITY)]]
                                         (byte-array 0)))))))
    (.start server)
    server))

;; Where this SDK carries it, retry is on: it repeats no refusal.
(defn- origin-opts [api want hosts]
  (t/signed (doto (t/credential SECRET SECRET)
              (.putAll ^java.util.Map
                       (vs/jm "base" api "clean" (vs/jm "values" (vs/jt SECRET))
                              "headers" (cond-> (vs/jm "authorization" (str "Bearer " SECRET))
                                          want (doto (.put "x-want" want)))
                              "feature" (cond-> (vs/jm)
                                          (vs/getpath (config/shared-config) "feature.retry")
                                          (doto (.put "retry" (vs/jm "active" true "delay" (vs/jm "min" 1))))
                                          hosts
                                          (doto (.put "binary" (vs/jm "hosts" (apply vs/jt hosts))))))))))

(defn- origin-sdk
  ([api] (origin-sdk api nil nil))
  ([api want hosts] (client/make-sdk (t/at-path (origin-opts api want hosts)))))

;; A signer that hashes the body cannot read a stream, so a stream goes out on
;; the scheme keyed pins; nil where the API declares none.
(defn- stream-sdk [api]
  (when-let [opts (t/keyed (origin-opts api nil nil))] (client/make-sdk (t/at-path opts))))

;; The credential where a listener may see it: where this API's own auth puts
;; it (a header, a Basic pair, a cookie, the query), or in the header these
;; cases set, which is all an API declaring no auth carries.
(defn- carries? [arrival]
  (let [basic (second (re-find #"(?i)^basic\s+(\S+)" (str (get-in arrival [:headers "authorization"]))))
        pair (if basic
               (try (String. (.decode (java.util.Base64/getDecoder) ^String basic) "UTF-8")
                    (catch IllegalArgumentException _ ""))
               "")]
    (boolean (or (some #(str/includes? (str %) SECRET) (vals (:headers arrival)))
                 (str/includes? (str (:url arrival)) SECRET)
                 (str/includes? pair SECRET)))))

(defn- fetch-ctx [sdk] (core/make-context (vs/jm) (core/client-root-ctx sdk)))

(defn- fetch [ctx url fd] ((core/uget ctx :fetcher) ctx url fd))

(defn- transfer-def
  ([method direction] (transfer-def method direction nil))
  ([method direction body]
   (cond-> (vs/jm "method" method "headers" (vs/jm "authorization" (str "Bearer " SECRET))
                  "transfer" (vs/jm "slot" "file" "direction" direction))
     (some? body) (doto (.put "body" body))
     (instance? java.io.InputStream body) (doto (.put "duplex" "half")))))

(declare origins-cases)

;; Without a binary slot there is nothing to send to another origin.
(defn- run-origins [rec]
  (let [slots (origin-slots)
        lack (remove nil? [(when-not (some #(= :read (:way %)) slots) "no read slot to follow")
                           (when-not (some #(= :write (:way %)) slots) "no write slot to refuse")])]
    (if (seq slots)
      (do (when (seq lack) (println (str "binary: origins has " (str/join " and " lack))))
          (origins-cases rec))
      (do (println "binary: origins skipped, this SDK declares no binary slot")
          (println "binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)")))))

(defn- origins-cases [rec]
  (let [net {:arrivals (atom []) :other (atom nil)}
        api (origin-listener "api" net)
        other (origin-listener "other" net)
        apibase (str "http://127.0.0.1:" (.getPort (.getAddress ^HttpServer api)))
        tally (atom {:refused 0 :followed 0 :leaked 0})
        wheres (fn [] (mapv :where @(:arrivals net)))
        bare (fn []
               (t/is-true (some #(and (= "api" (:where %)) (carries? %)) @(:arrivals net))
                          "the API itself was not sent the credential")
               (let [leaked (count (filter #(and (= "other" (:where %)) (carries? %))
                                           @(:arrivals net)))]
                 (swap! tally update :leaked + leaked)
                 (t/is-eq leaked 0 "a credential reached another origin")))
        check (fn [name thunk] (reset! (:arrivals net) []) (t/run-check rec (str "binary: origins: " name) thunk))
        refused (fn [thunk] (try (thunk) nil (catch clojure.lang.ExceptionInfo e (core/ex->sdk e))))]
    (reset! (:other net) (str "http://localhost:" (.getPort (.getAddress ^HttpServer other))))
    (try
      (check "this SDK has a slot to send to another origin" #(t/is-true (seq (origin-slots)) "no binary slot was found"))
      (doseq [{:keys [entity way point action media]} (origin-slots)]
        (check (str entity " slot \"" (or action "") "\": "
                    (if (= :read way) "a download follows to another origin, bare" "an upload never follows to another origin"))
               (fn []
                 (let [sdk (origin-sdk apibase (if (= :read way) media "application/json") nil)
                       ent ((ens entity "make") sdk nil)
                       h (do ((:data-set ent) (jmap (params point))) ((:match-set ent) (jmap (params point)))
                             (handle-of entity ent action))
                       explain (vs/jm)]
                   (if (= :read way)
                     (do (t/is-eq (String. ^bytes (handle-bytes h nil (vs/jm "explain" explain)) "UTF-8") "FAR-BYTES" "bytes")
                         (t/is-eq (wheres) ["api" "other"] "arrivals")
                         (bare)
                         (t/is-false (str/includes? (vs/jsonify explain) CAPABILITY) "the Location reached a diagnostic")
                         (swap! tally update :followed inc))
                     (let [e (refused #(handle-put h (binary/bytes (bytes-of "UP") {:type media}) nil (vs/jm "explain" explain)))]
                       (t/is-eq (:code e) "binary_redirect_refused" "refused")
                       (t/is-eq (wheres) ["api"] "arrivals")
                       (t/is-true (pos? (vs/size explain)) "the explain record is empty")
                       (t/is-false (str/includes? (str (:msg e) (vs/jsonify explain)) CAPABILITY) "the Location reached a diagnostic")
                       (swap! tally update :refused inc)))))))

      (check "a request that is not a transfer follows as before, and registers nothing"
             (fn []
               (let [ctx (fetch-ctx (origin-sdk apibase))
                     [res _] (fetch ctx (str apibase "/dl-out") (vs/jm "method" "GET" "headers" (vs/jm "authorization" (str "Bearer " SECRET))))]
                 (t/is-eq (vs/getprop res "status") 200 "followed")
                 (t/is-eq (wheres) ["api" "other"] "arrivals")
                 (t/is-eq (core/u-clean ctx CAPABILITY) CAPABILITY "nothing registered")
                 (let [[res _] (fetch ctx (str apibase "/up-out")
                                      (vs/jm "method" "PUT" "headers" (vs/jm) "body" (bytes-of "UP")))]
                   (t/is-eq (vs/getprop res "status") 307 "a body is not sent on")))))

      (check "a download takes another origin's Location as a secret"
             (fn []
               (let [ctx (fetch-ctx (origin-sdk apibase))
                     [res _] (fetch ctx (str apibase "/dl-out") (transfer-def "GET" "read"))]
                 (t/is-eq (vs/getprop res "status") 200 "followed")
                 (t/is-eq (wheres) ["api" "other"] "arrivals")
                 (bare)
                 (t/is-false (str/includes? (str (core/u-clean ctx (str "at " @(:other net) "/file?sig=" CAPABILITY))) CAPABILITY)
                             "the capability is masked"))))

      (check "an upload to another origin is refused, whatever its body or direction"
             (fn []
               (let [ctx (fetch-ctx (origin-sdk apibase))
                     streamer (some-> (stream-sdk apibase) fetch-ctx)]
                 (doseq [[via fd] [[ctx (transfer-def "PUT" "write" (bytes-of "UP"))]
                                   [streamer (transfer-def "PUT" "write" (java.io.ByteArrayInputStream. (bytes-of "UP")))]
                                   [ctx (transfer-def "PUT" "read" (bytes-of "UP"))]]]
                   (if (nil? via)
                     (println (str "binary: origins: a stream upload skipped: " t/UNKEYED))
                     (do (reset! (:arrivals net) [])
                         (let [[_ e] (fetch via (str apibase "/up-out") fd)]
                           (t/is-eq (:code e) "binary_redirect_refused" "refused")
                           (t/is-true (str/includes? (:msg e) "an upload never follows a redirect to another origin") (:msg e))
                           (t/is-eq (wheres) ["api"] "arrivals")
                           (swap! tally update :refused inc))))))))

      (check "an upload follows to a host the hosts option names, bare"
             (fn []
               (let [ctx (fetch-ctx (origin-sdk apibase nil ["localhost"]))
                     [res _] (fetch ctx (str apibase "/up-out") (transfer-def "PUT" "write" (bytes-of "UP")))]
                 (t/is-eq (vs/getprop res "status") 200 "followed")
                 (t/is-eq (wheres) ["api" "other"] "arrivals")
                 (t/is-eq (String. ^bytes (:body (last @(:arrivals net))) "UTF-8") "UP" "the body")
                 (bare))))

      (if-let [streamer (stream-sdk apibase)]
        (check "a stream is sent again on a same-origin hop only from its reopen"
               (fn []
                 (let [ctx (fetch-ctx streamer)
                       body #(java.io.ByteArrayInputStream. (bytes-of "stream"))
                       [_ e] (fetch ctx (str apibase "/up-in") (transfer-def "PUT" "write" (body)))]
                   (t/is-eq (:code e) "binary_redirect_refused" "refused")
                   (t/is-true (str/includes? (:msg e) "cannot be sent again") (:msg e))
                   (t/is-eq (wheres) ["api"] "one arrival")
                   (reset! (:arrivals net) [])
                   (let [opened (atom 0)
                         fd (doto (transfer-def "PUT" "write" (body)) (.put "reopen" (fn [] (swap! opened inc) (body))))
                         [res _] (fetch ctx (str apibase "/up-in") fd)]
                     (t/is-eq (vs/getprop res "status") 200 "followed")
                     (t/is-eq @opened 1 "reopened once")
                     (t/is-eq (mapv :path @(:arrivals net)) ["/up-in" "/up-landed"] "arrivals")
                     (t/is-true (every? #(= "stream" (String. ^bytes (:body %) "UTF-8")) @(:arrivals net)) "both carry the body")
                     (t/is-true (every? #(= (str "Bearer " SECRET) (get-in % [:headers "authorization"])) @(:arrivals net))
                                "the same origin keeps its credential")))))
        (println (str "binary: origins: a stream sent again skipped: " t/UNKEYED)))

      (check "a download to a host the hosts option does not name is refused"
             (fn []
               (let [ctx (fetch-ctx (origin-sdk apibase nil ["cdn.example.com"]))
                     [_ e] (fetch ctx (str apibase "/dl-out") (transfer-def "GET" "read"))]
                 (t/is-eq (:code e) "binary_redirect_refused" "refused")
                 (t/is-false (str/includes? (:msg e) CAPABILITY) "no capability")
                 (t/is-eq (wheres) ["api"] "arrivals")
                 (swap! tally update :refused inc))))

      (check "the hop rule"
             (fn []
               (let [ctx (fetch-ctx (origin-sdk apibase))
                     listed (fetch-ctx (origin-sdk apibase nil ["plain.example"]))
                     read (vs/jm "direction" "read")
                     write (vs/jm "direction" "write")
                     hop (fn [t from to] (core/transfer-hop-refusal (if (str/includes? to "plain") listed ctx) t (vs/jm) from to))
                     has (fn [v frag] (and (string? v) (str/includes? v frag)))]
                 (t/is-nil (hop read "https://a.example/x" "https://b.example/y") "https other origin")
                 (t/is-true (has (hop read "https://a.example/x" "http://b.example/y") "https for http") "https->http")
                 (t/is-true (has (hop read "https://a.example/x" "http://a.example/y") "https for http") "https->http same host")
                 (t/is-true (has (hop read "https://127.0.0.1/x" "http://localhost/y") "https for http") "loopback https->http")
                 (t/is-true (has (hop read "http://a.example/x" "http://b.example/y") "only over https") "http other")
                 (t/is-true (has (hop read "http://a.example/x" "ftp://b.example/y") "leaves http") "ftp")
                 (t/is-nil (hop read "http://127.0.0.1:1/x" "http://localhost:2/y") "loopback http")
                 (t/is-nil (hop read "http://a.example/x" "http://plain.example/y") "listed http")
                 (t/is-true (has (hop read "https://a.example/x" "http://plain.example/y") "https for http") "listed from https")
                 (t/is-true (has (hop write "https://a.example/x" "https://b.example/y") "an upload never follows") "upload"))))
      (finally
        (.stop ^HttpServer api 0)
        (.stop ^HttpServer other 0)
        (let [{:keys [refused followed leaked]} @tally]
          (println (str "binary: origins refused " refused " redirect(s), followed " followed ", leaked " leaked
                        " credential(s)")))))))

;; ---- connect and idle limits ---------------------------------------------------
;;
;; A file transfer's limits, at the client's own fetcher against a listener
;; that stalls each way. A record request keeps its own behaviour.

(defn- limits-listener []
  (let [server (HttpServer/create (InetSocketAddress. "127.0.0.1" 0) 0)
        pool (java.util.concurrent.Executors/newCachedThreadPool)
        ;; Far past every limit a case sets: a limit that does not fire fails
        ;; the case rather than hanging it. The exchange shows no client going,
        ;; so a stall ends here, or when the listener stops.
        stall #(Thread/sleep 10000)]
    (.setExecutor server pool)
    (.createContext server "/"
                    (reify HttpHandler
                      (handle [_ ex]
                        (let [^HttpExchange ex ex
                              path (.getPath (.getRequestURI ex))
                              head (fn [n] (.add (.getResponseHeaders ex) "Content-Type" "application/octet-stream")
                                     (.sendResponseHeaders ex 200 n)
                                     (.getResponseBody ex))]
                          (try
                            (case path
                              "/silent" (stall)
                              "/stall-upload" (stall)
                              "/stall-headers" (do (.flush (head 10)) (stall))
                              "/stall-body" (let [out (head 10)] (.flush out) (Thread/sleep 100) (.write out (bytes-of "abc")) (.flush out) (stall))
                              "/trickle" (with-open [out (head 8)]
                                           (dotimes [_ 8] (Thread/sleep 80) (.write out (bytes-of "x")) (.flush out))))
                            (catch InterruptedException _ nil)
                            (catch java.io.IOException _ nil)
                            (finally (try (.close ex) (catch java.io.IOException _ nil))))))))
    (.start server)
    [server pool]))

;; With retry and cache off: another attempt would find an upload's stream
;; spent, and a cache reads a body that declares no type.
(defn- limits-sdk [base limits]
  (client/make-sdk (t/at-path (vs/jm "base" base "auth" (vs/jm "active" false)
                                     "feature" (vs/jm "binary" (apply vs/jm (mapcat identity limits))
                                                      "retry" (vs/jm "active" false)
                                                      "cache" (vs/jm "active" false))))))

(defn- run-limits [rec]
  (let [[server ^java.util.concurrent.ExecutorService pool] (limits-listener)
        base (str "http://127.0.0.1:" (.getPort (.getAddress ^HttpServer server)))
        get-transfer (fn [path limits]
                       (fetch (fetch-ctx (limits-sdk base limits)) (str base path)
                              (vs/jm "method" "GET" "headers" (vs/jm) "transfer" (vs/jm "slot" "file" "direction" "read"))))
        timed-out (fn [e kind ms]
                    (t/is-eq (:code e) "timeout" "code")
                    (t/is-eq (:timeout e) {"kind" kind "ms" ms} "kind")
                    (t/is-eq (:msg e) (if (= "connect" kind)
                                        (str "File transfer did not start within its connect timeout of " ms "ms")
                                        (str "File transfer moved no byte within its idle timeout of " ms "ms")) "message"))
        check (fn [name thunk] (t/run-check rec (str "binary: limits: " name) thunk))]
    (try
      (check "a download that never starts fails its connect limit"
             #(timed-out (second (get-transfer "/silent" {"connect" 60})) "connect" 60))
      (check "a download whose body stalls fails its idle limit as the body is read"
             (fn []
               (doseq [path ["/stall-headers" "/stall-body"]]
                 (let [[res _] (get-transfer path {"idle" 1000})
                       e (try (.readAllBytes ^java.io.InputStream (vs/getprop res "stream")) nil
                              (catch clojure.lang.ExceptionInfo e (core/ex->sdk e)))]
                   (t/is-eq (vs/getprop res "status") 200 "the headers arrive")
                   (timed-out e "idle" 1000)))))
      (check "an upload the server never reads fails its idle limit, and is not drained"
             (fn []
               (let [endless (proxy [java.io.InputStream] []
                               (read ([] 120) ([b] (alength ^bytes b)) ([b off len] (int len))))
                     started (System/currentTimeMillis)
                     [_ e] (fetch (fetch-ctx (limits-sdk base {"idle" 100})) (str base "/stall-upload")
                                  (vs/jm "method" "PUT" "headers" (vs/jm) "body" endless "duplex" "half"
                                         "transfer" (vs/jm "slot" "file" "direction" "write")))]
                 (timed-out e "idle" 100)
                 (t/is-true (< (- (System/currentTimeMillis) started) 5000) "ended at once"))))
      ;; Well above the trickle's gaps, so a loaded machine cannot stall it.
      (check "a download that trickles within its idle limit arrives whole"
             (fn []
               (let [[res _] (get-transfer "/trickle" {"idle" 1500})]
                 (t/is-eq (String. (.readAllBytes ^java.io.InputStream (vs/getprop res "stream")) "UTF-8") "xxxxxxxx" "body"))))
      (check "a record request is not held to a transfer's limits"
             (fn []
               (let [[res _] (fetch (fetch-ctx (limits-sdk base {"connect" 1 "idle" 1})) (str base "/trickle")
                                    (vs/jm "method" "GET" "headers" (vs/jm)))]
                 (t/is-eq (String. ^bytes ((vs/getprop res "bytes")) "UTF-8") "xxxxxxxx" "body"))))
      (finally
        (.stop ^HttpServer server 0)
        (.shutdownNow pool)))))

;; ---- the core read --------------------------------------------------------------
;;
;; A slot's bytes() with the binary feature off: the core read holds the
;; type, identity and length rules by the functions the feature uses.

(defn- core-slot []
  (first (for [[ename ent] (sort-by key (into {} (vs/getprop (config/shared-config) "entity")))
               :let [op (vs/getpath ent "op.load")]
               p (points-of op)
               :when (nil? (transfer-header op p))
               :let [rs (vs/getprop p "response")]
               :let [action (vs/getprop (vs/getprop p "select") "$action")]
               :when (and (= "raw" (vs/getprop rs "kind")) (true? (vs/getprop rs "binary")) (not (session? ename))
                          (slot? ename "read" "load" action))]
           {:entity ename :action action :media (vs/getprop rs "media")
            :params (mapv first (params p))})))

(defn- core-read [slot headers body]
  (let [sent (atom nil)
        fetch (fn [_ fd]
                (reset! sent (vs/getprop fd "headers"))
                [(vs/jm "status" 200 "statusText" "OK" "headers" (apply vs/jm (mapcat identity headers))
                        "json" (fn [] nil) "stream" body) nil])
        c (client/make-sdk (t/at-path (vs/jm "base" "http://api.test" "auth" (vs/jm "active" false) "system" (vs/jm "fetch" fetch))))
        ens (fn [sym] (requiring-resolve (symbol (str "sdk.entity." (:entity slot)) sym)))
        ent ((ens "make") c nil)
        ids (apply vs/jm (mapcat (fn [p] [p "p1"]) (:params slot)))]
    ((:data-set ent) ids)
    ((:match-set ent) (apply vs/jm (mapcat (fn [p] [p "p1"]) (:params slot))))
    (let [h (if (nil? (:action slot)) ((ens "binary") ent) ((ens "binary") ent (:action slot)))
          out (try ((requiring-resolve 'sdk.codec.handle/bytes) h)
                   (catch clojure.lang.ExceptionInfo e (or (core/ex->sdk e) (throw e))))]
      [out @sent])))

(defn- run-core-read [rec]
  (when-let [slot (core-slot)]
    (let [ran (atom 0) failed (atom 0)
          typed (fn [& extra] (cons ["content-type" (:media slot)] extra))
          utf8 (fn [^String s] (.getBytes s "UTF-8"))
          cases [["an answer whose coding is identity, listed twice, is read; identity is asked for"
                  (fn [] (let [[got sent] (core-read slot (typed ["content-encoding" "identity, IDENTITY"]) [(utf8 "FILE")])]
                           (t/is-eq (String. ^bytes got "UTF-8") "FILE" "the bytes")
                           (t/is-eq (vs/getprop sent "accept-encoding") "identity" "identity asked")))]
                 ["a coded answer is refused"
                  (fn [] (let [[e _] (core-read slot (typed ["content-encoding" "gzip"]) [(utf8 "FILE")])]
                           (t/is-eq (:code e) "binary_type_unexpected" (pr-str e))
                           (t/is-true (str/includes? (:msg e) "content-encoding gzip") (:msg e))))]
                 ["an answer of another type is refused"
                  (fn [] (t/is-eq (:code (first (core-read slot [["content-type" "text/html"]] [(utf8 "<html>")]))) "binary_type_unexpected" "type"))]
                 ["a body short of its declared length is truncated"
                  (fn [] (let [[e _] (core-read slot (typed ["content-length" "200"]) [(byte-array 100)])]
                           (t/is-eq (:code e) "binary_truncated" (pr-str e))
                           (t/is-true (str/includes? (:msg e) "100 of the 200 bytes") (:msg e))))]
                 ["a read that fails is truncated, its cause unseen"
                  (fn [] (let [body (lazy-seq (cons (byte-array 40) (lazy-seq (throw (java.io.IOException. "socket gone at /local/y")))))
                               [e _] (core-read slot (typed ["content-length" "100"]) body)]
                           (t/is-eq (:code e) "binary_truncated" (pr-str e))
                           (t/is-false (str/includes? (pr-str e) "/local/y") (pr-str e))))]]]
      (doseq [[nm f] cases]
        (swap! ran inc)
        (t/run-check (fn [n ok? msg] (when-not ok? (swap! failed inc)) (rec n ok? msg)) (str "codec: core read: " nm) f))
      (println (str "codec: core read ran " @ran " case(s), " @failed " failed")))))
