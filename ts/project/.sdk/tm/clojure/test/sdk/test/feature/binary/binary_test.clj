;; ProjectName SDK binary feature suite.
;;
;; Every binary slot this SDK has, moved through the binary feature against
;; a local listener that honours ranges and validators, serves digests and a
;; file name, and misbehaves when a case asks it to. The slots come from the
;; client's own config, so no case names an entity.
(ns sdk.test.feature.binary.binary-test
  (:require [voxgig.struct :as vs]
            [clojure.string :as str]
            [clojure.java.io :as io]
            [sdk.core :as core]
            [sdk.config :as config]
            [sdk.client :as client]
            [sdk.binary-source :as binary]
            [sdk.codec.handle :as handle]
            [sdk.testutil :as t])
  (:import [com.sun.net.httpserver HttpServer HttpHandler HttpExchange]
           [java.net InetSocketAddress]))

(def ^:private ETAG "\"v1\"")
(def ^:private SIZE 70000)

(defn- latin1 ^bytes [^String s] (.getBytes s "ISO-8859-1"))

(defn- entries [node] (if (vs/ismap node) (sort-by key (into {} node)) []))

(defn- slots []
  (let [all (for [[ename ent] (entries (vs/getprop (config/make-config) "entity"))
                  [opname op] (entries (vs/getprop ent "op"))
                  point (let [p (vs/getprop op "points")] (if (vs/islist p) (vec p) []))
                  :let [action (vs/getprop (vs/getprop point "select") "$action")
                        rs (vs/getprop point "response")
                        rb (vs/getprop point "body")
                        parts (mapv str (let [p (vs/getprop point "parts")] (if (vs/islist p) p [])))
                        fields (let [f (vs/getprop rb "fields")] (if (vs/islist f) (vec f) []))
                        file (some #(when (true? (vs/getprop % "binary")) %) fields)]]
              {:entity ename :op opname :slot (or action "") :action action :parts parts
               :url (str "/" (str/join "/" (map #(if (str/starts-with? % "{") "p1" %) parts)))
               :read (and (= "load" opname) (= "raw" (vs/getprop rs "kind")) (true? (vs/getprop rs "binary")))
               :write (and (#{"update" "patch" "create"} opname) (= "raw" (vs/getprop rb "kind")) (true? (vs/getprop rb "binary")))
               :multipart (and (#{"create" "update" "patch"} opname) (= "multipart" (vs/getprop rb "kind")) (some? file))
               :field (when file (vs/getprop file "name"))
               :media (vs/getprop rs "media")})]
    {:read (filterv :read all)
     :write (reduce (fn [acc s] (if (some #(and (= (:entity %) (:entity s)) (= (:slot %) (:slot s))) acc) acc (conj acc s)))
                    [] (filter :write all))
     :multipart (filterv :multipart all)}))

(defn- jmap [pairs] (let [m (vs/jm)] (doseq [[k v] pairs] (.put ^java.util.Map m k v)) m))

(defn- params [slot] (vec (keep #(when-let [[_ n] (re-matches #"^\{(.+)\}$" %)] [n "p1"]) (:parts slot))))

(defn- select [slot] (if (nil? (:action slot)) [] [["$action" (:action slot)]]))

(defn- ens [ename sym] (requiring-resolve (symbol (str "sdk.entity." ename) sym)))

(defn- sdk
  ([base] (sdk base [] []))
  ([base opts] (sdk base opts []))
  ([base opts sdkopts]
   (client/make-sdk (jmap (concat [["base" base]] sdkopts
                                  [["feature" (jmap [["binary" (jmap (cons ["active" true] opts))]])]])))))

(defn- handle-of [c slot]
  (let [ent ((ens (:entity slot) "make") c nil)]
    ((:data-set ent) (jmap (params slot)))
    ((:match-set ent) (jmap (params slot)))
    [ent (if (= "" (:slot slot)) ((ens (:entity slot) "binary") ent) ((ens (:entity slot) "binary") ent (:slot slot)))]))

(defn- refused [f]
  (let [e (try (f) ::none (catch Throwable e e))]
    (when (= ::none e) (t/fail! "expected a refusal"))
    (or (core/ex->sdk e) (throw e))))

(defn- sha [alg ^bytes body]
  (str alg "=:" (.encodeToString (java.util.Base64/getEncoder)
                                  (.digest (java.security.MessageDigest/getInstance (if (= "sha-256" alg) "SHA-256" "SHA-512")) body)) ":"))

(defn- tmpdir [] (str (java.nio.file.Files/createTempDirectory "binary-test-" (make-array java.nio.file.attribute.FileAttribute 0))))

(defn- ls [dir] (vec (sort (.list (io/file dir)))))

(defn- file-of ^bytes [^String url]
  (let [b (byte-array SIZE)]
    (dotimes [i SIZE] (aset-byte b i (unchecked-byte (bit-and (+ (* i 7) (count url)) 255))))
    b))

(defn- same? [a b] (java.util.Arrays/equals ^bytes a ^bytes b))

(defn- slice ^bytes [^bytes b from n] (java.util.Arrays/copyOfRange b (int from) (int (+ from n))))

(defn- label [slot] (str (:entity slot) "." (:op slot) (when-not (= "" (:slot slot)) (str ":" (:slot slot)))))

;; A transport that answers with the listener's headers and one byte fewer
;; than they declare, as a reader: the response `stream` of the contract.
(defn- short-fetch []
  (fn [url fetchdef]
    (let [b (java.net.http.HttpRequest/newBuilder (java.net.URI/create url))]
      (doseq [item (or (vs/items (vs/getprop fetchdef "headers")) [])]
        (let [k (str/lower-case (str (vs/getprop item 0)))]
          (when-not (#{"content-length" "host" "connection"} k) (.setHeader b k (str (vs/getprop item 1))))))
      (let [resp (.send (java.net.http.HttpClient/newHttpClient) (.build b) (java.net.http.HttpResponse$BodyHandlers/ofByteArray))
            ^bytes all (.body resp)
            headers (vs/jm)]
        (doseq [[k v] (.map (.headers resp))] (.put ^java.util.Map headers (str/lower-case k) (str/join "," v)))
        [(vs/jm "status" (.statusCode resp) "statusText" "" "headers" headers "json" (fn [] nil)
                "stream" [(java.util.Arrays/copyOf all (dec (alength all)))]) nil]))))

(defn- fault! [net f & [nm]] (reset! (:fault net) f) (reset! (:name net) (or nm "take.bin")))

(defn- arrivals [net] @(:arrivals net))

(defn- read-cases [has slot]
  (let [url (:url slot)
        file (file-of url)
        add (fn [nm f] [(str (label slot) ": " nm) f])]
    (concat
     [(add "bytes() reads the whole file, verified"
           (fn [net base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-true (same? (handle/bytes h) file) "the bytes")
               (let [info (handle/info h)]
                 (t/is-eq (get info "size") SIZE "size")
                 (t/is-eq (get info "etag") ETAG "etag")
                 (t/is-eq (get info "name") "take.bin" "name")
                 (t/is-eq (get-in info ["digest" "verified"]) (has "digest") "verified"))
               (t/is-eq (get-in (first (arrivals net)) [:headers "accept-encoding"]) "identity" "identity asked"))))
      (add "bytes() reads a range {:start :length}"
           (fn [net base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-true (same? (handle/bytes h {:range {:start 10 :length 5}}) (slice file 10 5)) "the range")
               (t/is-eq (get-in (first (arrivals net)) [:headers "range"]) "bytes=10-14" "range header")
               (t/is-eq (get (handle/info h) "range") {"start" 10 "end" 14 "total" SIZE} "info range"))))
      (add "bytes() reads a range {:last}"
           (fn [_ base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-true (same? (handle/bytes h {:range {:last 4}}) (slice file (- SIZE 4) 4)) "the last bytes"))))
      (add "a range the server ignores is refused, unless taken whole"
           (fn [net base]
             (fault! net "norange")
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-eq (:code (refused #(handle/bytes h {:range {:start 0 :length 4}}))) "binary_range_ignored" "ignored")
               (t/is-eq (alength ^bytes (handle/bytes h {:range {:start 0 :length 4} :acceptWhole true})) SIZE "whole"))))
      (add "a 206 for another range is refused"
           (fn [net base]
             (fault! net "badrange")
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-eq (:code (refused #(handle/bytes h {:range {:start 0 :length 4}}))) "binary_truncated" "code"))))
      (add "an invalid range is refused before any request"
           (fn [net base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-eq (:code (refused #(handle/bytes h {:range {:start -1 :length 4}}))) "binary_range_invalid" "code")
               (t/is-eq (count (arrivals net)) 0 "nothing arrived"))))
      (add "an undeclared media type is refused"
           (fn [net base]
             (fault! net "wrongtype")
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-eq (:code (refused #(handle/bytes h))) "binary_type_unexpected" "code"))))
      (add "a compressed answer is refused"
           (fn [net base]
             (fault! net "gzip")
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-eq (:code (refused #(handle/bytes h))) "binary_type_unexpected" "code"))))
      (add "fewer bytes than declared is a failed transfer"
           (fn [_ base]
             (let [[_ h] (handle-of (sdk base [] [["system" (jmap [["fetch" (short-fetch)]])]]) slot)]
               (t/is-eq (:code (refused #(handle/bytes h))) "binary_truncated" "code"))))
      (add "past maxBuffer is refused in memory"
           (fn [_ base]
             (let [[_ h] (handle-of (sdk base [] [["maxBuffer" 100]]) slot)]
               (t/is-eq (:code (refused #(handle/bytes h))) "binary_too_large" "code"))))
      (add "past maxBuffer with no declared length is refused as it arrives"
           (fn [net base]
             (fault! net "chunked")
             (let [[_ h] (handle-of (sdk base [] [["maxBuffer" 100]]) slot)]
               (t/is-eq (:code (refused #(handle/bytes h))) "binary_too_large" "code"))))
      (add "a digest that does not match fails closed"
           (fn [net base]
             (fault! net "corrupt")
             (let [[_ h] (handle-of (sdk base) slot)]
               (if (has "digest")
                 (t/is-eq (:code (refused #(handle/bytes h))) "binary_digest_mismatch" "code")
                 (do (handle/bytes h) (t/is-eq (get-in (handle/info h) ["digest" "verified"]) false "unverified"))))))
      (add "a SHA-512 Content-Digest is verified"
           (fn [net base]
             (fault! net "sha512")
             (let [[_ h] (handle-of (sdk base) slot)]
               (handle/bytes h)
               (t/is-eq (get (handle/info h) "digest") {"algorithm" "sha-512" "verified" (has "digest")} "digest"))))
      (add "requireDigest refuses a file with no digest"
           (fn [net base]
             (fault! net "nodigest")
             (let [[_ h] (handle-of (sdk base [["requireDigest" true]]) slot)]
               (t/is-eq (:code (refused #(handle/bytes h))) "binary_digest_required" "code"))))
      (add "read false refuses before any request"
           (fn [net base]
             (let [[_ h] (handle-of (sdk base [["read" false]]) slot)]
               (t/is-eq (:code (refused #(handle/bytes h))) "binary_denied" "code")
               (when (has "fs")
                 (let [dir (tmpdir) f (str dir "/kept.bin")]
                   (spit f "mine")
                   (t/is-eq (:code (refused #(handle/save h f))) "binary_denied" "save code")))
               (t/is-eq (count (arrivals net)) 0 "nothing arrived"))))
      (add "progress reports the count, and once at the end"
           (fn [_ base]
             (let [seen (atom []) [_ h] (handle-of (sdk base) slot)]
               (handle/bytes h nil {"progress" (fn [p] (swap! seen conj p))})
               (t/is-true (seq @seen) "progress was called")
               (t/is-eq (last @seen) {"slot" (:slot slot) "direction" "read" "count" SIZE "total" SIZE
                                      "attempt" 1 "restarted" false} "the last progress"))))]
     (if (has "stream")
       [(add "stream() yields the file a chunk at a time"
             (fn [_ base]
               (let [[_ h] (handle-of (sdk base) slot)
                     reader (handle/stream h)
                     out (java.io.ByteArrayOutputStream.)]
                 (doseq [^bytes c reader] (.write out c 0 (alength c)))
                 (t/is-true (same? (.toByteArray out) file) "the chunks")
                 (t/is-eq (get ((:info (meta reader))) "size") SIZE "info size"))))
        (add "stream() fails on its last read when bytes are missing"
             (fn [_ base]
               (let [[_ h] (handle-of (sdk base [] [["system" (jmap [["fetch" (short-fetch)]])]]) slot)
                     reader (handle/stream h)]
                 (t/is-eq (:code (refused #(dorun reader))) "binary_truncated" "code"))))
        (add "pipe() writes into a function and an OutputStream"
             (fn [_ base]
               (let [[ent h] (handle-of (sdk base) slot)
                     got (java.io.ByteArrayOutputStream.)
                     out (java.io.ByteArrayOutputStream.)]
                 (t/is-true (identical? ent (handle/pipe h (fn [^bytes c] (.write got c 0 (alength c))))) "resolves to the entity")
                 (t/is-true (same? (.toByteArray got) file) "function sink")
                 (handle/pipe h out)
                 (t/is-true (same? (.toByteArray out) file) "stream sink"))))]
       [(add "stream() and pipe() name the stream plugin"
             (fn [_ base]
               (let [[_ h] (handle-of (sdk base) slot)]
                 (doseq [e [(refused #(handle/stream h)) (refused #(handle/pipe h (fn [_] nil)))]]
                   (t/is-eq (:code e) "binary_feature_inactive" "code")
                   (t/is-true (str/includes? (:msg e) "stream plugin") (:msg e))))))])
     (if (has "fs")
       (concat
        [(add "save() writes the file whole, owner-only, and never over one"
              (fn [net base]
                (let [dir (tmpdir) f (str dir "/out.bin") [ent h] (handle-of (sdk base) slot)]
                  (t/is-true (identical? ent (handle/save h f)) "resolves to the entity")
                  (t/is-true (same? (java.nio.file.Files/readAllBytes (.toPath (io/file f))) file) "content")
                  (when-not (str/includes? (str/lower-case (System/getProperty "os.name")) "win")
                    (t/is-eq (java.nio.file.attribute.PosixFilePermissions/toString
                              (java.nio.file.Files/getPosixFilePermissions (.toPath (io/file f)) (make-array java.nio.file.LinkOption 0)))
                             "rw-------" "mode"))
                  (spit f "mine")
                  (reset! (:arrivals net) [])
                  (t/is-eq (:code (refused #(handle/save h f))) "binary_exists" "exists")
                  (t/is-eq (slurp f) "mine" "kept")
                  (t/is-eq (count (arrivals net)) 0 "refused before any request")
                  (handle/save h f {:overwrite true})
                  (t/is-true (same? (java.nio.file.Files/readAllBytes (.toPath (io/file f))) file) "replaced")
                  (t/is-eq (filterv #(str/ends-with? % ".part") (ls dir)) [] "no partial"))))
         (add "save() never writes through a link"
              (fn [net base]
                (let [dir (tmpdir) aim (str dir "/aim.txt") link (str dir "/link.bin")]
                  (spit aim "kept")
                  (when (try (java.nio.file.Files/createSymbolicLink (.toPath (io/file link)) (.toPath (io/file aim))
                                                                     (make-array java.nio.file.attribute.FileAttribute 0))
                             true (catch Exception _ false))
                    (let [[_ h] (handle-of (sdk base) slot)]
                      (t/is-eq (:code (refused #(handle/save h link {:overwrite true}))) "binary_path_refused" "code")
                      (t/is-eq (slurp aim) "kept" "aim kept")
                      (t/is-eq (count (arrivals net)) 0 "refused before any request"))))))
         (add "a failed save leaves no partial file"
              (fn [_ base]
                (let [dir (tmpdir) [_ h] (handle-of (sdk base [] [["system" (jmap [["fetch" (short-fetch)]])]]) slot)]
                  (t/is-eq (:code (refused #(handle/save h (str dir "/x.bin")))) "binary_truncated" "code")
                  (t/is-eq (ls dir) [] "empty"))))
         (add "an undeclared length past maxBytes fails, and leaves no partial file"
              (fn [net base]
                (fault! net "chunked")
                (let [dir (tmpdir) [_ h] (handle-of (sdk base [["maxBytes" 100]]) slot)]
                  (t/is-eq (:code (refused #(handle/save h (str dir "/x.bin")))) "binary_too_large" "code")
                  (t/is-eq (ls dir) [] "empty"))))
         (add "a cancelled save leaves no partial file"
              (fn [net base]
                (fault! net "stall")
                (let [dir (tmpdir) flag (atom false) [_ h] (handle-of (sdk base) slot)
                      e (refused #(handle/save h (str dir "/x.bin") nil
                                               {"signal" (fn [] @flag) "progress" (fn [_] (reset! flag true))}))]
                  (t/is-eq (:code e) "request_aborted" (:msg e))
                  (t/is-eq (ls dir) [] "empty"))))]
        (for [[given expected] [["../../etc/passwd" "passwd"] ["/abs/x.wav" "x.wav"] ["C:\\dir\\y.wav" "y.wav"]
                                ["CON.wav" "_CON.wav"] ["a\u0001b\r\n.wav" "ab.wav"] [".." nil]]]
          (add (str "save-into() makes the name " (pr-str given) " safe")
               (fn [net base]
                 (fault! net nil given)
                 (let [dir (tmpdir) [_ h] (handle-of (sdk base) slot)]
                   (if (nil? expected)
                     (do (t/is-eq (:code (refused #(handle/save-into h dir))) "binary_path_refused" "code")
                         (handle/save-into h dir {:name "mine.bin"})
                         (t/is-eq (ls dir) ["mine.bin"] "named by the caller"))
                     (do (handle/save-into h dir)
                         (t/is-eq (ls dir) [expected] "the safe name")
                         (t/is-true (same? (java.nio.file.Files/readAllBytes (.toPath (io/file dir expected))) file) "content"))))))))
       [(add "save() and save-into() name the fs plugin"
             (fn [_ base]
               (let [[_ h] (handle-of (sdk base) slot)]
                 (doseq [e [(refused #(handle/save h "x")) (refused #(handle/save-into h "."))]]
                   (t/is-eq (:code e) "binary_feature_inactive" "code")
                   (t/is-true (str/includes? (:msg e) "fs plugin") (:msg e))))))]))))

(defn- write-cases [has slot]
  (let [content (latin1 (str "RIFF\u0000\u00ff" (label slot) "\r\n--"))
        add (fn [nm f] [(str (label slot) ": " nm) f])
        body (fn [net i] (:body (nth (arrivals net) i)))]
    (concat
     [(add "put() sends bytes and resolves to the entity"
           (fn [net base]
             (let [[ent h] (handle-of (sdk base) slot)]
               (t/is-true (identical? ent (handle/put h (binary/bytes content))) "resolves to the entity")
               (t/is-true (same? (body net 0) content) "content")
               (t/is-eq (get (handle/info h) "etag") "\"v2\"" "etag"))))
      (add "a string is content, never a path"
           (fn [net base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (handle/put h "/etc/passwd")
               (t/is-eq (String. ^bytes (body net 0) "UTF-8") "/etc/passwd" "content"))))
      (add "put() is conditional"
           (fn [net base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-eq (:status (refused #(handle/put h (binary/bytes content) {:ifMatch "\"other\""}))) 412 "412")
               (handle/put h (binary/bytes content) {:ifMatch ETAG})
               (t/is-eq (get-in (nth (arrivals net) 1) [:headers "if-match"]) ETAG "if-match sent")
               (t/is-eq (:status (refused #(handle/put h (binary/bytes content) {:ifNoneMatch "*"}))) 412 "412"))))
      (add "write false refuses before any request, by handle and by operation"
           (fn [net base]
             (let [[ent h] (handle-of (sdk base [["write" false]]) slot)]
               (t/is-eq (:code (refused #(handle/put h (binary/bytes content)))) "binary_denied" "handle")
               (t/is-eq (:code (refused #((ens (:entity slot) (:op slot)) ent
                                          (jmap (concat (params slot) (select slot) [["$body" (binary/bytes content)]])) nil)))
                        "binary_denied" "operation")
               (t/is-eq (count (arrivals net)) 0 "nothing arrived"))))]
     (when (has "digest")
       [(add "put() sends a digest of the content"
             (fn [net base]
               (let [[_ h] (handle-of (sdk base) slot)]
                 (handle/put h (binary/bytes content) {:digest "sha-256"})
                 (t/is-eq (get-in (first (arrivals net)) [:headers "repr-digest"]) (sha "sha-256" content) "repr-digest"))))])
     (if (has "fs")
       [(add "put() streams a file named in code"
             (fn [net base]
               (let [f (str (tmpdir) "/up.bin") c (sdk base) [_ h] (handle-of c slot) seen (atom [])]
                 (java.nio.file.Files/write (.toPath (io/file f)) content (make-array java.nio.file.OpenOption 0))
                 (handle/put h (client/binary-path c f) nil {"progress" (fn [p] (swap! seen conj p))})
                 (t/is-true (same? (body net 0) content) "content")
                 (t/is-eq (get-in (first (arrivals net)) [:headers "content-length"]) (str (alength content)) "length")
                 (t/is-eq (get (last @seen) "count") (alength content) "progress count"))))
        (add "a failed upload of a file carries neither its bytes nor its path"
             (fn [_ base]
               (let [f (str (tmpdir) "/secret-name.bin") c (sdk base) [_ h] (handle-of c slot)]
                 (java.nio.file.Files/write (.toPath (io/file f)) content (make-array java.nio.file.OpenOption 0))
                 (let [e (refused #(handle/put h (client/binary-path c f) {:ifMatch "\"other\""}))
                       text (str (pr-str (core/err->data e)) (core/err-msg e))]
                   (t/is-false (str/includes? text (label slot)) text)
                   (t/is-false (str/includes? text "secret-name") text)))))]
       [(add "binary-path names the fs plugin"
             (fn [_ base]
               (let [e (refused #(client/binary-path (sdk base) "x"))]
                 (t/is-eq (:code e) "binary_feature_inactive" "code")
                 (t/is-true (str/includes? (:msg e) "fs plugin") (:msg e)))))])
     (if (has "stream")
       [(add "put() streams a source once, and refuses it spent"
             (fn [net base]
               (let [c (sdk base) [_ h] (handle-of c slot)
                     src (client/binary-stream c [(java.util.Arrays/copyOfRange content 0 3)
                                                  (java.util.Arrays/copyOfRange content 3 (alength content))])]
                 (handle/put h src)
                 (t/is-true (same? (body net 0) content) "content")
                 (t/is-eq (:code (refused #(handle/put h src))) "binary_source_spent" "spent"))))]
       [(add "binary-stream names the stream plugin"
             (fn [_ base]
               (let [e (refused #(client/binary-stream (sdk base) [(latin1 "x")]))]
                 (t/is-eq (:code e) "binary_feature_inactive" "code")
                 (t/is-true (str/includes? (:msg e) "stream plugin") (:msg e)))))]))))

(defn- multipart-case [has slot]
  (when (or (has "fs") (has "stream"))
    (let [content (latin1 (str "part\u0000\u00ff" (label slot)))]
      [[(str (label slot) ": a multipart body streams its file part")
        (fn [net base]
          (let [c (sdk base)
                src (if (has "fs")
                      (let [f (str (tmpdir) "/part.bin")]
                        (java.nio.file.Files/write (.toPath (io/file f)) content (make-array java.nio.file.OpenOption 0))
                        (client/binary-path c f {:type "application/octet-stream"}))
                      (client/binary-stream c [content] {:name "part.bin"}))
                ent ((ens (:entity slot) "make") c nil)]
            ((ens (:entity slot) (:op slot)) ent (jmap (concat (params slot) (select slot) [[(:field slot) src]])) nil)
            (let [text (String. ^bytes (:body (first (arrivals net))) "ISO-8859-1")]
              (t/is-true (str/includes? text "filename=\"part.bin\"") text)
              (t/is-true (str/includes? text (String. content "ISO-8859-1")) "content"))))]])))

;; ---- the listener -------------------------------------------------------------

(defn- send! [^HttpExchange ex status headers ^bytes body]
  (doseq [[k v] headers] (.add (.getResponseHeaders ex) k v))
  (.sendResponseHeaders ex status (if (nil? body) 0 (if (zero? (alength body)) -1 (alength body))))
  (when (and body (pos? (alength body))) (with-open [out (.getResponseBody ex)] (.write out body))))

(defn- answer-get [found net ^HttpExchange ex url]
  (let [fault @(:fault net)
        nm @(:name net)
        body (file-of url)
        media (or (some #(when (= url (:url %)) (:media %)) (:read found)) "application/octet-stream")
        disposition (if (re-matches #"[\x20-\x7e]*" nm)
                      (str "attachment; filename=\"" (str/replace nm #"[\"\\]" #(str "\\" %)) "\"")
                      (str "attachment; filename*=UTF-8''" (str/replace (java.net.URLEncoder/encode ^String nm "UTF-8") "+" "%20")))
        base (cond-> [["content-type" (if (= "wrongtype" fault) "text/html" media)]
                      ["etag" ETAG] ["accept-ranges" "bytes"] ["content-disposition" disposition]]
               (= "sha512" fault) (conj ["content-digest" (sha "sha-512" body)])
               (= "corrupt" fault) (conj ["repr-digest" (sha "sha-256" (latin1 "x"))])
               (not (#{"sha512" "corrupt" "nodigest"} fault)) (conj ["repr-digest" (sha "sha-256" body)]))
        rng (re-matches #"bytes=(\d*)-(\d*)" (or (.getFirst (.getRequestHeaders ex) "range") ""))]
    (cond
      (and rng (not= "norange" fault))
      (let [[_ a b] rng
            [s e] (if (= "" a) [(- SIZE (Long/parseLong b)) (dec SIZE)] [(Long/parseLong a) (min (Long/parseLong b) (dec SIZE))])
            [s e] (if (= "badrange" fault) [(inc s) (inc e)] [s e])
            part (java.util.Arrays/copyOfRange body (int s) (int (min SIZE (inc e))))]
        (send! ex 206 (conj base ["content-range" (str "bytes " s "-" e "/" SIZE)]) part))

      (= "gzip" fault)
      (let [bo (java.io.ByteArrayOutputStream.)]
        (with-open [z (java.util.zip.GZIPOutputStream. bo)] (.write z body))
        (send! ex 200 (conj base ["content-encoding" "gzip"]) (.toByteArray bo)))

      (= "chunked" fault)
      (do (doseq [[k v] base] (.add (.getResponseHeaders ex) k v))
          (.sendResponseHeaders ex 200 0)
          (with-open [out (.getResponseBody ex)]
            (.write out body 0 1000) (.flush out) (.write out body 1000 (- SIZE 1000))))

      (= "stall" fault)
      (do (doseq [[k v] base] (.add (.getResponseHeaders ex) k v))
          (.sendResponseHeaders ex 200 SIZE)
          (let [out (.getResponseBody ex)]
            (.write out body 0 1000) (.flush out)
            (Thread/sleep 30000)
            (.close ex)))

      :else (send! ex 200 base body))))

(defn- listen [found net]
  (let [server (HttpServer/create (InetSocketAddress. "127.0.0.1" 0) 0)]
    (.setExecutor server (java.util.concurrent.Executors/newCachedThreadPool))
    (.createContext server "/"
                    (reify HttpHandler
                      (handle [_ ex]
                        (let [^HttpExchange ex ex
                              sent (.readAllBytes (.getRequestBody ex))
                              headers (into {} (for [[k hv] (.getRequestHeaders ex)] [(str/lower-case k) (first hv)]))
                              url (first (str/split (.getPath (.getRequestURI ex)) #"\?"))]
                          (swap! (:arrivals net) conj {:method (.getRequestMethod ex) :url url :headers headers :body sent})
                          (try
                            (if (= "GET" (.getRequestMethod ex))
                              (answer-get found net ex url)
                              (if (or (and (get headers "if-match") (not= ETAG (get headers "if-match")))
                                      (= "*" (get headers "if-none-match")))
                                (send! ex 412 [["content-type" "application/json"]] (latin1 "{\"error\":\"precondition\"}"))
                                (send! ex 200 [["content-type" "application/json"] ["etag" "\"v2\""]] (latin1 "{\"id\":\"p1\"}"))))
                            (catch java.io.IOException _ nil))))))
    (.start server)
    server))

(defn run [rec]
  (let [found (slots)
        probe (client/make-sdk (jmap [["base" "http://127.0.0.1:1"]
                                     ["feature" (jmap [["binary" (jmap [["active" true]])]])]]))
        plugins (set (keys (:plugins @(core/client-track probe :_binary))))
        has (fn [p] (contains? plugins p))
        cases (concat (mapcat #(read-cases has %) (:read found))
                      (mapcat #(write-cases has %) (:write found))
                      (mapcat #(multipart-case has %) (:multipart found)))
        net {:fault (atom nil) :name (atom "take.bin") :arrivals (atom [])}
        server (listen found net)
        base (str "http://127.0.0.1:" (.getPort (.getAddress ^HttpServer server)))
        ran (atom 0)
        failed (atom 0)]
    (t/run-check rec "binary: this SDK has a binary slot to drive"
                 #(t/is-true (seq cases) "no binary slot was found"))
    (try
      (doseq [[nm f] cases]
        (reset! (:fault net) nil)
        (reset! (:name net) "take.bin")
        (reset! (:arrivals net) [])
        (swap! ran inc)
        (t/run-check (fn [n ok? msg] (when-not ok? (swap! failed inc)) (rec n ok? msg))
                     (str "binary: " nm) #(f net base)))
      (finally (.stop ^HttpServer server 0)))
    (println (str "binary: ran " @ran " case(s), " @failed " failed"))))
