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

;; A directory removed when the block that made it ends, whatever happens.
(def ^:private dirs (atom []))

(defn- tmpdir []
  (let [d (str (java.nio.file.Files/createTempDirectory "binary-test-" (make-array java.nio.file.attribute.FileAttribute 0)))]
    (swap! dirs conj d)
    d))

(defn- rm-tree [d]
  (let [f (io/file d)]
    (when (.exists f) (doseq [x (reverse (file-seq f))] (.delete ^java.io.File x)))))

(defn- clean-dirs! [] (doseq [d @dirs] (rm-tree d)) (reset! dirs []))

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
                                      "attempt" 1 "restarted" false} "the last progress"))))
      (add "a progress callback that throws is ignored"
           (fn [_ base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (doseq [fail [(fn [_] (throw (RuntimeException. "the callback broke")))
                             (fn [_] (throw (AssertionError. "the callback broke")))
                             (fn [_] (throw (ex-info "the callback broke" {})))]]
                 (t/is-true (same? (handle/bytes h nil {"progress" fail}) file) "the bytes")
                 (when (has "fs")
                   (let [dir (tmpdir) f (str dir "/out.bin")]
                     (handle/save h f nil {"progress" fail})
                     (t/is-true (same? (java.nio.file.Files/readAllBytes (.toPath (io/file f))) file) "the file")
                     (t/is-eq (ls dir) ["out.bin"] "no partial")))))))]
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
         (add "a destination name of 255 bytes is saved, and leaves no partial"
              (fn [_ base]
                (let [[_ h] (handle-of (sdk base) slot)
                      ;; A platform that cannot hold the name itself (a shorter
                      ;; limit, or names encoded as ASCII) cannot hold the case.
                      held (fn [nm] (let [probe (tmpdir)]
                                      (try (spit (str probe "/" nm) "") (= [nm] (ls probe))
                                           (catch Throwable _ false))))]
                  (doseq [nm [(str (apply str (repeat 251 "a")) ".bin") (apply str (repeat 85 "\u20ac"))]
                          :when (held nm)]
                    (let [dir (tmpdir) f (str dir "/" nm)]
                      (t/is-eq (alength (.getBytes ^String nm "UTF-8")) 255 "a 255-byte name")
                      (handle/save h f)
                      (t/is-true (same? (java.nio.file.Files/readAllBytes (.toPath (io/file f))) file) "the file")
                      (t/is-eq (ls dir) [nm] "no partial"))))))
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
     (if (has "fs")
       [(add "a file is sent again from its reopen"
             (fn [_ base]
               (let [f (str (tmpdir) "/again.bin")
                     seen (atom nil)
                     fetch (fn [_url fd]
                             (.readAllBytes ^java.io.InputStream (vs/getprop fd "body"))
                             (let [reopen (vs/getprop fd "reopen")]
                               (reset! seen (when (fn? reopen) (.readAllBytes ^java.io.InputStream (reopen)))))
                             [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm "content-type" "application/json")
                                     "json" (fn [] (vs/jm "id" "p1"))) nil])
                     c (sdk base [] [["system" (jmap [["fetch" fetch]])]])
                     [_ h] (handle-of c slot)]
                 (java.nio.file.Files/write (.toPath (io/file f)) content (make-array java.nio.file.OpenOption 0))
                 (handle/put h (client/binary-path c f))
                 (t/is-true (same? @seen content) "reopen gives the file"))))]
       [])
     (if (has "stream")
       [(add "a stream reaches the transport as a write, with no reopen"
             (fn [_ base]
               (let [seen (atom nil)
                     fetch (fn [_url fd]
                             (reset! seen [(vs/getprop fd "transfer") (vs/getprop fd "reopen")])
                             (.readAllBytes ^java.io.InputStream (vs/getprop fd "body"))
                             [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm "content-type" "application/json")
                                     "json" (fn [] (vs/jm "id" "p1"))) nil])
                     c (sdk base [] [["system" (jmap [["fetch" fetch]])]])
                     [_ h] (handle-of c slot)]
                 (handle/put h (client/binary-stream c [content]))
                 (let [[transfer reopen] @seen]
                   (t/is-eq (vs/getprop transfer "direction") "write" "direction")
                   (t/is-eq (vs/getprop transfer "slot") (:slot slot) "slot")
                   (t/is-nil reopen "no reopen")))))
        (add "a source that breaks mid-send fails the put, naming its class"
             (fn [_ base]
               (let [c (sdk base [["idle" 5000] ["connect" 5000]])
                     [_ h] (handle-of c slot)
                     broken (map (fn [i] (if (= 1 i) (throw (RuntimeException. "the source broke mid-send")) (byte-array 65536)))
                                 (range 2))
                     e (refused #(handle/put h (client/binary-stream c broken)))]
                 (t/is-eq (:code e) "binary_source_refused" (:msg e))
                 (t/is-true (str/includes? (str (:msg e)) "(RuntimeException)") (:msg e))
                 (t/is-false (str/includes? (str (:msg e)) "the source broke mid-send") (:msg e)))))
        (add "a stream moves past maxBuffer"
             (fn [net base]
               (let [c (sdk base [] [["maxBuffer" 1024]])
                     [_ h] (handle-of c slot)]
                 (handle/put h (client/binary-stream c (repeatedly 64 #(byte-array 512 (byte 7)))))
                 (t/is-eq (alength ^bytes (body net 0)) 32768 "every byte arrives"))))
        (add "put() streams a source once, and refuses it spent"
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

(declare run-store)

(declare run-cases run-block hardening-cases transport-cases run-resume)

;; An SDK built with every feature need not declare a binary slot: the suite
;; says so and runs nothing, and the binary lane, which requires the counted
;; line, still fails.
(defn run [rec]
  (let [found (slots)]
    (if (and (empty? (:read found)) (empty? (:write found)) (empty? (:multipart found)))
      (do (println "binary: skipped, this SDK declares no binary slot") :skipped)
      (run-cases rec found))))

(defn- run-cases [rec found]
  (let [probe (client/make-sdk (jmap [["base" "http://127.0.0.1:1"]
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
      (finally (.stop ^HttpServer server 0) (clean-dirs!)))
    (println (str "binary: ran " @ran " case(s), " @failed " failed"))
    (run-store rec has found)
    (run-block rec "hardening" "this SDK has a slot to harden" (hardening-cases has found))
    (run-block rec "transport" "this SDK has a slot to send over the wire" (transport-cases has found))
    (run-resume rec has found)))


;; ---- the store meets the feature, offline ----------------------------------------
;;
;; The binary feature against the test feature's byte store: each slot that
;; answers bytes is seeded, and each write to such a slot is read back. No
;; listener.

(defn- seed-of ^bytes [slot]
  (let [b (byte-array 1000)]
    (dotimes [i 1000] (aset-byte b i (unchecked-byte (bit-and (+ (* i 13) (count (:slot slot))) 255))))
    b))

(defn- offline
  ([slot] (offline slot nil nil true))
  ([slot client digest] (offline slot client digest true))
  ([slot client digest typed]
   (let [ids (jmap (params slot))
         content (cond-> (vs/jm "data" (seed-of slot)) typed (doto (.put "type" (:media slot))) digest (doto (.put "digest" digest)))
         c (or client
               (client/test-sdk (vs/jm "entity" (vs/jm (:entity slot) (vs/jm "p1" ids))
                                       "binary" (vs/jm (:entity slot) (vs/jm "p1" (vs/jm (if (= "" (:slot slot)) "$body" (:slot slot)) content))))
                                (vs/jm "feature" (vs/jm "binary" (vs/jm "active" true)))))
         [ent h] (handle-of c slot)]
     [c ent h])))

(defn- store-cases [has found]
  (let [reads (:read found)
        readable (fn [s] (some #(when (and (= (:entity %) (:entity s)) (= (:slot %) (:slot s))) %) reads))]
    (concat
     (for [slot reads
           [nm f] (concat
                   [["bytes() reads the seed"
                     (fn [] (let [[_ _ h] (offline slot)]
                              (t/is-true (same? (handle/bytes h) (seed-of slot)) "the seed")
                              (let [info (handle/info h)]
                                (t/is-eq (get info "size") 1000 "size")
                                (t/is-eq (count (get info "etag")) 34 "etag")
                                (t/is-eq (get-in info ["digest" "verified"]) (has "digest") "verified"))))]
                    ["bytes() reads a range"
                     (fn [] (let [[_ _ h] (offline slot)]
                              (t/is-true (same? (handle/bytes h {:range {:start 10 :length 5}}) (slice (seed-of slot) 10 5)) "range")
                              (t/is-eq (get (handle/info h) "range") {"start" 10 "end" 14 "total" 1000} "info range")
                              (t/is-true (same? (handle/bytes h {:range {:last 4}}) (slice (seed-of slot) 996 4)) "last")))]
                    ["bytes() is conditional"
                     (fn [] (let [[_ _ h] (offline slot)]
                              (handle/bytes h)
                              (let [etag (get (handle/info h) "etag")]
                                (t/is-true (same? (handle/bytes h {:ifMatch etag}) (seed-of slot)) "if-match")
                                (t/is-eq (:status (refused #(handle/bytes h {:ifMatch "\"other\""}))) 412 "412"))))]
                    ["a seed with no type is answered as the declared type"
                     (fn [] (let [[_ _ h] (offline slot nil nil false)]
                              (t/is-true (same? (handle/bytes h) (seed-of slot)) "the seed")
                              (t/is-eq (get (handle/info h) "type") (:media slot) "the declared type")))]
                    ["a seeded digest that does not match"
                     (fn [] (let [wrong (sha "sha-256" (latin1 "not the content"))
                                  [_ _ h] (offline slot nil wrong)]
                              (if (has "digest")
                                (t/is-eq (:code (refused #(handle/bytes h))) "binary_digest_mismatch" "mismatch")
                                (do (t/is-true (same? (handle/bytes h) (seed-of slot)) "the seed")
                                    (t/is-eq (get-in (handle/info h) ["digest" "verified"]) false "unverified")))))]]
                   (when (has "stream")
                     [["stream() and pipe() read the seed"
                       (fn [] (let [[_ _ h] (offline slot)
                                    out (java.io.ByteArrayOutputStream.)]
                                (doseq [^bytes chunk (handle/stream h)] (.write out chunk))
                                (t/is-true (same? (.toByteArray out) (seed-of slot)) "stream")
                                (.reset out)
                                (handle/pipe h (fn [^bytes chunk] (.write out chunk)))
                                (t/is-true (same? (.toByteArray out) (seed-of slot)) "pipe")))]])
                   (when (has "fs")
                     [["save() writes the seed"
                       (fn [] (let [[_ ent h] (offline slot)
                                    f (str (tmpdir) "/seed.bin")]
                                (t/is-true (identical? ent (handle/save h f)) "resolves to the entity")
                                (t/is-true (same? (java.nio.file.Files/readAllBytes (.toPath (io/file f))) (seed-of slot)) "the file")))]]))]
       [(str (label slot) ": " nm) f])
     (for [slot (:write found)
           :let [read (readable slot)]
           :when read
           [nm f] (concat
                   [["put() is conditional, and read back"
                     (fn [] (let [[_ _ h] (offline read)
                                  content (latin1 (str "put " (:slot slot) "\u0000\u00ff"))]
                              (handle/bytes h)
                              (let [etag (get (handle/info h) "etag")]
                                (t/is-eq (:status (refused #(handle/put h (binary/bytes content) {:ifMatch "\"other\""}))) 412 "if-match")
                                (t/is-eq (:status (refused #(handle/put h (binary/bytes content) {:ifNoneMatch "*"}))) 412 "if-none-match")
                                (handle/put h (binary/bytes content {:type (:media read)}) {:ifMatch etag})
                                (t/is-true (same? (handle/bytes h) content) "read back")
                                (t/is-false (= etag (get (handle/info h) "etag")) "a new etag"))))]]
                   (when (has "digest")
                     [["put() with a digest is accepted"
                       (fn [] (let [[_ _ h] (offline read)
                                    content (latin1 (str "digest " (:slot slot)))]
                                (handle/put h (binary/bytes content {:type (:media read)}) {:digest "sha-256"})
                                (t/is-true (same? (handle/bytes h) content) "read back")))]])
                   (when (has "stream")
                     [["put() of a stream is read back whole"
                       (fn [] (let [[c _ h] (offline read)]
                                (handle/put h (client/binary-stream c [(latin1 "two ") (latin1 "chunks")] {:type (:media read)}))
                                (t/is-eq (String. ^bytes (handle/bytes h) "ISO-8859-1") "two chunks" "read back")))]]))]
       [(str (label slot) ": " nm) f]))))

(defn- run-store [rec has found]
  (let [cases (store-cases has found)
        ran (atom 0)
        failed (atom 0)
        counted (fn [n ok? msg] (when-not ok? (swap! failed inc)) (rec n ok? msg))]
    (t/run-check rec "binary: store: this SDK has a slot to seed" #(t/is-true (seq (:read found)) "no slot answers bytes"))
    (doseq [[nm f] cases]
      (swap! ran inc)
      (t/run-check counted (str "binary: store: " nm) f))
    (t/run-check counted "binary: store: a slot's info lives on its entity, and the feature keeps nothing per transfer"
                 (fn []
                   (when-let [slot (first (:read found))]
                     (let [[c ent h] (offline slot)
                           f (core/client-track c :_binary)
                           before (set (keys @f))]
                       (handle/bytes h)
                       (let [[_ ent2 h2] (offline slot c nil)]
                         (handle/bytes h2)
                         (System/gc)
                         (t/is-eq (get (handle/info h) "size") 1000 "info")
                         (t/is-eq (get (handle/info h2) "size") 1000 "info of another entity")
                         (t/is-eq (set (keys @f)) before "the feature keeps nothing")
                         (t/is-some (core/oget (:_entctx ent) :binary-info) "on the entity")
                         (t/is-some (core/oget (:_entctx ent2) :binary-info) "on the other entity"))))))
    (println (str "binary: store ran " @ran " case(s), " @failed " failed"))))


;; ---- hardening and transport -------------------------------------------------
;;
;; What the two security reviews found, at the streamed tier, each case a
;; rule a server, the caller's own code or the local filesystem must not
;; break. Every case scripts system.fetch unless it says otherwise.

(def ^:private HFILE (.getBytes (str "FILE-" (apply str (repeat 995 "x"))) "UTF-8"))

(def ^:private listeners (atom []))

(defn- htmp [] (tmpdir))

(defn- run-block [rec block guard cases]
  (let [ran (atom 0) failed (atom 0)]
    (t/run-check rec (str "binary: " block ": " guard) #(t/is-true (seq cases) "no binary slot was found"))
    (try
      (doseq [[nm f] cases]
        (swap! ran inc)
        (t/run-check (fn [n ok? msg] (when-not ok? (swap! failed inc)) (rec n ok? msg))
                     (str "binary: " block ": " nm) f))
      (finally
        (clean-dirs!)
        (doseq [^java.io.Closeable l @listeners] (try (.close l) (catch Throwable _ nil)))
        (reset! listeners [])))
    (println (str "binary: " block " ran " @ran " case(s), " @failed " failed"))))

;; A system.fetch that answers each request from a script, and counts them.
;; A system.fetch that answers from a script and reads no body.
(defn- quiet [reply]
  (let [calls (atom [])]
    [(fn [url fetchdef] [(reply url fetchdef (count (swap! calls conj {:url url :def fetchdef}))) nil]) calls]))

(defn- scripted [reply]
  (let [calls (atom [])]
    [(fn [url fetchdef]
       (let [body (vs/getprop fetchdef "body")
             size (cond (nil? body) 0
                        (bytes? body) (alength ^bytes body)
                        (string? body) (count body)
                        (instance? java.io.InputStream body) (alength (.readAllBytes ^java.io.InputStream body))
                        :else 0)
             n (count (swap! calls conj {:url url :def fetchdef :size size}))]
         [(reply url fetchdef n) nil]))
     calls]))

(defn- answer
  ([status headers] (answer status headers nil nil))
  ([status headers body] (answer status headers body nil))
  ([status headers body extra]
   (let [m (vs/jm "status" status "statusText" "X" "headers" (jmap headers) "json" (fn [] nil))]
     (cond (nil? body) nil
           (string? body) (.put ^java.util.Map m "stream" [(.getBytes ^String body "UTF-8")])
           (bytes? body) (.put ^java.util.Map m "stream" [body])
           :else (.put ^java.util.Map m "stream" body))
     (doseq [[k v] extra] (.put ^java.util.Map m k v))
     m)))

(defn- json-answer [status text]
  (vs/jm "status" status "statusText" "X" "headers" (jmap [["content-type" "application/json"]])
         "json" (fn [] (core/json-parse text)) "body" text))

(defn- via
  ([fetch] (via fetch [] []))
  ([fetch opts] (via fetch opts []))
  ([fetch opts sdkopts] (sdk "http://api.test" opts (cons ["system" (jmap [["fetch" fetch]])] sdkopts))))

(defn- ok-json [_ def _]
  (let [b (vs/getprop def "body")] (when (instance? java.io.InputStream b) (.readAllBytes ^java.io.InputStream b)))
  (json-answer 200 "{\"id\":\"p1\"}"))

;; A body that counts its reads and records its close.
(defn- counted [chunks size]
  (let [seen (atom {:pulls 0 :closed false})
        left (atom chunks)]
    [(proxy [java.io.InputStream] []
       (read
         ([] (throw (UnsupportedOperationException.)))
         ([b] (.read ^java.io.InputStream this b 0 (alength ^bytes b)))
         ([b off len]
          (swap! seen update :pulls inc)
          (if (<= @left 0) -1 (do (swap! left dec) (min (int len) (int size))))))
       (close [] (swap! seen assoc :closed true)))
     seen]))

(defn- partials [d] (filterv #(or (str/ends-with? % ".part") (str/ends-with? % ".tmp")) (ls d)))

(defn- write-file [path ^bytes b] (java.nio.file.Files/write (.toPath (io/file path)) b (make-array java.nio.file.OpenOption 0)))

(defn- mkfifo [path]
  (try (zero? (.waitFor (.start (ProcessBuilder. ^java.util.List ["mkfifo" (str path)])))) (catch Throwable _ false)))

(defn- utf8 ^String [^bytes b] (String. b "UTF-8"))

(defn- pct [^String s] (str/replace (java.net.URLEncoder/encode s "UTF-8") "+" "%20"))

;; A token resume and a resume inside one save, against a scripted fetch: a
;; file of RSIZE bytes whose first answer breaks where a case says.
(def ^:private RSIZE 20000)

(def ^:private RFULL (let [b (byte-array RSIZE)] (dotimes [i RSIZE] (aset-byte b i (unchecked-byte (+ (* i 13) 5)))) b))

(defn- linked? [f] (try (f) true (catch Throwable _ false)))

(defn- resume-hardening [has found]
  (let [r (first (:read found))
        h (fn ([c] (second (handle-of c r))))
        headers (fn [base over] (vec (remove (comp nil? second) (merge base over))))
        cut (fn cut
              ([n] (cut n {}))
              ([n over] (answer 200 (headers {"content-type" (:media r) "etag" "\"k1\"" "content-length" (str RSIZE)} over)
                                (lazy-seq (cons (slice RFULL 0 n) (lazy-seq (throw (java.io.IOException. "cut"))))))))
        rest* (fn rest* ([from] (rest* from {} nil))
                ([from over] (rest* from over nil))
                ([from over body]
                 (let [body (or body (slice RFULL from (- RSIZE from)))]
                   (answer 206 (headers {"content-type" (:media r) "etag" "\"k1\"" "content-length" (str (alength ^bytes body))
                                         "content-range" (str "bytes " from "-" (dec RSIZE) "/" RSIZE)} over)
                           body))))
        read-bytes (fn [p] (java.nio.file.Files/readAllBytes (.toPath (io/file p))))
        exists? (fn [p] (.exists (io/file p)))
        ;; A partial kept part-way, with its token.
        kept (fn []
               (let [d (htmp) f (str d "/g.bin")
                     [fetch _] (scripted (fn [_ _ _] (cut 5000)))
                     hh (h (via fetch [["attempts" 1]]))
                     e (refused #(handle/save hh f {:keepPartial true}))
                     token (handle/token hh)
                     part (str d "/" (get token "part"))]
                 {:err e :dir d :file f :token token :part part :bytes #(read-bytes part)}))
        range-of (fn [call] (vs/getprop (vs/getprop (:def call) "headers") "range"))]
    (vec
     (concat
      (when (and r (has "fs") (has "resume"))
        [["H24: a token resume takes a 206 only as its continuation; the partial is left as it was"
          (fn []
            (let [k (kept)
                  before ((:bytes k))]
              (t/is-eq (:code (:err k)) "binary_truncated" "first")
              (doseq [[nm reply] [["no etag" #(rest* 5000 {"etag" nil})]
                                  ["a weak etag" #(rest* 5000 {"etag" "W/\"k1\""})]
                                  ["another etag" #(rest* 5000 {"etag" "\"k2\""})]
                                  ["another first byte" #(rest* 4000)]
                                  ["another total" #(rest* 5000 {"content-range" "bytes 5000-19999/30000"})]
                                  ["no total" #(rest* 5000 {"content-range" "bytes 5000-19999/*"})]]]
                (let [[f _] (scripted (fn [_ _ _] (reply)))]
                  (t/is-eq (:code (refused #(handle/save (h (via f)) (:file k) {:resume (:token k)}))) "binary_resume_invalid" nm)
                  (t/is-true (same? ((:bytes k)) before) nm)
                  (t/is-false (exists? (:file k)) nm)))
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (headers {"content-type" (:media r) "etag" "\"k2\"" "content-length" (str RSIZE)} {}) RFULL)))]
                (t/is-eq (:code (refused #(handle/save (h (via f [["restart" false]])) (:file k) {:resume (:token k)}))) "binary_changed" "changed")
                (t/is-true (same? ((:bytes k)) before) "changed: the partial"))
              (let [elsewhere (assoc (:token k) "match" (assoc (get (:token k) "match") "other" "p2"))
                    [f calls] (scripted (fn [_ _ _] (rest* 5000)))]
                (t/is-eq (:code (refused #(handle/save (h (via f)) (:file k) {:resume elsewhere}))) "binary_resume_invalid" "another record")
                (t/is-eq (count @calls) 0 "a request"))
              (let [[f _] (scripted (fn [_ _ _] (rest* 5000 {"content-digest" (sha "sha-256" (slice RFULL 5000 (- RSIZE 5000)))})))
                    hh (h (via f))]
                (handle/save hh (:file k) {:resume (:token k)})
                (t/is-true (same? (read-bytes (:file k)) RFULL) "the file")
                (t/is-false (true? (get-in (handle/info hh) ["digest" "verified"])) "a digest of the part verified the file")
                (t/is-eq (partials (:dir k)) [] "partials"))))]
         ["H24: a continuation that sends more than it declared, or starts elsewhere, is final"
          (fn []
            (let [k (kept)
                  [f calls] (scripted (fn [_ _ _] (rest* 5000 {} (byte-array (concat (seq (slice RFULL 5000 (- RSIZE 5000))) (repeat 100 (byte 0)))))))]
              (t/is-eq (:code (refused #(handle/save (h (via f)) (:file k) {:resume (:token k)}))) "binary_truncated" "more")
              (t/is-eq (count @calls) 1 "requests")
              (t/is-false (exists? (:file k)) "the destination"))
            (let [d (htmp)
                  [f calls] (scripted (fn [_ _ n] (if (= 1 n) (cut 5000) (rest* 6000))))]
              (t/is-eq (:code (refused #(handle/save (h (via f)) (str d "/g.bin")))) "binary_truncated" "elsewhere")
              (t/is-eq (count @calls) 2 "requests")
              (t/is-eq (ls d) [] "files")))]
         ["H40: a continuation is checked as the first answer is: its media type and its coding"
          (fn []
            (doseq [[nm over] [["another media type" {"content-type" "text/html"}] ["a coded answer" {"content-encoding" "gzip"}]]]
              (let [d (htmp) f (str d "/g.bin")
                    [fetch calls] (scripted (fn [_ _ n] (if (= 1 n) (cut 5000) (rest* 5000 over))))
                    e (refused #(handle/save (h (via fetch)) f {:keepPartial true}))]
                (t/is-eq (:code e) "binary_type_unexpected" nm)
                (t/is-eq (count @calls) 2 nm)
                (t/is-false (exists? f) nm)
                (t/is-true (same? (read-bytes (str d "/" (get (:resume e) "part"))) (slice RFULL 0 5000)) (str nm ": the continuation was written")))
              (let [d (htmp)
                    [fetch _] (scripted (fn [_ _ n] (if (= 1 n) (cut 5000) (rest* 5000 over))))]
                (t/is-eq (:code (refused #(handle/save (h (via fetch)) (str d "/g.bin")))) "binary_type_unexpected" nm)
                (t/is-eq (ls d) [] nm))
              (let [k (kept)
                    before ((:bytes k))
                    [fetch _] (scripted (fn [_ _ _] (rest* 5000 over)))]
                (t/is-eq (:code (refused #(handle/save (h (via fetch)) (:file k) {:resume (:token k)}))) "binary_type_unexpected" nm)
                (t/is-true (same? ((:bytes k)) before) nm)
                (t/is-false (exists? (:file k)) nm))))]
         ["H25: a kept partial that is a link, has another name, or other content is refused"
          (fn []
            (let [k (kept)
                  before ((:bytes k))
                  victim (str (htmp) "/victim.bin")
                  path #(.toPath (io/file %))
                  resume (fn resume ([] (resume (:file k) (:token k)))
                           ([file token]
                            (let [[f calls] (scripted (fn [_ _ _] (rest* 5000)))
                                  e (refused #(handle/save (h (via f)) file {:resume token}))]
                              (t/is-eq (count @calls) 0 "a request")
                              (:code e))))]
              (t/is-true (string? (get (:token k) "sha256")) "the token binds no content")
              (write-file victim before)
              (java.nio.file.Files/move (path (:part k)) (path (str (:part k) ".away")) (make-array java.nio.file.CopyOption 0))
              (if (linked? #(java.nio.file.Files/createSymbolicLink (path (:part k)) (path victim) (make-array java.nio.file.attribute.FileAttribute 0)))
                (do (t/is-eq (resume) "binary_resume_invalid" "a link")
                    (t/is-true (same? (read-bytes victim) before) "the victim")
                    (java.nio.file.Files/delete (path (:part k))))
                (println "binary: H25 makes no symbolic link on this platform"))
              (java.nio.file.Files/move (path (str (:part k) ".away")) (path (:part k)) (make-array java.nio.file.CopyOption 0))
              (if (linked? #(java.nio.file.Files/createLink (path (str victim ".hard")) (path (:part k))))
                (do (t/is-eq (resume) "binary_resume_invalid" "a second link")
                    (java.nio.file.Files/delete (path (str victim ".hard"))))
                (println "binary: H25 makes no hard link on this platform"))
              (let [other (aclone ^bytes before)]
                (aset-byte other 100 (unchecked-byte (bit-xor (aget other 100) 0xff)))
                (write-file (:part k) other)
                (t/is-eq (resume) "binary_resume_invalid" "other content")
                (t/is-true (same? ((:bytes k)) other) "other content: the partial")
                (write-file (:part k) before))
              (t/is-eq (resume (str (:dir k) "/z.bin") (:token k)) "binary_resume_invalid" "another destination")
              (t/is-eq (resume (str (:dir k) "/g") (:token k)) "binary_resume_invalid" "a destination it prefixes")
              (t/is-eq (resume (:file k) (dissoc (:token k) "sha256")) "binary_resume_invalid" "no hash")
              (t/is-true (same? ((:bytes k)) before) "the partial")
              (t/is-false (exists? (:file k)) "the destination")))]
         ["H25: a partial swapped for a link while it is written is never moved into place"
          (fn []
            (let [k (kept)
                  victim (str (htmp) "/victim.bin")
                  path #(.toPath (io/file %))
                  swapped (atom false)
                  linkable (linked? #(let [p (path (str victim ".probe"))]
                                       (java.nio.file.Files/createSymbolicLink p (path victim) (make-array java.nio.file.attribute.FileAttribute 0))
                                       (java.nio.file.Files/delete p)))]
              (write-file victim (.getBytes "VICTIM"))
              (if-not linkable
                (println "binary: H25 makes no symbolic link on this platform")
                (let [[f _] (scripted (fn [_ _ _] (rest* 5000)))
                      e (refused #(handle/save (h (via f)) (:file k) {:resume (:token k)}
                                               {"progress" (fn [_]
                                                             (when (compare-and-set! swapped false true)
                                                               (java.nio.file.Files/move (path (:part k)) (path (str (:part k) ".away")) (make-array java.nio.file.CopyOption 0))
                                                               (java.nio.file.Files/createSymbolicLink (path (:part k)) (path victim) (make-array java.nio.file.attribute.FileAttribute 0))))}))]
                  (t/is-true @swapped "no progress was reported")
                  (t/is-eq (:code e) "binary_resume_invalid" (:msg e))
                  (t/is-eq (slurp victim) "VICTIM" "the victim")
                  (t/is-false (exists? (:file k)) "the destination was written")))))]
         ["H26: a failed save's token is on its error, and a later save of the slot keeps it"
          (fn []
            (let [d (htmp)
                  [f _] (scripted (fn [_ def n] (cond (= 1 n) (cut 7000)
                                                      (some? (range-of {:def def})) (rest* 7000)
                                                      :else (answer 200 (headers {"content-type" (:media r) "etag" "\"k1\"" "content-length" (str RSIZE)} {}) RFULL))))
                  hh (h (via f [["attempts" 1]]))
                  e (refused #(handle/save hh (str d "/a.bin") {:keepPartial true}))]
              (t/is-eq (get (:resume e) "offset") 7000 "offset")
              (t/is-false (str/includes? (pr-str e) d) "the error names a path")
              (t/is-deep (handle/token hh) (:resume e) "token")
              (handle/save hh (str d "/b.bin"))
              (t/is-deep (handle/token hh) (:resume e) "token after another save")
              (handle/save hh (str d "/a.bin") {:resume (:resume e)})
              (t/is-true (same? (read-bytes (str d "/a.bin")) RFULL) "the file")
              (t/is-nil (handle/token hh) "token")
              (t/is-eq (ls d) ["a.bin" "b.bin"] "files")))]])
      (when (and r (has "fs") (has "resume") (has "digest"))
        [["H41: a digest on a resumed download is verified, or it does not count"
          (fn []
            (let [part (fn [alg] (sha alg (slice RFULL 5000 (- RSIZE 5000))))
                  wrong (sha "sha-256" (.getBytes "another file"))
                  resumed (fn resumed ([over] (resumed over []))
                            ([over opts]
                             (let [k (kept)
                                   before ((:bytes k))
                                   [f _] (scripted (fn [_ _ _] (rest* 5000 over)))
                                   hh (h (via f opts))
                                   e (try (handle/save hh (:file k) {:resume (:token k)}) nil
                                          (catch Throwable e (or (core/ex->sdk e) (throw e))))]
                               {:k k :h hh :err e :before before})))]
              (let [x (resumed {"content-digest" wrong})]
                (t/is-eq (:code (:err x)) "binary_digest_mismatch" "a wrong digest of the part passed")
                (t/is-false (exists? (:file (:k x))) "destination"))
              (let [x (resumed {"content-digest" (part "sha-256")} [["requireDigest" true]])]
                (t/is-eq (:code (:err x)) "binary_digest_required" "a digest of the part stood for the file")
                (t/is-false (exists? (:file (:k x))) "destination")
                (t/is-true (same? ((:bytes (:k x))) (:before x)) "the partial"))
              (let [x (resumed {"content-digest" (part "sha-256")})]
                (t/is-nil (:err x) "error")
                (t/is-false (true? (get-in (handle/info (:h x)) ["digest" "verified"])) "a digest of the part verified the file"))
              (doseq [alg ["sha-256" "sha-512"]]
                (let [x (resumed {"repr-digest" (sha alg RFULL)} [["requireDigest" true]])]
                  (t/is-nil (:err x) alg)
                  (t/is-true (same? (read-bytes (:file (:k x))) RFULL) alg)
                  (t/is-eq (get (handle/info (:h x)) "digest") {"algorithm" alg "verified" true} alg)))
              (let [x (resumed {"repr-digest" wrong})]
                (t/is-eq (:code (:err x)) "binary_digest_mismatch" "whole")
                (t/is-false (exists? (:file (:k x))) "destination"))
              (let [d (htmp)
                    [f _] (scripted (fn [_ _ n] (if (= 1 n) (cut 5000) (rest* 5000 {"content-digest" wrong}))))]
                (t/is-eq (:code (refused #(handle/save (h (via f)) (str d "/g.bin")))) "binary_digest_mismatch" "a continuation's wrong digest passed")
                (t/is-eq (ls d) [] "files")
                (let [[g _] (scripted (fn [_ _ n] (if (= 1 n) (cut 5000 {"repr-digest" (sha "sha-256" RFULL)})
                                                     (rest* 5000 {"content-digest" (part "sha-256")}))))
                      hh (h (via g))]
                  (handle/save hh (str d "/g.bin"))
                  (t/is-true (same? (read-bytes (str d "/g.bin")) RFULL) "the file")
                  (t/is-eq (get-in (handle/info hh) ["digest" "verified"]) true "verified")))))]])))))

(defn- hardening-cases [has found]
  (let [r (first (:read found))
        w (or (some (fn [x] (when (some #(and (= (:entity %) (:entity x)) (= (:slot %) (:slot x))) (:read found)) x)) (:write found))
              (first (:write found)))
        m (first (:multipart found))
        typed (fn [& extra] (cons ["content-type" (:media r)] extra))
        h (fn ([c] (second (handle-of c r))) ([c slot] (second (handle-of c slot))))
        names (fn [table]
                (doseq [[header want] table]
                  (let [d (htmp)
                        [f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-disposition" header]) HFILE)))]
                    (if (nil? want)
                      (t/is-eq (:code (refused #(handle/save-into (h (via f)) d))) "binary_path_refused" header)
                      (do (handle/save-into (h (via f)) d)
                          (t/is-eq (ls d) [want] header))))))]
    (vec
     (concat
      (resume-hardening has found)
      (when r
        [["H1: a 204, a 300 and a redirect past the hop limit are their status errors"
          (fn []
            (doseq [[status body] [[204 nil] [300 "CHOICES"]]]
              (let [[f _] (scripted (fn [_ _ _] (answer status (typed) body)))
                    e (refused #(handle/bytes (h (via f))))]
                (t/is-eq (:code e) "request_status" (str status))
                (t/is-eq (core/err-status e) status "status")))
            (let [[f calls] (scripted (fn [url _ _] (answer 302 (typed ["location" url]) "NOT-THE-FILE")))
                  e (refused #(handle/bytes (h (via f))))]
              (t/is-eq (:code e) "request_status" "loop")
              (t/is-eq (core/err-status e) 302 "status")
              (t/is-eq (count @calls) 6 "calls")))]
         ["H2: a Content-Range other than the range asked, or unparsable, is refused"
          (fn []
            (doseq [[rg header] [[{:last 10} "bytes 0-9/*"] [{:start 0 :length 10} "bytes 0-9/5"] [{:start 5 :length 3} "bytes 7-5/*"]
                                 [{:start 0 :length 10} "bytes 0-9/99999999999999999999"] [{:start 0 :length 10} "bytes +0-9/10"]
                                 [{:start 0 :length 10} "bytes 0x0-9/10"] [{:start 0 :length 10} "Bytes 0-9/10"]
                                 [{:start 0 :length 10} "bytes  0-9/10"]]]
              (let [[f _] (scripted (fn [_ _ _] (answer 206 (typed ["content-range" header] ["content-length" "10"]) (slice HFILE 0 10))))]
                (t/is-eq (:code (refused #(handle/bytes (h (via f)) {:range rg}))) "binary_truncated" header)))
            (let [[f _] (scripted (fn [_ _ _] (answer 206 (typed ["content-range" "bytes 0-9/1000"] ["content-length" "10"]) (slice HFILE 0 10))))]
              (t/is-true (same? (handle/bytes (h (via f)) {:range {:start 0 :length 10}}) (slice HFILE 0 10)) "the range")))]
         ["H3: a Content-Length not all digits is undeclared; one that does not fit is too large"
          (fn []
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-length" "0x10"]) HFILE)))]
              (t/is-true (same? (handle/bytes (h (via f))) HFILE) "0x10 undeclared"))
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-length" "99999999999999999999"]) HFILE)))]
              (t/is-eq (:code (refused #(handle/bytes (h (via f))))) "binary_too_large" "20 digits"))
            (when (has "stream")
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-length" "99999999999999999999"]) HFILE)))]
                (t/is-eq (:code (refused #(dorun (handle/stream (h (via f)))))) "binary_too_large" "20 digits, streamed"))))]
         ["H4: a body that ends before its declared length is binary_truncated, its cause unseen"
          (fn []
            (let [body (lazy-seq (cons (byte-array 5) (lazy-seq (throw (java.io.IOException. "terminated at /local/x")))))
                  [f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-length" "10"]) body)))
                  e (refused #(handle/bytes (h (via f))))]
              (t/is-eq (:code e) "binary_truncated" (:msg e))
              (t/is-true (str/includes? (:msg e) "The transfer stopped after 5 of 10 bytes.") (:msg e))
              (t/is-false (str/includes? (pr-str e) "/local/x") (pr-str e))))]
         ["H5: a numeric option out of range takes its default; a range past 2^53 is invalid"
          (fn []
            (doseq [bad [-1 1.5 9007199254740992]]
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))]
                (t/is-true (same? (handle/bytes (h (via f [["maxBytes" bad] ["idle" bad] ["connect" bad]]))) HFILE) (str bad)))
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))]
                (t/is-true (same? (handle/bytes (h (via f [] [["maxBuffer" bad]]))) HFILE) (str "maxBuffer " bad))))
            (let [[f calls] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))]
              (t/is-eq (:code (refused #(handle/bytes (h (via f)) {:range {:start 9007199254740991 :length 2}}))) "binary_range_invalid" "range")
              (t/is-eq (count @calls) 0 "no request")))]
         ["H6: a digest that does not parse fails closed; of two, the last counts"
          (fn []
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["repr-digest" "sha-256=:not base64!:"]) HFILE)))]
              (t/is-eq (:code (refused #(handle/bytes (h (via f))))) "binary_digest_mismatch" "bad"))
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["repr-digest" (str (sha "sha-256" (.getBytes "x")) ", " (sha "sha-256" HFILE))]) HFILE)))
                  hh (h (via f))]
              (t/is-true (same? (handle/bytes hh) HFILE) "bytes")
              (t/is-eq (get-in (handle/info hh) ["digest" "verified"]) (has "digest") "verified")))]
         ["H7: an error answer to a file point is read to 64 KiB, the rest let go"
          (fn []
            (let [[body seen] (counted 1024 1024)
                  [f _] (scripted (fn [_ _ _] (answer 500 [["content-type" "application/octet-stream"]] body)))
                  e (refused #(handle/bytes (h (via f))))]
              (t/is-eq (core/err-status e) 500 "status")
              (t/is-true (<= (:pulls @seen) 70) (str "pulled " (:pulls @seen)))
              (t/is-true (:closed @seen) "the rest was not let go")))]
         ["H13: the explain record never holds the transfer record"
          (fn []
            (let [canary (str "H13-CANARY-" (apply str (repeat 40 "z")))
                  [f _] (scripted (fn [_ _ _] (answer 200 (typed) canary)))
                  explain (vs/jm)]
              (handle/bytes (h (via f)) nil {"explain" explain})
              (let [shown (vs/getprop explain "fetchdef")]
                (t/is-some shown "no explain record")
                (t/is-false (or (vs/haskey shown "transfer") (vs/haskey shown "reopen")) "the transfer is shown")
                (t/is-false (str/includes? (str (vs/jsonify explain) (pr-str explain)) canary) "the content reached the record"))))]
         ["H16: a refused download releases its body; a stream() is let go by cancel()"
          (fn []
            (let [[body seen] (counted 10 100)
                  [f _] (scripted (fn [_ _ _] (answer 200 [["content-type" "text/html"]] body)))]
              (t/is-eq (:code (refused #(handle/bytes (h (via f))))) "binary_type_unexpected" "type")
              (t/is-true (:closed @seen) "the refused body was not let go")))]
         ["H17: the feature keeps nothing per transfer; a slot's info lives on its entity"
          (fn []
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))
                  c (via f)
                  fa (core/client-track c :_binary)
                  before (set (keys @fa))]
              (dotimes [_ 3] (handle/bytes (h c)))
              (t/is-eq (set (keys @fa)) before "the feature kept something")))]
         ["H20: a supplied fetch is asked not to follow, and its own redirect is refused"
          (fn []
            (let [[f calls] (scripted (fn [_ _ _] (answer 302 (typed ["location" "http://elsewhere.test/f"]) "")))]
              (t/is-eq (:code (refused #(handle/bytes (h (via f))))) "binary_redirect_refused" "302")
              (t/is-eq (vs/getprop (:def (first @calls)) "redirect") "manual" "asked to follow"))
            (doseq [extra [[["redirected" true]] [["url" "http://elsewhere.test/f"]]]]
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed) HFILE extra)))]
                (t/is-eq (:code (refused #(handle/bytes (h (via f))))) "binary_redirect_refused" (pr-str extra)))))]
         ["H22: a progress callback that throws never changes a read"
          (fn []
            (doseq [p [(fn [_] (throw (RuntimeException. "CALLER-CALLBACK"))) (fn [_] (throw (AssertionError. "caller")))]]
              (let [[f calls] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))]
                (t/is-true (same? (handle/bytes (h (via f)) nil {"progress" p}) HFILE) "bytes")
                (t/is-eq (count @calls) 1 "asked again"))))]
         ["H29: a coded answer is never digest-verified; identity listed twice is identity"
          (fn []
            (let [coded (let [o (java.io.ByteArrayOutputStream.)] (with-open [z (java.util.zip.GZIPOutputStream. o)] (.write z HFILE)) (.toByteArray o))
                  digests [["content-digest" (sha "sha-256" coded)] ["repr-digest" (sha "sha-256" coded)]]
                  [f _] (scripted (fn [_ _ _] (answer 200 (apply typed ["content-encoding" "gzip"] digests) HFILE)))
                  hh (h (via f [["identity" false]]))]
              (t/is-true (same? (handle/bytes hh) HFILE) "bytes")
              (t/is-eq (get (handle/info hh) "digest") {"algorithm" "sha-256" "verified" false "reason" "coded"} "info")
              (let [[g _] (scripted (fn [_ _ _] (answer 200 (apply typed ["content-encoding" "gzip"] digests) HFILE)))]
                (t/is-eq (:code (refused #(handle/bytes (h (via g [["identity" false] ["requireDigest" true]]))))) "binary_digest_required" "required")))
            (doseq [listed ["identity, identity" " IDENTITY ,identity"]]
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-encoding" listed] ["repr-digest" (sha "sha-256" HFILE)]) HFILE)))
                    hh (h (via f))]
                (t/is-true (same? (handle/bytes hh) HFILE) listed)
                (t/is-eq (get-in (handle/info hh) ["digest" "verified"]) (has "digest") listed))))]
         ["A11: a slot name is a name, never a key that changes a table; nor is a digest name"
          (fn []
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["repr-digest" (str "__proto__=:AAAA:, constructor=x, " (sha "sha-256" HFILE))]) HFILE)))
                  c (via f)
                  [ent hh] (handle-of c r)]
              (handle/bytes hh)
              (t/is-eq (get-in (handle/info hh) ["digest" "verified"]) (has "digest") "verified")
              (doseq [nm ["toString" "__proto__" "constructor" "nope"]]
                (t/is-eq (:code (refused #(handle/info (assoc hh :slot nm :def nil)))) "binary_slot_unknown" nm))))]
         ["A11: an unread body is released"
          (fn []
            (doseq [[status type] [[304 (:media r)] [200 "text/html"] [500 "text/html"]]]
              (let [[body seen] (counted 3 10)
                    [f _] (scripted (fn [_ _ _] (answer status [["content-type" type]] body)))]
                (refused #(handle/bytes (h (via f))))
                (t/is-true (:closed @seen) (str "the body of a " status " was kept")))))]])
      (when (and r (has "stream"))
        [["H42: a stream() that was never read is let go by cancel()"
          (fn []
            (doseq [times [1 2]]
              (let [[body seen] (counted 10 100)
                    [f _] (scripted (fn [_ _ _] (answer 200 (typed) body)))
                    reader (handle/stream (h (via f)))]
                (dotimes [_ times] ((requiring-resolve 'sdk.feature.binary.plugin.stream.stream/cancel) reader))
                (t/is-true (:closed @seen) (str times ": the response of an unread stream was kept")))))]
         ["H19: a slow reader holds the download back"
          (fn []
            (let [[body seen] (counted 64 1024)
                  [f _] (scripted (fn [_ _ _] (answer 200 (typed) body)))
                  reader (handle/stream (h (via f)))]
              (t/is-eq (count (take 3 reader)) 3 "taken")
              (t/is-true (<= (:pulls @seen) 6) (str "pulled " (:pulls @seen)))))]
         ["A6: a stream() that fails while it is read is the SDK's error, with its prefix"
          (fn []
            (when (has "digest")
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["repr-digest" (sha "sha-256" (.getBytes "other"))]) HFILE)))
                    e (refused #(dorun (handle/stream (h (via f)))))]
                (t/is-eq (:code e) "binary_digest_mismatch" (:msg e))
                (t/is-true (re-find #"^\w+SDK: \w+: The file does not match" (:msg e)) (:msg e)))))]
         ["A6: a stream() is recorded as handed over, with no byte count"
          (fn []
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-length" (str (alength HFILE))]) HFILE)))
                  c (client/make-sdk (jmap [["base" "http://api.test"] ["system" (jmap [["fetch" f]])]
                                            ["feature" (jmap [["binary" (jmap [["active" true]])] ["metrics" (jmap [["active" true]])]
                                                              ["audit" (jmap [["active" true]])]])]]))
                  hh (h c)
                  track (fn [k] (or (core/client-track c k) (core/client-track c (keyword k))))
                  last-rec (fn [] (let [^java.util.List recs (vs/getprop (track "_audit") "records")] (.get recs (dec (.size recs)))))]
              (t/is-eq (reduce + (map alength (handle/stream hh))) (alength HFILE) "streamed")
              (t/is-nil (vs/getprop (vs/getprop (track "_metrics") "total") "bytes") "a streamed transfer counted bytes")
              (t/is-eq (vs/getprop (last-rec) "streamed") true "streamed mark")
              (t/is-false (vs/haskey (last-rec) "bytes") "bytes on a stream")
              (handle/bytes hh)
              (t/is-eq (vs/getprop (vs/getprop (vs/getprop (track "_metrics") "total") "bytes") "read") (alength HFILE) "read bytes")
              (t/is-eq (vs/getprop (last-rec) "bytes") (alength HFILE) "audit bytes")))]])
      (when (and r (has "fs"))
        [["H1: a 304 to a conditional save leaves the file and creates nothing"
          (fn []
            (let [d (htmp) file (str d "/keep.wav")]
              (write-file file (.getBytes "PRECIOUS-LOCAL-COPY"))
              (let [[f _] (scripted (fn [_ _ _] (answer 304 (typed ["etag" "\"v1\""]))))
                    e (refused #(handle/save (h (via f)) file {:overwrite true :ifNoneMatch "\"v1\""}))]
                (t/is-eq (:code e) "request_status" "code")
                (t/is-eq (core/err-status e) 304 "status")
                (t/is-eq (slurp file) "PRECIOUS-LOCAL-COPY" "the file")
                (t/is-eq (partials d) [] "partials"))))]
         ["H8 H9: a missing directory and a long name are refused before any request, naming no path"
          (fn []
            (let [d (htmp)]
              (write-file (str d "/keep.txt") (.getBytes "x"))
              (doseq [[file secret] [[(str d "/no-such-sub/x.wav") "no-such-sub"] [(str d "/" (apply str (repeat 300 "n")) ".wav") "nnnnnnnnnn"]
                                     [(str d "/keep.txt/x.wav") "keep.txt"]]]
                (let [[f calls] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))
                      explain (vs/jm)
                      e (refused #(handle/save (h (via f)) file nil {"explain" explain}))
                      text (str (:msg e) (pr-str e) (vs/jsonify explain))]
                  (t/is-eq (:code e) "binary_path_refused" (:msg e))
                  (t/is-eq (count @calls) 0 "a request was made")
                  (t/is-false (or (str/includes? text d) (str/includes? text secret)) text)))))]
         ["H9: a special file is never a destination, nor a source"
          (fn []
            (let [d (htmp) fifo (str d "/pipe")]
              (if (mkfifo fifo)
                (let [[f calls] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))]
                  (t/is-eq (:code (refused #(handle/save (h (via f)) fifo {:overwrite true}))) "binary_path_refused" "fifo")
                  (t/is-eq (count @calls) 0 "no request")
                  (t/is-eq (:code (refused #(client/binary-path (via f) fifo))) "binary_source_refused" "fifo source"))
                (println "binary: H9 has no FIFO on this platform"))
              (when (.exists (io/file "/dev/zero"))
                (t/is-eq (:code (refused #(client/binary-path (sdk "http://api.test") "/dev/zero"))) "binary_source_refused" "/dev/zero"))))]
         ["H10: a server name of 250 bytes saves whole; of 300, cut at a character"
          (fn []
            (doseq [nm [(str (apply str (repeat 246 "a")) ".wav") (str (apply str (repeat 150 "\u00e9")) ".wav")]
                    :when (or (.canEncode (.newEncoder (java.nio.charset.Charset/forName (System/getProperty "sun.jnu.encoding" "UTF-8"))) ^String nm)
                              (do (println "binary: H10 names no multi-byte file here: the JVM's file names are" (System/getProperty "sun.jnu.encoding")) false))]
              (let [d (htmp)
                    [f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-disposition" (str "attachment; filename*=UTF-8''" (pct nm))]) HFILE)))]
                (handle/save-into (h (via f)) d)
                (let [[saved :as all] (ls d)]
                  (t/is-eq (count all) 1 "one file")
                  (t/is-true (<= (alength (.getBytes ^String saved "UTF-8")) 255) saved)
                  (t/is-true (or (= saved nm) (str/starts-with? nm (str/replace saved #"\.wav$" ""))) saved)))))]
         ["H11: dotfiles, controls and bidi controls never reach a saved name"
          (fn []
            (names [["attachment; filename=\".bashrc\"" "bashrc"]
                    [(str "attachment; filename*=UTF-8''" (pct "invoice\u202etxt.exe")) "invoicetxt.exe"]
                    [(str "attachment; filename*=UTF-8''" (pct "a\u0085b\u2028c.wav")) "abc.wav"]
                    ["attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav" "plain.wav"]
                    ["attachment; filename*=UTF-8''%E3%80%80" nil]]))]
         ["A11: format characters never reach a saved name; the header is read parameter by parameter"
          (fn []
            (names [["attachment; filename*=UTF-8''invoice%D8%9Ctxt.exe" "invoicetxt.exe"]
                    ["attachment; filename*=UTF-8''pay%E2%80%8Bpal.exe" "paypal.exe"]
                    ["attachment; filename*=UTF-8''%EF%BB%BFreport.pdf" "report.pdf"]
                    ["attachment; filename*=UTF-8''%E2%80%8B" nil]
                    ["attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"" "safe.txt; filename=UTF-8''evil.exe"]
                    ["attachment; xfilename=\"chosen.exe\"" nil]
                    ["attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav" "a.wav"]]))]
         ["H12: a progress callback that throws is ignored; a body that breaks leaves no partial"
          (fn []
            (let [d (htmp)
                  [f _] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))]
              (handle/save (h (via f)) (str d "/p.wav") nil {"progress" (fn [_] (throw (RuntimeException. "caller")))})
              (t/is-eq (ls d) ["p.wav"] "saved"))
            (let [d (htmp)
                  body (lazy-seq (cons (slice HFILE 0 100) (lazy-seq (throw (java.io.IOException. "cut")))))
                  [f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-length" (str (alength HFILE))]) body)))]
              (refused #(handle/save (h (via f)) (str d "/p.wav")))
              (t/is-eq (ls d) [] "a partial was left")))]
         ["H12: the partial is owner-only from its creation"
          (fn []
            (let [d (htmp) seen (atom [])
                  [f _] (scripted (fn [_ _ _] (answer 200 (typed) [HFILE HFILE])))]
              (handle/save (h (via f)) (str d "/o.wav") nil
                           {"progress" (fn [_] (doseq [n (partials d)]
                                                 (swap! seen conj (java.nio.file.attribute.PosixFilePermissions/toString
                                                                   (java.nio.file.Files/getPosixFilePermissions (.toPath (io/file d n)) (make-array java.nio.file.LinkOption 0))))))})
              (t/is-true (seq @seen) "no partial was seen")
              (t/is-true (every? #(= "rw-------" %) @seen) (pr-str @seen))))]
         ["H22: a progress callback that throws never changes a save, nor makes it ask again"
          (fn []
            (let [d (htmp) file (str d "/g.bin") seen (atom [])
                  [f calls] (scripted (fn [_ _ _] (answer 200 (typed ["etag" "\"k1\""]) [HFILE HFILE])))
                  hh (h (via f))]
              (handle/save hh file nil {"progress" (fn [_] (swap! seen conj (get (handle/info hh) "status")) (throw (RuntimeException. "caller")))})
              (t/is-eq (count @calls) 1 "asked again")
              (t/is-eq (last @seen) 200 "the final report came before the record")
              (t/is-eq (ls d) ["g.bin"] "files")))]
         ["H27: a name the server gives never replaces a file, whatever overwrite says"
          (fn []
            (let [d (htmp)]
              (write-file (str d "/keep-me.cfg") (.getBytes "LOCAL"))
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-disposition" "attachment; filename=\"keep-me.cfg\""]) HFILE)))
                    e (refused #(handle/save-into (h (via f)) d {:overwrite true :name "mine.bin"}))]
                (t/is-eq (:code e) "binary_exists" (:msg e))
                (t/is-true (and (str/includes? (:msg e) "keep-me.cfg") (str/includes? (:msg e) "server")) (:msg e))
                (t/is-false (str/includes? (:msg e) d) (:msg e))
                (t/is-eq (slurp (str d "/keep-me.cfg")) "LOCAL" "kept"))
              (write-file (str d "/mine.bin") (.getBytes "OLD"))
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))]
                (handle/save-into (h (via f)) d {:overwrite true :name "mine.bin"})
                (t/is-true (same? (java.nio.file.Files/readAllBytes (.toPath (io/file d "mine.bin"))) HFILE) "replaced"))))]
         ["H14: a cancel from another thread interrupts a stalled save, and leaves nothing"
          (fn []
            (let [d (htmp)
                  server (HttpServer/create (InetSocketAddress. "127.0.0.1" 0) 0)
                  flag (atom false)]
              (.createContext server "/" (reify HttpHandler
                                           (handle [_ ex]
                                             (.add (.getResponseHeaders ^HttpExchange ex) "content-type" (str (:media r)))
                                             (.sendResponseHeaders ^HttpExchange ex 200 70000)
                                             (let [o (.getResponseBody ^HttpExchange ex)]
                                               (.write o (byte-array 1000)) (.flush o)
                                               (try (Thread/sleep 30000) (catch InterruptedException _ nil))
                                               (try (.close o) (catch Throwable _ nil))))))
              (.start server)
              (try
                (let [began (System/currentTimeMillis)
                      e (refused #(handle/save (h (sdk (str "http://127.0.0.1:" (.getPort (.getAddress server))))) (str d "/s.wav") nil
                                               {"signal" (fn [] @flag)
                                                "progress" (fn [_] (future (Thread/sleep 50) (reset! flag true)))}))]
                  (t/is-eq (:code e) "request_aborted" (:msg e))
                  (t/is-true (< (- (System/currentTimeMillis) began) 10000) "not interrupted")
                  (t/is-eq (ls d) [] "files"))
                (finally (.stop server 0)))))]])
      (when w
        [["H22 B10: a progress callback that throws never changes a put; info() has the bytes sent"
          (fn []
            (let [[f _] (scripted ok-json)
                  c (via f)
                  hh (h c w)]
              (handle/put hh (byte-array 300) nil {"progress" (fn [_] (throw (RuntimeException. "caller")))})
              (t/is-eq (get (handle/info hh) "size") 300 "size")
              (when (has "stream")
                (handle/put hh (client/binary-stream c [(byte-array 400)] {:size 400}) nil {"progress" (fn [_] (throw (RuntimeException. "caller")))})
                (t/is-eq (get (handle/info hh) "size") 400 "stream size"))))]])
      (when (and w (has "fs"))
        [["H8: a path source removed after it was made fails naming no path"
          (fn []
            (let [d (htmp) src (str d "/secret-source-name.wav")
                  [f _] (scripted ok-json)
                  c (via f)]
              (write-file src HFILE)
              (let [source (client/binary-path c src)]
                (.delete (io/file src))
                (let [e (refused #(handle/put (h c w) source))
                      text (str (:msg e) (pr-str e))]
                  (t/is-eq (:code e) "binary_source_refused" (:msg e))
                  (t/is-false (or (str/includes? text d) (str/includes? text "secret-source-name")) text)))))]
         ["H37: a path source replaced by a FIFO or another file is refused, without blocking"
          (fn []
            (let [d (htmp) src (str d "/src.bin")
                  [f _] (scripted ok-json)
                  c (via f)]
              (write-file src HFILE)
              (let [same (client/binary-path c src)]
                (write-file (str src ".new") (byte-array (alength HFILE) (byte 1)))
                (.renameTo (io/file (str src ".new")) (io/file src))
                (t/is-eq (:code (refused #(handle/put (h c w) same))) "binary_source_refused" "another file"))
              (let [fifo (client/binary-path c src)]
                (.delete (io/file src))
                (if (mkfifo src)
                  (let [began (System/currentTimeMillis)]
                    (t/is-eq (:code (refused #(handle/put (h c w) fifo))) "binary_source_refused" "fifo")
                    (t/is-true (< (- (System/currentTimeMillis) began) 5000) "the open blocked"))
                  (println "binary: H37 has no FIFO on this platform")))))]])
      (when (and w (has "stream"))
        [["a stream source declaring more bytes than it yields, or fewer, is refused"
          (fn []
            (doseq [size [10 3]]
              (let [[f _] (scripted ok-json) c (via f)]
                (t/is-eq (:code (refused #(handle/put (h c w) (client/binary-stream c [(byte-array 5)] {:size size})))) "binary_source_refused" (str size)))))]
         ["H15: an upload answered early releases its stream source"
          (fn []
            (let [closed (atom false)
                  in (proxy [java.io.InputStream] []
                       (read ([] 0) ([b] (alength ^bytes b)) ([b off len] len))
                       (close [] (reset! closed true)))
                  [f _] (quiet (fn [_ _ _] (json-answer 413 "{}")))
                  c (via f)]
              (refused #(handle/put (h c w) (client/binary-stream c in)))
              (t/is-true @closed "the caller's stream was not let go")))]
         ["H19: a slow transport holds the upload back"
          (fn []
            (let [made (atom 0)
                  [f _] (quiet (fn [_ def _]
                                    (let [b (vs/getprop def "body")]
                                      (when (instance? java.io.InputStream b) (.read ^java.io.InputStream b (byte-array 2048))))
                                    (json-answer 413 "{}")))
                  c (via f)]
              (refused #(handle/put (h c w) (client/binary-stream c (repeatedly (fn [] (swap! made inc) (byte-array 1024))))))
              (t/is-true (<= @made 5) (str "made " @made))))]])
      (when m
        [["H21: a multipart create answered 302 is refused; a 303 is followed"
          (fn []
            (let [send (fn [f] (let [c (via f) ent ((ens (:entity m) "make") c nil)]
                                 ((ens (:entity m) (:op m)) ent (jmap (concat (params m) (select m) [[(:field m) (binary/bytes HFILE)]])) nil)))]
              (doseq [status [302 301]]
                (let [[f _] (scripted (fn [_ def _] (ok-json nil def nil)
                                        (if (= "POST" (vs/getprop def "method")) (answer status [["location" "/elsewhere"]] "")
                                            (json-answer 200 "{\"id\":\"p1\"}"))))]
                  (t/is-eq (:code (refused #(send f))) "binary_redirect_refused" (str status))))
              (let [[f calls] (scripted (fn [_ def _] (ok-json nil def nil)
                                          (if (= "POST" (vs/getprop def "method")) (answer 303 [["location" "/done"]] "")
                                              (json-answer 200 "{\"id\":\"p1\"}"))))]
                (send f)
                (t/is-eq (mapv #(vs/getprop (:def %) "method") @calls) ["POST" "GET"] "methods"))))]])))))

;; What the wire may do to a transfer: a server that closes early, a slow
;; reader, a suffix range, a redirect to a request that carries a file.
(def ^:private BIG 1048576)
(def ^:private CUT 200000)

(def ^:private early-asked (atom []))

(defn- raw-listener
  "Answers /early with a mebibyte declared and the first part of it, then
  closes; /flood with its whole body at once; /resumable as /early, and a
  range of it with the rest, recording each Range asked."
  [media]
  (let [ss (java.net.ServerSocket. 0 50 (java.net.InetAddress/getByName "127.0.0.1"))
        whole (let [b (byte-array BIG)] (dotimes [i BIG] (aset-byte b i (unchecked-byte (+ (* i 13) 5)))) b)]
    (future
      (loop []
        (when-let [s (try (.accept ss) (catch Throwable _ nil))]
          (future
            (try
              (let [in (java.io.BufferedReader. (java.io.InputStreamReader. (.getInputStream s) "ISO-8859-1"))
                    line (.readLine in)
                    asked (loop [asked ""]
                            (let [l (.readLine in)]
                              (if (and l (not= "" l))
                                (recur (if-let [[_ v] (re-matches #"(?i)range:\s*(.*)" l)] (str/trim v) asked))
                                asked)))
                    from (some->> (re-matches #"bytes=(\d+)-\d*" asked) second Long/parseLong)
                    resumable (str/includes? (str line) "/resumable")
                    early (or resumable (str/includes? (str line) "/early"))
                    o (.getOutputStream s)]
                (when resumable (swap! early-asked conj (if from (str from) "")))
                (if (and resumable from)
                  (do (.write o (.getBytes (str "HTTP/1.1 206 Partial Content\r\ncontent-type: " media "\r\ncontent-length: " (- BIG from)
                                                "\r\ncontent-range: bytes " from "-" (dec BIG) "/" BIG
                                                "\r\netag: \"t1\"\r\nconnection: close\r\n\r\n") "ISO-8859-1"))
                      (.write o whole (int from) (int (- BIG from))))
                  (do (.write o (.getBytes (str "HTTP/1.1 200 OK\r\ncontent-type: " media "\r\ncontent-length: " (if early BIG CUT)
                                                "\r\netag: \"t1\"\r\nconnection: close\r\n\r\n") "ISO-8859-1"))
                      (.write o whole 0 CUT)))
                (.flush o))
              (catch Throwable _ nil)
              (finally (try (.close s) (catch Throwable _ nil)))))
          (recur))))
    (swap! listeners conj ss)
    ss))

;; Whether the SDK carries a feature, read off its own config.
(defn- feature-on? [nm] (some? (vs/getprop (vs/getprop (config/make-config) "feature") nm)))

(defn- transport-cases [has found]
  (let [r (first (:read found))
        w (first (:write found))
        m (first (:multipart found))
        typed (fn [& extra] (cons ["content-type" (:media r)] extra))
        h (fn [c] (second (handle-of c r)))
        listener (delay (raw-listener (or (:media r) "application/octet-stream")))
        base (fn [] (str "http://127.0.0.1:" (.getLocalPort ^java.net.ServerSocket @listener)))
        redirected (fn [send type]
                     (doseq [status [307 308]]
                       (let [[f calls] (scripted (fn [url _ _] (if (str/ends-with? url "/moved") (json-answer 200 "{\"id\":\"p1\"}")
                                                                    (answer status [["location" "/moved"]] ""))))
                             source (fn [c] (if (has "fs")
                                              (let [p (str (htmp) "/up.bin")] (write-file p HFILE) (client/binary-path c p {:type type}))
                                              (binary/bytes HFILE {:type type})))]
                         (send (via f) source)
                         (let [[a b] @calls]
                           (t/is-eq (:url b) "http://api.test/moved" (str status))
                           (t/is-true (and (= (:size a) (:size b)) (<= (alength HFILE) (:size b))) (str status " sizes " (:size a) " " (:size b)))))
                       (doseq [location ["https://elsewhere.test/moved" nil]]
                         (let [[f calls] (scripted (fn [_ _ _] (answer status (if location [["location" location]] []) "")))]
                           (t/is-eq (:code (refused #(send (via f) (fn [_] (binary/bytes HFILE {:type type}))))) "binary_redirect_refused"
                                    (str status " " location))
                           (t/is-eq (count @calls) 1 "calls")))))]
    (try
      (vec
       (concat
        (when (and r (has "stream"))
          [["H23: a body closed early under a slow reader fails the call, not the process"
            (fn []
              (let [took (atom 0)
                    e (refused #(handle/pipe (h (sdk (str (base) "/early"))) (fn [^bytes c] (swap! took + (alength c)) (Thread/sleep 15))))]
                (t/is-eq (:code e) "binary_truncated" (:msg e))
                (t/is-true (< @took BIG) (str "took " @took))))]
           ;; The reader holds off far longer than the limit while the bytes
           ;; are all there; the limit is only waited on for the network.
           ["H30: the idle limit times the network, not a reader that waits"
            (fn []
              (let [slow (fn [reader] (reduce + (map-indexed (fn [i ^bytes c] (when (< i 3) (Thread/sleep 300)) (alength c)) reader)))]
                (t/is-eq (slow (handle/stream (h (sdk (str (base) "/flood") [["idle" 200]])))) CUT "stream")
                (let [n (atom 0) i (atom 0)]
                  (handle/pipe (h (sdk (str (base) "/flood") [["idle" 200]]))
                               (fn [^bytes c] (swap! n + (alength c)) (when (< (swap! i inc) 4) (Thread/sleep 300))))
                  (t/is-eq @n CUT "pipe"))
                (let [unread (handle/stream (h (sdk (str (base) "/flood") [["idle" 200]])))]
                  (Thread/sleep 500)
                  (t/is-eq (reduce + (map alength unread)) CUT "unread"))))]])
        (when (and r (has "fs"))
          [["H23: a body closed early fails a save and leaves nothing behind"
            (fn []
              (let [d (htmp)
                    e (refused #(handle/save (h (sdk (str (base) "/early"))) (str d "/early.bin")))]
                (t/is-eq (:code e) "binary_truncated" (:msg e))
                (t/is-eq (ls d) [] "files")))]])
        (when (and r (has "fs") (has "resume"))
          [["H23: a body closed early is asked again from where it stopped, and completes"
            (fn []
              (reset! early-asked [])
              (let [f (str (htmp) "/resumed.bin")
                    whole (let [b (byte-array BIG)] (dotimes [i BIG] (aset-byte b i (unchecked-byte (+ (* i 13) 5)))) b)]
                (handle/save (h (sdk (str (base) "/resumable"))) f)
                (t/is-eq (count @early-asked) 2 (pr-str @early-asked))
                (t/is-eq (first @early-asked) "" "the first request asked a range")
                (t/is-true (< 0 (Long/parseLong (second @early-asked)) (inc CUT)) (pr-str @early-asked))
                (t/is-eq (sha "sha-256" (java.nio.file.Files/readAllBytes (.toPath (io/file f)))) (sha "sha-256" whole) "the file")))]])
        (when (and r (feature-on? "netsim"))
          [["H38: a simulated body fault touches a transfer and nothing else"
            (fn []
              (let [[f _] (scripted (fn [url _ _] (if (str/ends-with? url "/ping") (json-answer 200 "{\"x\":\"whole\"}")
                                                      (answer 200 (typed ["content-length" (str (alength HFILE))]) HFILE))))
                    c (client/make-sdk (jmap [["base" "http://api.test"] ["system" (jmap [["fetch" f]])]
                                              ["feature" (jmap [["binary" (jmap [["active" true]])]
                                                                ["netsim" (jmap [["active" true]
                                                                                 ["body" (jmap [["cut" (jmap [["after" 10]])]
                                                                                                ["corrupt" (jmap [["at" 2]])]])]])]])]]))
                    res (client/direct c (jmap [["path" "/ping"]]))]
                (t/is-eq (vs/getprop res "ok") true "the JSON call")
                (t/is-eq (vs/getprop (vs/getprop res "data") "x") "whole" "the JSON call's data")
                (t/is-eq (:code (refused #(handle/bytes (h c)))) "binary_truncated" "the first read")
                (t/is-true (same? (handle/bytes (h c)) HFILE) "the next read")))]])
        (when r
          [["H28: a suffix range is answered whole, or refused"
            (fn []
              (let [[f _] (scripted (fn [_ _ _] (answer 206 (typed ["content-range" "bytes 998-999/1000"] ["content-length" "2"]) "ab")))]
                (t/is-eq (:code (refused #(handle/bytes (h (via f)) {:range {:last 100}}))) "binary_truncated" "short"))
              (let [part (slice HFILE 0 70)
                    [f _] (scripted (fn [_ _ _] (answer 206 (typed ["content-range" "bytes 0-69/70"] ["content-length" "70"]) part)))]
                (t/is-true (same? (handle/bytes (h (via f)) {:range {:last 100}}) part) "whole")))]
           ["A11: a redirect's body is released, followed or refused"
            (fn []
              (let [released (atom [])
                    body (fn [nm] (proxy [java.io.InputStream] [] (read ([] -1) ([b] -1) ([b o l] -1)) (close [] (swap! released conj nm))))
                    [f _] (scripted (fn [url _ _] (if (str/ends-with? url "/g") (answer 200 (typed) HFILE)
                                                      (answer 302 [["location" "/g"]] (body "hop")))))]
                (t/is-true (same? (handle/bytes (h (via f))) HFILE) "followed")
                (let [[g _] (scripted (fn [_ _ _] (answer 302 [["location" "http://elsewhere.test/f"]] (body "away"))))]
                  (t/is-eq (:code (refused #(handle/bytes (h (via g))))) "binary_redirect_refused" "refused"))
                (t/is-eq (vec (distinct @released)) ["hop" "away"] "released")))]])
        (when m
          [["H34: a multipart create answered 307 or 308 follows by the upload rule, or fails"
            (fn []
              (redirected (fn [c source] (let [ent ((ens (:entity m) "make") c nil)]
                                           ((ens (:entity m) (:op m)) ent (jmap (concat (params m) (select m) [[(:field m) (source c)]])) nil)))
                          "application/octet-stream"))]])
        (when w
          [["H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails"
            (fn []
              (redirected (fn [c source] (let [ent ((ens (:entity w) "make") c nil)]
                                           ((ens (:entity w) (:op w)) ent (jmap (concat (params w) (select w) [["$body" (source c)]])) nil)))
                          "application/octet-stream"))]])))
      (finally nil))))

;; ---- resume ----------------------------------------------------------------
;;
;; A broken save() asked again from where it stopped, against a listener
;; that cuts each answer where a case says, honours a range only under its
;; current validator, and changes the file between requests; then the same
;; loop against the test feature's store and its simulated body faults.

(defn- version ^bytes [v]
  (let [b (byte-array SIZE)]
    (dotimes [i SIZE] (aset-byte b i (unchecked-byte (bit-and (+ (* i 7) (* v 31)) 255))))
    b))

(defn- read-head [^java.io.InputStream in]
  (let [line (fn [] (let [sb (StringBuilder.)]
                      (loop []
                        (let [c (.read in)]
                          (cond (neg? c) (when (pos? (.length sb)) (str sb))
                                (= 10 c) (str/replace (str sb) #"\r$" "")
                                :else (do (.append sb (char c)) (recur)))))))
        first-line (line)]
    (when first-line
      (loop [headers {}]
        (let [l (line)]
          (if (or (nil? l) (= "" l))
            headers
            (let [i (.indexOf ^String l ":")]
              (recur (if (pos? i) (assoc headers (str/lower-case (subs l 0 i)) (str/trim (subs l (inc i)))) headers)))))))))

;; A ServerSocket answering each connection on a thread of its own. A
;; request takes everything its case planned for it (its cut, the version)
;; in one step under one lock when it arrives, before a byte is answered.
(defn- resume-listener [media plan gets]
  (let [ss (java.net.ServerSocket. 0 50 (java.net.InetAddress/getByName "127.0.0.1"))
        lock (Object.)]
    (future
      (loop []
        (when-let [s (try (.accept ss) (catch Throwable _ nil))]
          (future
            (try
              (when-let [req (read-head (.getInputStream ^java.net.Socket s))]
                (let [[status headers body cut]
                      (locking lock
                        (let [n (count (swap! gets conj req))
                              _ (when (and (:retag-after @plan) (< (:retag-after @plan) n)) (swap! plan assoc :version 2))
                              {:keys [cuts weak norange lie] v :version} @plan
                              _ (swap! plan update :cuts #(vec (rest %)))
                              body (version v)
                              tag (str (when weak "W/") "\"r" v "\"")
                              rng (re-matches #"bytes=(\d+)-(\d*)" (str (get req "range")))
                              if-range (get req "if-range")
                              honour (and rng (not norange) (or (nil? if-range) (= if-range tag)))
                              base [["content-type" media] ["etag" tag] ["accept-ranges" "bytes"]
                                    ["repr-digest" (sha "sha-256" body)]]]
                          (if (or honour (and lie rng))
                            (let [a (Long/parseLong (nth rng 1))
                                  b (if (= "" (nth rng 2)) (dec SIZE) (Long/parseLong (nth rng 2)))]
                              [206 (conj base ["content-range" (str "bytes " a "-" b "/" SIZE)])
                               (java.util.Arrays/copyOfRange body (int a) (int (inc b))) (first cuts)])
                            [200 base body (first cuts)])))
                      o (.getOutputStream ^java.net.Socket s)]
                  (.write o (.getBytes (str "HTTP/1.1 " status (if (= 206 status) " Partial Content" " OK") "\r\n"
                                            (apply str (for [[k v] headers] (str k ": " v "\r\n")))
                                            "content-length: " (alength ^bytes body) "\r\nconnection: close\r\n\r\n") "ISO-8859-1"))
                  (if (nil? cut)
                    (.write o ^bytes body)
                    (do (.write o ^bytes body 0 (int (min cut (alength ^bytes body))))
                        (.flush o)
                        (Thread/sleep 20)))
                  (.flush o)))
              (catch Throwable _ nil)
              (finally (try (.close ^java.net.Socket s) (catch Throwable _ nil)))))
          (recur))))
    ss))

(defn- resume-cases [has found plan gets base]
  (let [r (first (:read found))
        h (fn [c] (second (handle-of c r)))
        client (fn ([] (sdk base)) ([opts] (sdk base opts)))
        file-in (fn [d] (str d "/r.bin"))
        read-file (fn [f] (java.nio.file.Files/readAllBytes (.toPath (io/file f))))
        range-of (fn [i] (get (nth @gets i) "range"))]
    (vec
     (concat
      (when (and r (has "fs") (has "resume"))
        (concat
         [["a cut body is asked again from where it stopped, If-Range on its validator"
           (fn []
             (swap! plan assoc :cuts [1000])
             (let [d (htmp) f (file-in d) seen (atom [])]
               (handle/save (h (client)) f nil {"progress" #(swap! seen conj %)})
               (t/is-true (same? (read-file f) (version 1)) "the file")
               (t/is-eq (count @gets) 2 "requests")
               (t/is-eq (range-of 1) (str "bytes=1000-" (dec SIZE)) "range")
               (t/is-eq (get (nth @gets 1) "if-range") "\"r1\"" "if-range")
               (let [p (last @seen)]
                 (t/is-eq (get p "count") SIZE "count")
                 (t/is-eq (get p "attempt") 2 "attempt")
                 (t/is-eq (get p "restarted") false "restarted"))
               (t/is-eq (partials d) [] "partials")))]
          ["three cuts at different offsets still make one whole file"
           (fn []
             (swap! plan assoc :cuts [500 20000 9000])
             (let [f (file-in (htmp))]
               (handle/save (h (client)) f)
               (t/is-true (same? (read-file f) (version 1)) "the file")
               (t/is-eq (count @gets) 4 "requests")
               (t/is-eq (mapv range-of [1 2 3]) ["bytes=500-69999" "bytes=20500-69999" "bytes=29500-69999"] "ranges")))]
          ["a server that ignores the range restarts the file from zero, and says so"
           (fn []
             (swap! plan assoc :cuts [4000] :norange true)
             (let [f (file-in (htmp)) seen (atom [])]
               (handle/save (h (client)) f nil {"progress" #(swap! seen conj %)})
               (t/is-true (same? (read-file f) (version 1)) "the file")
               (t/is-eq (get (last @seen) "restarted") true "restarted")))]
          ["a file that changes between attempts is never joined: it restarts whole"
           (fn []
             (swap! plan assoc :cuts [30000] :retag-after 1)
             (let [f (file-in (htmp))]
               (handle/save (h (client)) f)
               (t/is-true (same? (read-file f) (version 2)) "the file")
               (t/is-eq (get (nth @gets 1) "if-range") "\"r1\"" "if-range")))]
          ["with restart: false a changed file fails binary_changed, and leaves nothing"
           (fn []
             (swap! plan assoc :cuts [30000] :retag-after 1)
             (let [d (htmp)]
               (t/is-eq (:code (refused #(handle/save (h (client [["restart" false]])) (file-in d)))) "binary_changed" "code")
               (t/is-eq (ls d) [] "files")))]
          ["a server that answers a resume with another version is refused"
           (fn []
             (swap! plan assoc :cuts [30000] :retag-after 1 :lie true)
             (let [d (htmp)]
               (t/is-eq (:code (refused #(handle/save (h (client)) (file-in d)))) "binary_truncated" "code")
               (t/is-eq (ls d) [] "files")))]
          ["a weak validator means no resume: one request, and the failure is final"
           (fn []
             (swap! plan assoc :cuts [1000] :weak true)
             (let [d (htmp) hh (h (client))]
               (refused #(handle/save hh (file-in d) {:keepPartial true}))
               (t/is-eq (count @gets) 1 "requests")
               (t/is-eq (ls d) [] "files")
               (t/is-nil (handle/token hh) "token")))]
          ["the attempts option bounds the loop"
           (fn []
             (swap! plan assoc :cuts [100 100 100 100])
             (let [d (htmp)]
               (refused #(handle/save (h (client [["attempts" 3]])) (file-in d)))
               (t/is-eq (count @gets) 3 "requests")
               (t/is-eq (ls d) [] "files")))]]
         (when (has "digest")
           [["the digest is verified over the whole resumed file"
             (fn []
               (swap! plan assoc :cuts [33333])
               (let [hh (h (client))]
                 (handle/save hh (file-in (htmp)))
                 (t/is-eq (get (handle/info hh) "digest") {"algorithm" "sha-256" "verified" true} "digest")))]])
         [["a kept partial resumes in another client from its token"
           (fn []
             (swap! plan assoc :cuts [5000])
             (let [d (htmp) f (file-in d)
                   first-h (h (client [["attempts" 1]]))]
               (refused #(handle/save first-h f {:keepPartial true}))
               (let [token (handle/token first-h)]
                 (t/is-eq (get token "offset") 5000 "offset")
                 (t/is-eq (get token "size") SIZE "size")
                 (t/is-eq (get token "etag") "\"r1\"" "etag")
                 (t/is-false (str/includes? (pr-str token) d) "the token names a path")
                 (t/is-eq (count (partials d)) 1 "one partial")
                 (let [other (h (client))]
                   (doseq [bad [(assoc token "slot" "other") (assoc token "offset" 4000)
                                (assoc token "etag" "W/\"r1\"") (assoc token "part" "../x.part")]]
                     (t/is-eq (:code (refused #(handle/save other f {:resume bad}))) "binary_resume_invalid" (pr-str bad)))
                   (t/is-eq (count @gets) 1 "a refused token made a request")
                   (handle/save other f {:resume token})
                   (t/is-true (same? (read-file f) (version 1)) "the file")
                   (t/is-eq (range-of 1) "bytes=5000-69999" "range")
                   (t/is-eq (get (nth @gets 1) "if-range") "\"r1\"" "if-range")
                   (t/is-eq (partials d) [] "partials")))))]]
         (when (has "stream")
           [["stream() is not resumed: a cut stream fails once"
             (fn []
               (swap! plan assoc :cuts [1000])
               (let [reader (handle/stream (h (client)))]
                 (refused #(dorun reader))
                 (t/is-eq (count @gets) 1 "requests")))]])))
      (when (and r (has "fs") (not (has "resume")))
        [["without the resume plugin a cut save fails once, and a token is refused"
          (fn []
            (swap! plan assoc :cuts [1000])
            (let [d (htmp) hh (h (client))]
              (refused #(handle/save hh (file-in d) {:keepPartial true}))
              (t/is-eq (count @gets) 1 "requests")
              (t/is-eq (ls d) [] "files")
              (let [e (refused #(handle/save hh (file-in d) {:resume {"binary$" "resume"}}))]
                (t/is-eq (:code e) "binary_feature_inactive" "code")
                (t/is-true (str/includes? (:msg e) "resume plugin") (:msg e)))))]])
      ;; The same loop against the store and its simulated faults: no socket.
      (when (and r (has "fs") (has "resume"))
        (let [seed (version 3)
              offline (fn [net]
                        (h (client/test-sdk (vs/jm "entity" (vs/jm (:entity r) (vs/jm "p1" (jmap (params r))))
                                                   "binary" (vs/jm (:entity r) (vs/jm "p1" (vs/jm (if (= "" (:slot r)) "$body" (:slot r))
                                                                                                  (vs/jm "data" seed "type" (:media r)))))
                                                   "net" net)
                                            (vs/jm "feature" (vs/jm "binary" (vs/jm "active" true))))))]
          (concat
           [["offline: a cut in the store's answer is resumed to the whole file"
             (fn []
               (let [hh (offline (vs/jm "body" (vs/jm "cut" (vs/jm "after" 12345 "times" 2))))
                     f (file-in (htmp))]
                 (handle/save hh f)
                 (t/is-true (same? (read-file f) seed) "the file")
                 (when (has "digest") (t/is-eq (get-in (handle/info hh) ["digest" "verified"]) true "verified"))))]]
           (when (has "digest")
             [["offline: a corrupt byte fails the digest, and nothing is kept"
               (fn []
                 (let [hh (offline (vs/jm "body" (vs/jm "corrupt" (vs/jm "at" 777))))
                       d (htmp)]
                   (t/is-eq (:code (refused #(handle/save hh (file-in d) {:keepPartial true}))) "binary_digest_mismatch" "code")
                   (t/is-eq (ls d) [] "files")))]])
           [["offline: a stall shorter than the idle limit is waited through"
             (fn []
               (let [slept (atom [])
                     hh (offline (vs/jm "sleep" (fn [ms] (swap! slept conj ms)) "body" (vs/jm "stall" (vs/jm "after" 100 "ms" 5))))
                     f (file-in (htmp))]
                 (handle/save hh f)
                 (t/is-true (same? (read-file f) seed) "the file")
                 (t/is-eq @slept [5] "slept")))]])))))))

(defn- run-resume [rec has found]
  (let [plan (atom {})
        gets (atom [])
        fresh {:cuts [] :version 1 :weak false :norange false :lie false :retag-after nil}
        ss (resume-listener (or (:media (first (:read found))) "application/octet-stream") plan gets)
        cases (resume-cases has found plan gets (str "http://127.0.0.1:" (.getLocalPort ^java.net.ServerSocket ss)))
        ran (atom 0) failed (atom 0)]
    (t/run-check rec "binary: resume: this SDK has a save() to resume, or says why not"
                 #(t/is-true (or (seq cases) (empty? (:read found)) (not (has "fs"))) "no resume case was built"))
    (try
      (doseq [[nm f] cases]
        (reset! plan fresh)
        (reset! gets [])
        (swap! ran inc)
        (t/run-check (fn [n ok? msg] (when-not ok? (swap! failed inc)) (rec n ok? msg))
                     (str "binary: resume: " nm) f))
      (finally
        (try (.close ss) (catch Throwable _ nil))
        (clean-dirs!)))
    (println (str "binary: resume ran " @ran " case(s), " @failed " failed"))))
