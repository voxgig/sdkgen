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
            [sdk.binary :as binary]
            [sdk.testutil :as t])
  (:import [com.sun.net.httpserver HttpServer HttpHandler HttpExchange]
           [java.net InetSocketAddress]
           [java.util.concurrent CountDownLatch ForkJoinPool]))

;; The handle codec ships only with a model that declares a slot; an SDK whose
;; only file surface is an upload session has none, and its session block
;; still runs, so the handle's functions are found when a case calls them.
(defn- handle-bytes [& args] (apply (requiring-resolve 'sdk.codec.handle/bytes) args))
(defn- handle-info [& args] (apply (requiring-resolve 'sdk.codec.handle/info) args))
(defn- handle-pipe [& args] (apply (requiring-resolve 'sdk.codec.handle/pipe) args))
(defn- handle-put [& args] (apply (requiring-resolve 'sdk.codec.handle/put) args))
(defn- handle-save [& args] (apply (requiring-resolve 'sdk.codec.handle/save) args))
(defn- handle-save-into [& args] (apply (requiring-resolve 'sdk.codec.handle/save-into) args))
(defn- handle-stream [& args] (apply (requiring-resolve 'sdk.codec.handle/stream) args))
(defn- handle-token [& args] (apply (requiring-resolve 'sdk.codec.handle/token) args))

(def ^:private ETAG "\"v1\"")
(def ^:private SIZE 70000)

(defn- latin1 ^bytes [^String s] (.getBytes s "ISO-8859-1"))

(defn- entries [node] (if (vs/ismap node) (sort-by key (into {} node)) []))

(declare session-entity? ens held-by reached?)

(defn- named [list]
  (filterv string? (map #(if (string? %) % (vs/getprop % "name")) (if (vs/islist list) (vec list) []))))

;; The name of each path parameter a point names and each field its selector
;; requires; every call on a point is given these.
(defn- args [point]
  (vec (distinct (concat (named (vs/getprop (vs/getprop point "args") "params"))
                         (named (vs/getprop (vs/getprop point "select") "exist"))))))

;; Whether a point of op moves the bytes of slot action, by the table the
;; generator writes on the entity's namespace; every block reads slots here.
(defn- slot? [ename way opname action]
  (let [table (some-> (try (ens ename "BINARY-SLOTS") (catch Exception _ nil)) deref)]
    (= opname (get (get table (or action "")) way))))

;; An upload session's append is its driver's, not a slot.
(defn- slots []
  (let [all (for [[ename ent] (entries (vs/getprop (config/shared-config) "entity"))
                  :when (not (session-entity? ename))
                  [opname op] (entries (vs/getprop ent "op"))
                  point (let [p (vs/getprop op "points")] (if (vs/islist p) (vec p) []))
                  :let [action (vs/getprop (vs/getprop point "select") "$action")
                        rs (vs/getprop point "response")
                        rb (vs/getprop point "body")
                        parts (mapv str (let [p (vs/getprop point "parts")] (if (vs/islist p) p [])))
                        fields (let [f (vs/getprop rb "fields")] (if (vs/islist f) (vec f) []))
                        file (some #(when (true? (vs/getprop % "binary")) %) fields)]]
              {:entity ename :op opname :slot (or action "") :action action :parts parts :args (args point) :point point
               :url (str "/" (str/join "/" (map #(if (str/starts-with? % "{") "p1" %) parts)))
               :read (and (= "load" opname) (= "raw" (vs/getprop rs "kind")) (true? (vs/getprop rs "binary"))
                          (slot? ename "read" opname action))
               :write (and (#{"update" "patch" "create"} opname) (= "raw" (vs/getprop rb "kind")) (true? (vs/getprop rb "binary"))
                           (slot? ename "write" opname action))
               :multipart (and (#{"create" "update" "patch"} opname) (= "multipart" (vs/getprop rb "kind")) (some? file))
               :field (when file (vs/getprop file "name"))
               :media (vs/getprop rs "media")})]
    {:read (filterv reached? (filter :read all))
     :write (filterv reached?
                     (reduce (fn [acc s] (if (some #(and (= (:entity %) (:entity s)) (= (:slot %) (:slot s))) acc) acc (conj acc s)))
                             [] (filter :write all)))
     :multipart (filterv reached? (filter :multipart all))}))

(defn- jmap [pairs] (let [m (vs/jm)] (doseq [[k v] pairs] (.put ^java.util.Map m k v)) m))

(defn- params [slot] (mapv (fn [n] [n "p1"]) (:args slot)))

(defn- select [slot] (if (nil? (:action slot)) [] [["$action" (:action slot)]]))

(defn- ens [ename sym] (requiring-resolve (symbol (str "sdk.entity." ename) sym)))

;; The listener finds a file by its route, to which a project may add a prefix.
(defn- sdk
  ([base] (sdk base [] []))
  ([base opts] (sdk base opts []))
  ([base opts sdkopts] (sdk base opts sdkopts []))
  ([base opts sdkopts features]
   (client/make-sdk (t/at-path (jmap (concat [["base" base] ["auth" (jmap [["active" false]])]
                                              ["path" (jmap [["prefix" ""] ["suffix" ""]])]] sdkopts
                                             [["feature" (jmap (cons ["binary" (jmap (cons ["active" true] opts))]
                                                                     features))]]))))))

(defn- handle-of
  ([c slot]
   (let [[ent h] (handle-of c slot (jmap (held-by slot)))]
     ((:data-set ent) (jmap (held-by slot)))
     [ent h]))
  ([c slot held]
   (let [ent ((ens (:entity slot) "make") c nil)]
     ((:match-set ent) held)
     [ent (if (= "" (:slot slot)) ((ens (:entity slot) "binary") ent) ((ens (:entity slot) "binary") ent (:slot slot)))])))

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
        (let [k (core/lower (str (vs/getprop item 0)))]
          (when-not (#{"content-length" "host" "connection"} k) (.setHeader b k (str (vs/getprop item 1))))))
      (let [resp (.send (java.net.http.HttpClient/newHttpClient) (.build b) (java.net.http.HttpResponse$BodyHandlers/ofByteArray))
            ^bytes all (.body resp)
            headers (vs/jm)]
        (doseq [[k v] (.map (.headers resp))] (.put ^java.util.Map headers (core/lower k) (str/join "," v)))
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
               (t/is-true (same? (handle-bytes h) file) "the bytes")
               (let [info (handle-info h)]
                 (t/is-eq (get info "size") SIZE "size")
                 (t/is-eq (get info "etag") ETAG "etag")
                 (t/is-eq (get info "name") "take.bin" "name")
                 (t/is-eq (get-in info ["digest" "verified"]) (has "digest") "verified"))
               (t/is-eq (get-in (first (arrivals net)) [:headers "accept-encoding"]) "identity" "identity asked"))))
      (add "bytes() reads a range {:start :length}"
           (fn [net base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-true (same? (handle-bytes h {:range {:start 10 :length 5}}) (slice file 10 5)) "the range")
               (t/is-eq (get-in (first (arrivals net)) [:headers "range"]) "bytes=10-14" "range header")
               (t/is-eq (get (handle-info h) "range") {"start" 10 "end" 14 "total" SIZE} "info range"))))
      (add "bytes() reads a range {:last}"
           (fn [_ base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-true (same? (handle-bytes h {:range {:last 4}}) (slice file (- SIZE 4) 4)) "the last bytes"))))
      (add "a range the server ignores is refused, unless taken whole"
           (fn [net base]
             (fault! net "norange")
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-eq (:code (refused #(handle-bytes h {:range {:start 0 :length 4}}))) "binary_range_ignored" "ignored")
               (t/is-eq (alength ^bytes (handle-bytes h {:range {:start 0 :length 4} :acceptWhole true})) SIZE "whole"))))
      (add "a 206 for another range is refused"
           (fn [net base]
             (fault! net "badrange")
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-eq (:code (refused #(handle-bytes h {:range {:start 0 :length 4}}))) "binary_truncated" "code"))))
      (add "an invalid range is refused before any request"
           (fn [net base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-eq (:code (refused #(handle-bytes h {:range {:start -1 :length 4}}))) "binary_range_invalid" "code")
               (t/is-eq (count (arrivals net)) 0 "nothing arrived"))))
      (add "an undeclared media type is refused"
           (fn [net base]
             (fault! net "wrongtype")
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-eq (:code (refused #(handle-bytes h))) "binary_type_unexpected" "code"))))
      (add "a compressed answer is refused"
           (fn [net base]
             (fault! net "gzip")
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-eq (:code (refused #(handle-bytes h))) "binary_type_unexpected" "code"))))
      (add "fewer bytes than declared is a failed transfer"
           (fn [_ base]
             (let [[_ h] (handle-of (sdk base [] [["system" (jmap [["fetch" (short-fetch)]])]]) slot)]
               (t/is-eq (:code (refused #(handle-bytes h))) "binary_truncated" "code"))))
      (add "past limit.buffer is refused in memory"
           (fn [_ base]
             (let [[_ h] (handle-of (sdk base [] [["limit" (jmap [["buffer" 100]])]]) slot)]
               (t/is-eq (:code (refused #(handle-bytes h))) "binary_too_large" "code"))))
      (add "past limit.buffer with no declared length is refused as it arrives"
           (fn [net base]
             (fault! net "chunked")
             (let [[_ h] (handle-of (sdk base [] [["limit" (jmap [["buffer" 100]])]]) slot)]
               (t/is-eq (:code (refused #(handle-bytes h))) "binary_too_large" "code"))))
      (add "a digest that does not match fails closed"
           (fn [net base]
             (fault! net "corrupt")
             (let [[_ h] (handle-of (sdk base) slot)]
               (if (has "digest")
                 (t/is-eq (:code (refused #(handle-bytes h))) "binary_digest_mismatch" "code")
                 (do (handle-bytes h) (t/is-eq (get-in (handle-info h) ["digest" "verified"]) false "unverified"))))))
      (add "a SHA-512 Content-Digest is verified"
           (fn [net base]
             (fault! net "sha512")
             (let [[_ h] (handle-of (sdk base) slot)]
               (handle-bytes h)
               (t/is-eq (get (handle-info h) "digest") {"algorithm" "sha-512" "verified" (has "digest")} "digest"))))
      (add "digest.required refuses a file with no digest"
           (fn [net base]
             (fault! net "nodigest")
             (let [[_ h] (handle-of (sdk base [["digest" (jmap [["required" true]])]]) slot)
                   e (refused #(handle-bytes h))]
               (t/is-eq (:code e) "binary_digest_required" "code")
               (t/is-true (str/includes? (str (:msg e)) (str "(option " (t/path-of "feature.binary.digest.required") ")"))
                          (:msg e)))))
      (add "read false refuses before any request"
           (fn [net base]
             (let [[_ h] (handle-of (sdk base [["read" false]]) slot)]
               (t/is-eq (:code (refused #(handle-bytes h))) "binary_denied" "code")
               (when (has "fs")
                 (let [dir (tmpdir) f (str dir "/kept.bin")]
                   (spit f "mine")
                   (t/is-eq (:code (refused #(handle-save h f))) "binary_denied" "save code")))
               (t/is-eq (count (arrivals net)) 0 "nothing arrived"))))
      (add "progress reports the count, and once at the end"
           (fn [_ base]
             (let [seen (atom []) [_ h] (handle-of (sdk base) slot)]
               (handle-bytes h nil {"progress" (fn [p] (swap! seen conj p))})
               (t/is-true (seq @seen) "progress was called")
               (t/is-eq (last @seen) {"slot" (:slot slot) "direction" "read" "count" SIZE "total" SIZE
                                      "attempt" 1 "restarted" false} "the last progress"))))
      (add "a progress callback that throws is ignored"
           (fn [_ base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (doseq [fail [(fn [_] (throw (RuntimeException. "the callback broke")))
                             (fn [_] (throw (AssertionError. "the callback broke")))
                             (fn [_] (throw (ex-info "the callback broke" {})))]]
                 (t/is-true (same? (handle-bytes h nil {"progress" fail}) file) "the bytes")
                 (when (has "fs")
                   (let [dir (tmpdir) f (str dir "/out.bin")]
                     (handle-save h f nil {"progress" fail})
                     (t/is-true (same? (java.nio.file.Files/readAllBytes (.toPath (io/file f))) file) "the file")
                     (t/is-eq (ls dir) ["out.bin"] "no partial")))))))]
     (if (has "stream")
       [(add "stream() yields the file a chunk at a time"
             (fn [_ base]
               (let [[_ h] (handle-of (sdk base) slot)
                     reader (handle-stream h)
                     out (java.io.ByteArrayOutputStream.)]
                 (doseq [^bytes c reader] (.write out c 0 (alength c)))
                 (t/is-true (same? (.toByteArray out) file) "the chunks")
                 (t/is-eq (get ((:info (meta reader))) "size") SIZE "info size"))))
        (add "stream() fails on its last read when bytes are missing"
             (fn [_ base]
               (let [[_ h] (handle-of (sdk base [] [["system" (jmap [["fetch" (short-fetch)]])]]) slot)
                     reader (handle-stream h)]
                 (t/is-eq (:code (refused #(dorun reader))) "binary_truncated" "code"))))
        (add "pipe() writes into a function and an OutputStream"
             (fn [_ base]
               (let [[ent h] (handle-of (sdk base) slot)
                     got (java.io.ByteArrayOutputStream.)
                     out (java.io.ByteArrayOutputStream.)]
                 (t/is-true (identical? ent (handle-pipe h (fn [^bytes c] (.write got c 0 (alength c))))) "resolves to the entity")
                 (t/is-true (same? (.toByteArray got) file) "function sink")
                 (handle-pipe h out)
                 (t/is-true (same? (.toByteArray out) file) "stream sink"))))]
       [(add "stream() and pipe() name the stream plugin"
             (fn [_ base]
               (let [[_ h] (handle-of (sdk base) slot)]
                 (doseq [e [(refused #(handle-stream h)) (refused #(handle-pipe h (fn [_] nil)))]]
                   (t/is-eq (:code e) "binary_feature_inactive" "code")
                   (t/is-true (str/includes? (:msg e) "stream plugin") (:msg e))))))])
     (if (has "fs")
       (concat
        [(add "save() writes the file whole, owner-only, and never over one"
              (fn [net base]
                (let [dir (tmpdir) f (str dir "/out.bin") [ent h] (handle-of (sdk base) slot)]
                  (t/is-true (identical? ent (handle-save h f)) "resolves to the entity")
                  (t/is-true (same? (java.nio.file.Files/readAllBytes (.toPath (io/file f))) file) "content")
                  (when-not (str/includes? (core/lower (System/getProperty "os.name")) "win")
                    (t/is-eq (java.nio.file.attribute.PosixFilePermissions/toString
                              (java.nio.file.Files/getPosixFilePermissions (.toPath (io/file f)) (make-array java.nio.file.LinkOption 0)))
                             "rw-------" "mode"))
                  (spit f "mine")
                  (reset! (:arrivals net) [])
                  (t/is-eq (:code (refused #(handle-save h f))) "binary_exists" "exists")
                  (t/is-eq (slurp f) "mine" "kept")
                  (t/is-eq (count (arrivals net)) 0 "refused before any request")
                  (handle-save h f {:overwrite true})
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
                      (handle-save h f)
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
                      (t/is-eq (:code (refused #(handle-save h link {:overwrite true}))) "binary_path_refused" "code")
                      (t/is-eq (slurp aim) "kept" "aim kept")
                      (t/is-eq (count (arrivals net)) 0 "refused before any request"))))))
         (add "a failed save leaves no partial file"
              (fn [_ base]
                (let [dir (tmpdir) [_ h] (handle-of (sdk base [] [["system" (jmap [["fetch" (short-fetch)]])]]) slot)]
                  (t/is-eq (:code (refused #(handle-save h (str dir "/x.bin")))) "binary_truncated" "code")
                  (t/is-eq (ls dir) [] "empty"))))
         (add "an undeclared length past size.max fails, and leaves no partial file"
              (fn [net base]
                (fault! net "chunked")
                (let [dir (tmpdir) [_ h] (handle-of (sdk base [["size" (jmap [["max" 100]])]]) slot)
                      e (refused #(handle-save h (str dir "/x.bin")))]
                  (t/is-eq (:code e) "binary_too_large" "code")
                  (t/is-true (str/includes? (str (:msg e)) (str (t/path-of "feature.binary.size.max") " (100 bytes)"))
                             (:msg e))
                  (t/is-eq (ls dir) [] "empty"))))
         (add "a cancelled save leaves no partial file"
              (fn [net base]
                (fault! net "stall")
                (let [dir (tmpdir) flag (atom false) [_ h] (handle-of (sdk base) slot)
                      e (refused #(handle-save h (str dir "/x.bin") nil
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
                     (do (t/is-eq (:code (refused #(handle-save-into h dir))) "binary_path_refused" "code")
                         (handle-save-into h dir {:name "mine.bin"})
                         (t/is-eq (ls dir) ["mine.bin"] "named by the caller"))
                     (do (handle-save-into h dir)
                         (t/is-eq (ls dir) [expected] "the safe name")
                         (t/is-true (same? (java.nio.file.Files/readAllBytes (.toPath (io/file dir expected))) file) "content"))))))))
       [(add "save() and save-into() name the fs plugin"
             (fn [_ base]
               (let [[_ h] (handle-of (sdk base) slot)]
                 (doseq [e [(refused #(handle-save h "x")) (refused #(handle-save-into h "."))]]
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
               (t/is-true (identical? ent (handle-put h (binary/bytes content))) "resolves to the entity")
               (t/is-true (same? (body net 0) content) "content")
               (t/is-eq (get (handle-info h) "etag") "\"v2\"" "etag"))))
      (add "a string is content, never a path"
           (fn [net base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (handle-put h "/etc/passwd")
               (t/is-eq (String. ^bytes (body net 0) "UTF-8") "/etc/passwd" "content"))))
      (add "put() is conditional"
           (fn [net base]
             (let [[_ h] (handle-of (sdk base) slot)]
               (t/is-eq (:status (refused #(handle-put h (binary/bytes content) {:ifMatch "\"other\""}))) 412 "412")
               (handle-put h (binary/bytes content) {:ifMatch ETAG})
               (t/is-eq (get-in (nth (arrivals net) 1) [:headers "if-match"]) ETAG "if-match sent")
               (t/is-eq (:status (refused #(handle-put h (binary/bytes content) {:ifNoneMatch "*"}))) 412 "412"))))
      (add "write false refuses before any request, by handle and by operation"
           (fn [net base]
             (let [[ent h] (handle-of (sdk base [["write" false]]) slot)]
               (t/is-eq (:code (refused #(handle-put h (binary/bytes content)))) "binary_denied" "handle")
               (t/is-eq (:code (refused #((ens (:entity slot) (:op slot)) ent
                                          (jmap (concat (params slot) (select slot) [["$body" (binary/bytes content)]])) nil)))
                        "binary_denied" "operation")
               (t/is-eq (count (arrivals net)) 0 "nothing arrived"))))]
     (when (has "digest")
       [(add "put() sends a digest of the content"
             (fn [net base]
               (let [[_ h] (handle-of (sdk base) slot)]
                 (handle-put h (binary/bytes content) {:digest "sha-256"})
                 (t/is-eq (get-in (first (arrivals net)) [:headers "repr-digest"]) (sha "sha-256" content) "repr-digest"))))])
     (if (has "fs")
       [(add "put() streams a file named in code"
             (fn [net base]
               (let [f (str (tmpdir) "/up.bin") c (sdk base) [_ h] (handle-of c slot) seen (atom [])]
                 (java.nio.file.Files/write (.toPath (io/file f)) content (make-array java.nio.file.OpenOption 0))
                 (handle-put h (client/binary-path c f) nil {"progress" (fn [p] (swap! seen conj p))})
                 (t/is-true (same? (body net 0) content) "content")
                 (t/is-eq (get-in (first (arrivals net)) [:headers "content-length"]) (str (alength content)) "length")
                 (t/is-eq (get (last @seen) "count") (alength content) "progress count"))))
        (add "a file that holds no bytes arrives with a length of zero"
             (fn [net base]
               (let [f (str (tmpdir) "/empty.bin") c (sdk base) [_ h] (handle-of c slot)]
                 (java.nio.file.Files/write (.toPath (io/file f)) (byte-array 0) (make-array java.nio.file.OpenOption 0))
                 (handle-put h (client/binary-path c f))
                 (t/is-eq (alength ^bytes (body net 0)) 0 "content")
                 (t/is-eq (get-in (first (arrivals net)) [:headers "content-length"]) "0" "length"))))
        (add "a failed upload of a file carries neither its bytes nor its path"
             (fn [_ base]
               (let [f (str (tmpdir) "/secret-name.bin") c (sdk base) [_ h] (handle-of c slot)]
                 (java.nio.file.Files/write (.toPath (io/file f)) content (make-array java.nio.file.OpenOption 0))
                 (let [e (refused #(handle-put h (client/binary-path c f) {:ifMatch "\"other\""}))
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
                 (handle-put h (client/binary-path c f))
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
                 (handle-put h (client/binary-stream c [content]))
                 (let [[transfer reopen] @seen]
                   (t/is-eq (vs/getprop transfer "direction") "write" "direction")
                   (t/is-eq (vs/getprop transfer "slot") (:slot slot) "slot")
                   (t/is-nil reopen "no reopen")))))
        (add "a stream that holds no bytes arrives with a length of zero"
             (fn [net base]
               (let [c (sdk base) [_ h] (handle-of c slot)]
                 (handle-put h (client/binary-stream c [] {:size 0}))
                 (t/is-eq (alength ^bytes (body net 0)) 0 "content")
                 (t/is-eq (get-in (first (arrivals net)) [:headers "content-length"]) "0" "length"))))
        (add "a source that breaks mid-send fails the put, naming its class"
             (fn [_ base]
               (let [c (sdk base [["idle" 5000] ["connect" 5000]])
                     [_ h] (handle-of c slot)
                     broken (map (fn [i] (if (= 1 i) (throw (RuntimeException. "the source broke mid-send")) (byte-array 65536)))
                                 (range 2))
                     e (refused #(handle-put h (client/binary-stream c broken)))]
                 (t/is-eq (:code e) "binary_source_refused" (:msg e))
                 (t/is-true (str/includes? (str (:msg e)) "(RuntimeException)") (:msg e))
                 (t/is-false (str/includes? (str (:msg e)) "the source broke mid-send") (:msg e)))))
        (add "a stream source past limit.buffer still moves, unbuffered"
             (fn [net base]
               (let [c (sdk base [] [["limit" (jmap [["buffer" 1024]])]])
                     [_ h] (handle-of c slot)]
                 (handle-put h (client/binary-stream c (repeatedly 64 #(byte-array 512 (byte 7)))))
                 (t/is-eq (alength ^bytes (body net 0)) 32768 "every byte arrives"))))
        (add "put() streams a source once, and refuses it spent"
             (fn [net base]
               (let [c (sdk base) [_ h] (handle-of c slot)
                     src (client/binary-stream c [(java.util.Arrays/copyOfRange content 0 3)
                                                  (java.util.Arrays/copyOfRange content 3 (alength content))])]
                 (handle-put h src)
                 (t/is-true (same? (body net 0) content) "content")
                 (t/is-eq (:code (refused #(handle-put h src))) "binary_source_spent" "spent"))))]
       [(add "binary-stream names the stream plugin"
             (fn [_ base]
               (let [e (refused #(client/binary-stream (sdk base) [(latin1 "x")]))]
                 (t/is-eq (:code e) "binary_feature_inactive" "code")
                 (t/is-true (str/includes? (:msg e) "stream plugin") (:msg e)))))]))))

(defn- multipart-case [has slot]
  (let [content (latin1 (str "part\u0000\u00ff" (label slot)))]
    [[(str (label slot) ": a multipart body carries its file part")
      (fn [net base]
        (let [c (sdk base)
              src (cond
                    (has "fs")
                    (let [f (str (tmpdir) "/part.bin")]
                      (java.nio.file.Files/write (.toPath (io/file f)) content (make-array java.nio.file.OpenOption 0))
                      (client/binary-path c f {:type "application/octet-stream"}))
                    (has "stream") (client/binary-stream c [content] {:name "part.bin"})
                    :else (binary/bytes content {:name "part.bin"}))
              ent ((ens (:entity slot) "make") c nil)]
          ((ens (:entity slot) (:op slot)) ent (jmap (concat (params slot) (select slot) [[(:field slot) src]])) nil)
          (let [text (String. ^bytes (:body (first (arrivals net))) "ISO-8859-1")]
            (t/is-true (str/includes? text "filename=\"part.bin\"") text)
            (t/is-true (str/includes? text (String. content "ISO-8859-1")) "content"))))]]))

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
                              headers (into {} (for [[k hv] (.getRequestHeaders ex)] [(core/lower k) (first hv)]))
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

(declare run-store run-store-cases run-arguments)

(declare sessions run-cases run-block run-block-cases hardening-cases transport-cases run-resume run-resume-cases run-session)

;; A block that needs what this SDK lacks is left out, and says so once, with
;; its counted line at zero; the binary lane, which requires the counted
;; lines, still fails.
(defn- lacking [block why]
  (let [at (str "binary: " (when-not (= "" block) (str block " ")))]
    (println (str at "skipped, " why))
    (println (str at "ran 0 case(s), 0 failed"))))

(def ^:private READ "this SDK declares no binary slot to read")
(def ^:private ANY "this SDK declares no binary slot, only upload sessions")

(defn- none? [found] (and (empty? (:read found)) (empty? (:write found)) (empty? (:multipart found))))

;; An SDK with no slot and no upload session has nothing to drive: every
;; block skips, and one line says why.
(defn run [rec]
  (let [found (slots)]
    (if (and (none? found) (empty? (sessions)))
      (do (println "binary: skipped, this SDK declares no binary slot")
          (doseq [block ["" "store " "arguments " "resume " "session " "hardening " "transport "]]
            (println (str "binary: " block "ran 0 case(s), 0 failed")))
          :skipped)
      (run-cases rec found))))

(defn- run-cases [rec found]
  (let [probe (client/make-sdk (t/at-path (jmap [["base" "http://127.0.0.1:1"] ["auth" (jmap [["active" false]])]
                                                ["feature" (jmap [["binary" (jmap [["active" true]])]])]])))
        plugins (set (keys (:plugins @(core/client-track probe :_binary))))
        has (fn [p] (contains? plugins p))
        cases (concat (mapcat #(read-cases has %) (:read found))
                      (mapcat #(write-cases has %) (:write found))
                      (mapcat #(multipart-case has %) (:multipart found)))]
    (if (empty? cases)
      (when (none? found) (lacking "" ANY))
      (let [net {:fault (atom nil) :name (atom "take.bin") :arrivals (atom [])}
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
        (println (str "binary: ran " @ran " case(s), " @failed " failed"))))
    (run-store rec has found)
    (run-arguments rec has found)
    (run-block rec "hardening" "this SDK has a slot to harden" (hardening-cases has found) found)
    (run-block rec "transport" "this SDK has a slot to send over the wire" (transport-cases has found) found)
    (run-resume rec has found)
    (run-session rec has found)))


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
                                (t/at-path (vs/jm "feature" (vs/jm "binary" (vs/jm "active" true))))))
         [ent h] (handle-of c slot)]
     [c ent h])))

;; The handle that writes a slot, on an entity whose match serves its read too.
(defn- storing [read slot]
  (let [[c ent h] (offline read)]
    ((:match-set ent) (jmap (concat (held-by read) (held-by slot))))
    [c ent h]))

;; What a call answers on a thread of its own, within 20 seconds. A source's
;; request goes there as a pipe's writer makes it: the lock a request holds
;; admits its own thread again.
(defn- apart [f]
  (let [made (java.util.concurrent.FutureTask. ^Callable f)]
    (doto (Thread. made) (.setDaemon true) (.start))
    (.get made 20 java.util.concurrent.TimeUnit/SECONDS)))

(defn- store-part-case [slot]
  [(str (label slot) ": a file part whose source writes with the same client is stored whole")
   (fn []
     (let [c (client/test-sdk (vs/jm "entity" (vs/jm (:entity slot) (vs/jm "p1" (jmap (params slot)))))
                              (t/at-path (vs/jm "feature" (vs/jm "binary" (vs/jm "active" true)))))
           write (fn [chunks]
                   (let [src (client/binary-stream c chunks {:name "part.bin"})]
                     ((ens (:entity slot) (:op slot)) ((ens (:entity slot) "make") c nil)
                      (jmap (concat (params slot) (select slot) [[(:field slot) src]])) nil)))
           copied (lazy-cat [(latin1 "whole ")]
                            (do (apart #(write [(latin1 "other")])) [(latin1 "part")]))
           id (vs/getprop ((:data-get (apart #(write copied)))) "id")
           test (some #(when (= "test" (core/feature-get-name %)) %) @(core/client-features c))]
       (t/is-eq (vs/getpath ((get @test "slots")) [(:entity slot) id (:field slot) "size"]) 10 "the part's size")))])

(defn- store-cases [has found]
  (let [reads (:read found)
        readable (fn [s] (some #(when (and (= (:entity %) (:entity s)) (= (:slot %) (:slot s))) %) reads))]
    (concat
     (for [slot reads
           [nm f] (concat
                   [["bytes() reads the seed"
                     (fn [] (let [[_ _ h] (offline slot)]
                              (t/is-true (same? (handle-bytes h) (seed-of slot)) "the seed")
                              (let [info (handle-info h)]
                                (t/is-eq (get info "size") 1000 "size")
                                (t/is-eq (count (get info "etag")) 34 "etag")
                                (t/is-eq (get-in info ["digest" "verified"]) (has "digest") "verified"))))]
                    ["bytes() reads a range"
                     (fn [] (let [[_ _ h] (offline slot)]
                              (t/is-true (same? (handle-bytes h {:range {:start 10 :length 5}}) (slice (seed-of slot) 10 5)) "range")
                              (t/is-eq (get (handle-info h) "range") {"start" 10 "end" 14 "total" 1000} "info range")
                              (t/is-true (same? (handle-bytes h {:range {:last 4}}) (slice (seed-of slot) 996 4)) "last")))]
                    ["bytes() is conditional"
                     (fn [] (let [[_ _ h] (offline slot)]
                              (handle-bytes h)
                              (let [etag (get (handle-info h) "etag")]
                                (t/is-true (same? (handle-bytes h {:ifMatch etag}) (seed-of slot)) "if-match")
                                (t/is-eq (:status (refused #(handle-bytes h {:ifMatch "\"other\""}))) 412 "412"))))]
                    ["a seed with no type is answered as the declared type"
                     (fn [] (let [[_ _ h] (offline slot nil nil false)]
                              (t/is-true (same? (handle-bytes h) (seed-of slot)) "the seed")
                              (t/is-eq (get (handle-info h) "type") (:media slot) "the declared type")))]
                    ["a seeded digest that does not match"
                     (fn [] (let [wrong (sha "sha-256" (latin1 "not the content"))
                                  [_ _ h] (offline slot nil wrong)]
                              (if (has "digest")
                                (t/is-eq (:code (refused #(handle-bytes h))) "binary_digest_mismatch" "mismatch")
                                (do (t/is-true (same? (handle-bytes h) (seed-of slot)) "the seed")
                                    (t/is-eq (get-in (handle-info h) ["digest" "verified"]) false "unverified")))))]]
                   (when (has "stream")
                     [["stream() and pipe() read the seed"
                       (fn [] (let [[_ _ h] (offline slot)
                                    out (java.io.ByteArrayOutputStream.)]
                                (doseq [^bytes chunk (handle-stream h)] (.write out chunk))
                                (t/is-true (same? (.toByteArray out) (seed-of slot)) "stream")
                                (.reset out)
                                (handle-pipe h (fn [^bytes chunk] (.write out chunk)))
                                (t/is-true (same? (.toByteArray out) (seed-of slot)) "pipe")))]])
                   (when (has "fs")
                     [["save() writes the seed"
                       (fn [] (let [[_ ent h] (offline slot)
                                    f (str (tmpdir) "/seed.bin")]
                                (t/is-true (identical? ent (handle-save h f)) "resolves to the entity")
                                (t/is-true (same? (java.nio.file.Files/readAllBytes (.toPath (io/file f))) (seed-of slot)) "the file")))]]))]
       [(str (label slot) ": " nm) f])
     (for [slot (:write found)
           :let [read (readable slot)]
           :when read
           [nm f] (concat
                   [["put() is conditional, and read back"
                     (fn [] (let [[_ _ h] (storing read slot)
                                  content (latin1 (str "put " (:slot slot) "\u0000\u00ff"))]
                              (handle-bytes h)
                              (let [etag (get (handle-info h) "etag")]
                                (t/is-eq (:status (refused #(handle-put h (binary/bytes content) {:ifMatch "\"other\""}))) 412 "if-match")
                                (t/is-eq (:status (refused #(handle-put h (binary/bytes content) {:ifNoneMatch "*"}))) 412 "if-none-match")
                                (handle-put h (binary/bytes content {:type (:media read)}) {:ifMatch etag})
                                (t/is-true (same? (handle-bytes h) content) "read back")
                                (t/is-false (= etag (get (handle-info h) "etag")) "a new etag"))))]]
                   (when (has "digest")
                     [["put() with a digest is accepted"
                       (fn [] (let [[_ _ h] (storing read slot)
                                    content (latin1 (str "digest " (:slot slot)))]
                                (handle-put h (binary/bytes content {:type (:media read)}) {:digest "sha-256"})
                                (t/is-true (same? (handle-bytes h) content) "read back")))]])
                   (when (has "stream")
                     [["put() of a stream is read back whole"
                       (fn [] (let [[c _ h] (storing read slot)]
                                (handle-put h (client/binary-stream c [(latin1 "two ") (latin1 "chunks")] {:type (:media read)}))
                                (t/is-eq (String. ^bytes (handle-bytes h) "ISO-8859-1") "two chunks" "read back")))]
                      ["put() of a source that reads from the same client is read back whole"
                       (fn [] (let [[c _ h] (storing read slot)
                                    held (jmap (concat (held-by read) (held-by slot)))
                                    copied (lazy-cat [(apart #(handle-bytes (second (handle-of c slot held))))]
                                                     [(latin1 " more")])]
                                (apart #(handle-put h (client/binary-stream c copied {:type (:media read)})))
                                (t/is-true (same? (handle-bytes h) (byte-array (concat (seed-of read) (latin1 " more"))))
                                           "read back")))]]))]
       [(str (label slot) ": " nm) f])
     (when (has "stream") (map store-part-case (:multipart found))))))

(defn- run-store [rec has found]
  (if (empty? (:read found))
    (lacking "store" READ)
    (run-store-cases rec has found)))

(defn- run-store-cases [rec has found]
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
                       (handle-bytes h)
                       (let [[_ ent2 h2] (offline slot c nil)]
                         (handle-bytes h2)
                         (System/gc)
                         (t/is-eq (get (handle-info h) "size") 1000 "info")
                         (t/is-eq (get (handle-info h2) "size") 1000 "info of another entity")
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

(defn- run-block [rec block guard cases found]
  (if (empty? cases)
    (when (none? found) (lacking block ANY))
    (run-block-cases rec block guard cases)))

(defn- run-block-cases [rec block guard cases]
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

;; A caller's stream that gives nothing for longer than any case waits.
(defn- stalled []
  (proxy [java.io.InputStream] []
    (read ([] (Thread/sleep 30000) -1)
          ([_] (Thread/sleep 30000) -1)
          ([_ _ _] (Thread/sleep 30000) -1))))

(defn- ends-at-once [call]
  (let [flag (atom false)
        began (System/currentTimeMillis)]
    (future (Thread/sleep 30) (reset! flag true))
    (t/is-eq (:code (refused #(call {"signal" (fn [] @flag)}))) "request_aborted" "code")
    (t/is-true (< (- (System/currentTimeMillis) began) 5000) "the call waited for its stream")))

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
                     e (refused #(handle-save hh f {:keepPartial true}))
                     token (handle-token hh)
                     part (str d "/" (get token "part"))]
                 {:err e :dir d :file f :token token :part part :bytes #(read-bytes part)}))
        range-of (fn [call] (vs/getprop (vs/getprop (:def call) "headers") "range"))
        fs-call (fn [nm] (requiring-resolve (symbol "sdk.feature.binary.plugin.fs.fs" nm)))
        ;; A disk that fills, through the calls the sink writes with: the first
        ;; write passes, the second writes half of what it is given, as the
        ;; platform's own may, and every one after fails for want of space.
        filling (fn []
                  (let [real @(fs-call "write-at") calls (atom 0)]
                    (fn [ch ^java.nio.ByteBuffer buf at]
                      (case (long (swap! calls inc))
                        1 (real ch buf at)
                        2 (let [half (.duplicate buf)]
                            (.limit half (int (+ (.position half) (quot (.remaining half) 2))))
                            (let [n (real ch half at)]
                              (.position buf (int (+ (.position buf) n)))
                              n))
                        (throw (java.io.IOException. "No space left on device"))))))
        stuck (fn [cuts] (fn [_ _] (swap! cuts inc) (throw (java.io.IOException. "Input/output error"))))
        faulted (fn [faults f] (with-redefs-fn (into {} (map (fn [[nm v]] [(fs-call nm) v]) faults)) f))
        ;; The whole file, with a strong validator, a quarter at a time.
        quarters (fn [] (mapv #(slice RFULL (* % (quot RSIZE 4)) (quot RSIZE 4)) (range 4)))
        whole (fn [etag body] (answer 200 (headers {"content-type" (:media r) "etag" etag "content-length" (str RSIZE)} {}) body))]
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
                  (t/is-eq (:code (refused #(handle-save (h (via f)) (:file k) {:resume (:token k)}))) "binary_resume_invalid" nm)
                  (t/is-true (same? ((:bytes k)) before) nm)
                  (t/is-false (exists? (:file k)) nm)))
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (headers {"content-type" (:media r) "etag" "\"k2\"" "content-length" (str RSIZE)} {}) RFULL)))]
                (t/is-eq (:code (refused #(handle-save (h (via f [["restart" false]])) (:file k) {:resume (:token k)}))) "binary_changed" "changed")
                (t/is-true (same? ((:bytes k)) before) "changed: the partial"))
              (let [elsewhere (assoc (:token k) "match" (assoc (get (:token k) "match") "other" "p2"))
                    [f calls] (scripted (fn [_ _ _] (rest* 5000)))]
                (t/is-eq (:code (refused #(handle-save (h (via f)) (:file k) {:resume elsewhere}))) "binary_resume_invalid" "another record")
                (t/is-eq (count @calls) 0 "a request"))
              (let [[f _] (scripted (fn [_ _ _] (rest* 5000 {"content-digest" (sha "sha-256" (slice RFULL 5000 (- RSIZE 5000)))})))
                    hh (h (via f))]
                (handle-save hh (:file k) {:resume (:token k)})
                (t/is-true (same? (read-bytes (:file k)) RFULL) "the file")
                (t/is-false (true? (get-in (handle-info hh) ["digest" "verified"])) "a digest of the part verified the file")
                (t/is-eq (partials (:dir k)) [] "partials"))))]
         ["H24: a continuation that sends more than it declared, or starts elsewhere, is final"
          (fn []
            (let [k (kept)
                  [f calls] (scripted (fn [_ _ _] (rest* 5000 {} (byte-array (concat (seq (slice RFULL 5000 (- RSIZE 5000))) (repeat 100 (byte 0)))))))]
              (t/is-eq (:code (refused #(handle-save (h (via f)) (:file k) {:resume (:token k)}))) "binary_truncated" "more")
              (t/is-eq (count @calls) 1 "requests")
              (t/is-false (exists? (:file k)) "the destination"))
            (let [d (htmp)
                  [f calls] (scripted (fn [_ _ n] (if (= 1 n) (cut 5000) (rest* 6000))))]
              (t/is-eq (:code (refused #(handle-save (h (via f)) (str d "/g.bin")))) "binary_truncated" "elsewhere")
              (t/is-eq (count @calls) 2 "requests")
              (t/is-eq (ls d) [] "files")))]
         ["H40: a continuation is checked as the first answer is: its media type and its coding"
          (fn []
            (doseq [[nm over] [["another media type" {"content-type" "text/html"}] ["a coded answer" {"content-encoding" "gzip"}]]]
              (let [d (htmp) f (str d "/g.bin")
                    [fetch calls] (scripted (fn [_ _ n] (if (= 1 n) (cut 5000) (rest* 5000 over))))
                    e (refused #(handle-save (h (via fetch)) f {:keepPartial true}))]
                (t/is-eq (:code e) "binary_type_unexpected" nm)
                (t/is-eq (count @calls) 2 nm)
                (t/is-false (exists? f) nm)
                (t/is-true (same? (read-bytes (str d "/" (get (:resume e) "part"))) (slice RFULL 0 5000)) (str nm ": the continuation was written")))
              (let [d (htmp)
                    [fetch _] (scripted (fn [_ _ n] (if (= 1 n) (cut 5000) (rest* 5000 over))))]
                (t/is-eq (:code (refused #(handle-save (h (via fetch)) (str d "/g.bin")))) "binary_type_unexpected" nm)
                (t/is-eq (ls d) [] nm))
              (let [k (kept)
                    before ((:bytes k))
                    [fetch _] (scripted (fn [_ _ _] (rest* 5000 over)))]
                (t/is-eq (:code (refused #(handle-save (h (via fetch)) (:file k) {:resume (:token k)}))) "binary_type_unexpected" nm)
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
                                  e (refused #(handle-save (h (via f)) file {:resume token}))]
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
              (if (linked? #(do (java.nio.file.Files/getAttribute (path (:part k)) "unix:nlink" (into-array java.nio.file.LinkOption [java.nio.file.LinkOption/NOFOLLOW_LINKS]))
                                (java.nio.file.Files/createLink (path (str victim ".hard")) (path (:part k)))))
                (do (t/is-eq (resume) "binary_resume_invalid" "a second link")
                    (java.nio.file.Files/delete (path (str victim ".hard"))))
                (println "binary: H25 has no hard link or link count here, so a second name is not checked"))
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
            (let [j (kept)
                  path #(.toPath (io/file %))
                  replaced (atom false)
                  other (aclone ^bytes RFULL)
                  [f _] (scripted (fn [_ _ _] (rest* 5000)))]
              (aset-byte other 0 (unchecked-byte (bit-xor (aget other 0) 0xff)))
              (let [e (refused #(handle-save (h (via f)) (:file j) {:resume (:token j)}
                                             {"progress" (fn [_]
                                                           (when (compare-and-set! replaced false true)
                                                             (java.nio.file.Files/move (path (:part j)) (path (str (:part j) ".away")) (make-array java.nio.file.CopyOption 0))
                                                             (write-file (:part j) other)))}))]
                (t/is-true @replaced "no progress was reported")
                (t/is-eq (:code e) "binary_resume_invalid" (:msg e))
                (t/is-false (exists? (:file j)) "another file was moved into place")))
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
                      e (refused #(handle-save (h (via f)) (:file k) {:resume (:token k)}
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
                  e (refused #(handle-save hh (str d "/a.bin") {:keepPartial true}))]
              (t/is-eq (get (:resume e) "offset") 7000 "offset")
              (t/is-false (str/includes? (pr-str e) d) "the error names a path")
              (let [raw (handle-token hh)]
                ;; The error masks a credential that the token's match holds.
                (t/is-deep (assoc (into {} (:resume e)) "match" (get raw "match")) raw "token")
                (handle-save hh (str d "/b.bin"))
                (t/is-deep (handle-token hh) raw "token after another save"))
              (handle-save hh (str d "/a.bin") {:resume (:resume e)})
              (t/is-true (same? (read-bytes (str d "/a.bin")) RFULL) "the file")
              (t/is-nil (handle-token hh) "token")
              (t/is-eq (ls d) ["a.bin" "b.bin"] "files")))]
         ["H44: a write that fails partway through a chunk keeps the partial its token resumes"
          (fn []
            (let [d (htmp) f (str d "/w.bin")
                  [fetch _] (scripted (fn [_ _ _] (whole "\"k1\"" (quarters))))
                  hh (h (via fetch))
                  e (faulted {"write-at" (filling)} #(refused (fn [] (handle-save hh f {:keepPartial true}))))
                  offset (get (:resume e) "offset")]
              (t/is-eq (:code e) "binary_path_refused" "code")
              (when-not (and (number? offset) (pos? offset)) (t/fail! "the error carries no token"))
              (let [^java.io.File part (io/file d (str (get (:resume e) "part")))]
                (when-not (.exists part) (t/fail! "the token's partial is gone"))
                (when-not (= (.length part) (long offset))
                  (t/fail! (str "the partial holds " (.length part) " bytes, its token " offset))))
              (let [[g _] (scripted (fn [_ _ _] (rest* offset)))]
                (handle-save (h (via g)) f {:resume (:resume e)}))
              (t/is-true (same? (read-bytes f) RFULL) "the file")
              (t/is-eq (partials d) [] "left")))]
         ["H44: a partial that cannot be rolled back is not kept"
          (fn []
            (let [d (htmp) f (str d "/w.bin")
                  [fetch _] (scripted (fn [_ _ _] (whole "\"k1\"" (quarters))))
                  hh (h (via fetch))
                  cuts (atom 0)
                  e (faulted {"write-at" (filling) "truncate-to" (stuck cuts)}
                             #(refused (fn [] (handle-save hh f {:keepPartial true}))))]
              (t/is-eq (:code e) "binary_path_refused" "code")
              (when (some? (:resume e)) (t/fail! (str "the error carries a token from " (get (:resume e) "offset"))))
              (when (some? (handle-token hh)) (t/fail! "the client holds a token for the slot"))
              (when (seq (partials d)) (t/fail! (str "a partial is left beside the destination: " (partials d))))
              (t/is-false (exists? f) "the destination was written")
              (when (zero? @cuts) (t/fail! "the partial was never cut back"))))]
         ["H44: a restart whose truncation fails lets its answer go"
          (fn []
            (let [d (htmp)
                  released (atom 0)
                  ^java.util.Map restarted (whole "\"k2\"" (quarters))
                  _ (.put restarted "cancel" (fn [] (swap! released inc)))
                  [fetch calls] (scripted (fn [_ _ n] (if (= 1 n) (cut 5000) restarted)))
                  hh (h (via fetch))
                  e (faulted {"truncate-to" (stuck (atom 0))}
                             #(refused (fn [] (handle-save hh (str d "/g.bin") {:keepPartial true}))))]
              (t/is-eq (:code e) "binary_path_refused" "code")
              (when-not (= 2 (count @calls)) (t/fail! (str (count @calls) " request(s)")))
              (when-not (= 1 @released) (t/fail! (str "the restart's answer was let go " @released " time(s)")))
              (when (seq (partials d)) (t/fail! (str "a partial is left beside the destination: " (partials d))))
              (when (some? (handle-token hh)) (t/fail! "the client holds a token for the slot"))))]
         ["every answer the loop leaves is let go once, a broken one before the rest is asked for"
          (fn []
            (let [head 5000
                  problems (atom [])
                  expect (fn [good what] (when-not good (swap! problems conj what)))
                  ;; Each answer counts the times it is let go; the script reads the
                  ;; count of the answer before when the rest is asked for.
                  held (fn [^java.util.Map res n] (.put res "cancel" (fn [] (swap! n inc))) res)
                  saw (fn [seen n] (swap! seen conj @n))
                  broken (fn [from to] (lazy-seq (cons (slice RFULL from (- to from)) (lazy-seq (throw (java.io.IOException. "cut"))))))
                  continuing (fn [from body]
                               (answer 206 (headers {"content-type" (:media r) "etag" "\"k1\"" "content-length" (str (- RSIZE from))
                                                     "content-range" (str "bytes " from "-" (dec RSIZE) "/" RSIZE)} {})
                                       body))
                  opening (fn [body] (answer 200 (headers {"content-type" (:media r) "etag" "\"k1\"" "content-length" (str RSIZE)} {}) body))
                  ;; A body of pieces, read a piece at a time; a function is waited on for its own.
                  paced (fn [pieces]
                          (let [left (atom pieces) pending (atom nil)]
                            (proxy [java.io.InputStream] []
                              (read
                                ([] (throw (UnsupportedOperationException.)))
                                ([b] (.read ^java.io.InputStream this b 0 (alength ^bytes b)))
                                ([b off len]
                                 (when (and (nil? @pending) (seq @left))
                                   (let [p (first @left)]
                                     (swap! left rest)
                                     (reset! pending (if (fn? p) (p) p))))
                                 (if-let [^bytes p @pending]
                                   (let [n (min (int len) (alength p))]
                                     (System/arraycopy p 0 b off n)
                                     (reset! pending (when (< n (alength p)) (slice p n (- (alength p) n))))
                                     n)
                                   -1))))))
                  file #(str (htmp) "/r.bin")]
              (let [a (atom 0) b (atom 0) c (atom 0) seen (atom [])
                    [f _] (scripted (fn [_ _ n] (case n
                                                  1 (held (opening (broken 0 head)) a)
                                                  2 (do (saw seen a) (held (continuing head (broken head (* 2 head))) b))
                                                  (do (saw seen b) (held (rest* (* 2 head)) c)))))
                    out (file)]
                (handle-save (h (via f)) out)
                (expect (same? (read-bytes out) RFULL) "cut: the file is not whole")
                (expect (= [1 1] @seen) (str "cut: released before each ask " @seen))
                (expect (= [1 1 1] [@a @b @c]) (str "cut: released " @a ", " @b ", " @c)))
              (let [d (atom 0) e (atom 0)
                    [f _] (scripted (fn [_ _ n] (if (= 1 n) (held (opening (broken 0 head)) d) (held (rest* (inc head)) e))))
                    err (refused #(handle-save (h (via f)) (file)))]
                (expect (= "binary_truncated" (:code err)) (str "refused: " (:code err)))
                (expect (= [1 1] [@d @e]) (str "refused: released " @d ", " @e)))
              (let [g (atom 0) flag (atom false)
                    [f _] (scripted (fn [_ _ _] (held (opening [(slice RFULL 0 head) (slice RFULL head (- RSIZE head))]) g)))
                    err (refused #(handle-save (h (via f)) (file) nil {"signal" (fn [] @flag) "progress" (fn [_] (reset! flag true))}))]
                (expect (= "request_aborted" (:code err)) (str "aborted: " (:code err)))
                (expect (= 1 @g) (str "aborted: released " @g)))
              (let [g (atom 0) h2 (atom 0) seen (atom [])
                    stalled (paced [(slice RFULL 0 head) (fn [] (Thread/sleep 800) (slice RFULL head (- RSIZE head)))])
                    [f _] (scripted (fn [_ _ n] (if (= 1 n) (held (opening stalled) g) (do (saw seen g) (held (rest* head) h2)))))
                    out (file)]
                (handle-save (h (via f [["idle" 200]])) out)
                (expect (same? (read-bytes out) RFULL) "stall: the file is not whole")
                (expect (and (= [1] @seen) (= [1 1] [@g @h2])) (str "stall: at ask " @seen ", released " @g ", " @h2)))
              (let [s1 (atom 0) s2 (atom 0) seen (atom [])
                    [f _] (scripted (fn [_ _ n] (if (= 1 n) (held (opening [(slice RFULL 0 head)]) s1) (do (saw seen s1) (held (rest* head) s2)))))
                    out (file)]
                (handle-save (h (via f)) out)
                (expect (same? (read-bytes out) RFULL) "short: the file is not whole")
                (expect (and (= [1] @seen) (= [1 1] [@s1 @s2])) (str "short: at ask " @seen ", released " @s1 ", " @s2)))
              (t/is-true (empty? @problems) (str/join "; " @problems))))]
         ;; A transport of the caller's may return an answer and an error at once.
         ["H46: an answer returned beside an error is let go"
          (fn []
            (let [saved (fn [res]
                          (let [calls (atom 0)
                                fetch (fn [_ _] (if (= 1 (swap! calls inc))
                                                  [(cut 5000) nil]
                                                  [res (java.io.IOException. "read: connection reset by peer")]))]
                            [(refused #(handle-save (h (via fetch [["attempts" 2]])) (str (htmp) "/e.bin"))) @calls]))
                  [alone _] (saved nil)
                  released (atom 0)
                  ^java.util.Map beside (rest* 5000)
                  _ (.put beside "cancel" (fn [] (swap! released inc)))
                  [e asked] (saved beside)]
              (t/is-eq (:code e) "binary_truncated" "code")
              (when-not (= 2 asked) (t/fail! (str asked " request(s)")))
              (when-not (= [(:code alone) (:msg alone)] [(:code e) (:msg e)])
                (t/fail! (str "the save failed with " (:code e) " (" (:msg e) "), the error alone with "
                              (:code alone) " (" (:msg alone) ")")))
              (when-not (= 1 @released) (t/fail! (str "the answer returned beside the error was let go " @released " time(s)")))))]
         ["H46: an answer returned beside an error to a save's first request is let go"
          (fn []
            (let [saved (fn [res]
                          (refused #(handle-save (h (via (fn [_ _] [res (java.io.IOException. "read: connection reset by peer")])))
                                                 (str (htmp) "/e.bin"))))
                  alone (saved nil)
                  released (atom 0)
                  ^java.util.Map beside (whole "\"k1\"" (quarters))
                  _ (.put beside "cancel" (fn [] (swap! released inc)))
                  e (saved beside)]
              (when-not (= [(:code alone) (:msg alone)] [(:code e) (:msg e)])
                (t/fail! (str "the save failed with " (:code e) " (" (:msg e) "), the error alone with "
                              (:code alone) " (" (:msg alone) ")")))
              (when-not (= 1 @released) (t/fail! (str "the answer returned beside the error was let go " @released " time(s)")))))]])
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
                                   e (try (handle-save hh (:file k) {:resume (:token k)}) nil
                                          (catch Throwable e (or (core/ex->sdk e) (throw e))))]
                               {:k k :h hh :err e :before before})))]
              (let [x (resumed {"content-digest" wrong})]
                (t/is-eq (:code (:err x)) "binary_digest_mismatch" "a wrong digest of the part passed")
                (t/is-false (exists? (:file (:k x))) "destination"))
              (let [x (resumed {"content-digest" (part "sha-256")} [["digest" (jmap [["required" true]])]])]
                (t/is-eq (:code (:err x)) "binary_digest_required" "a digest of the part stood for the file")
                (t/is-true (str/includes? (str (:msg (:err x))) (str "(option " (t/path-of "feature.binary.digest.required") ")"))
                           (:msg (:err x)))
                (t/is-false (exists? (:file (:k x))) "destination")
                (t/is-true (same? ((:bytes (:k x))) (:before x)) "the partial"))
              (let [x (resumed {"content-digest" (part "sha-256")})]
                (t/is-nil (:err x) "error")
                (t/is-false (true? (get-in (handle-info (:h x)) ["digest" "verified"])) "a digest of the part verified the file"))
              (doseq [alg ["sha-256" "sha-512"]]
                (let [x (resumed {"repr-digest" (sha alg RFULL)} [["digest" (jmap [["required" true]])]])]
                  (t/is-nil (:err x) alg)
                  (t/is-true (same? (read-bytes (:file (:k x))) RFULL) alg)
                  (t/is-eq (get (handle-info (:h x)) "digest") {"algorithm" alg "verified" true} alg)))
              (let [x (resumed {"repr-digest" wrong})]
                (t/is-eq (:code (:err x)) "binary_digest_mismatch" "whole")
                (t/is-false (exists? (:file (:k x))) "destination"))
              (let [d (htmp)
                    [f _] (scripted (fn [_ _ n] (if (= 1 n) (cut 5000) (rest* 5000 {"content-digest" wrong}))))]
                (t/is-eq (:code (refused #(handle-save (h (via f)) (str d "/g.bin")))) "binary_digest_mismatch" "a continuation's wrong digest passed")
                (t/is-eq (ls d) [] "files")
                (let [[g _] (scripted (fn [_ _ n] (if (= 1 n) (cut 5000 {"repr-digest" (sha "sha-256" RFULL)})
                                                     (rest* 5000 {"content-digest" (part "sha-256")}))))
                      hh (h (via g))]
                  (handle-save hh (str d "/g.bin"))
                  (t/is-true (same? (read-bytes (str d "/g.bin")) RFULL) "the file")
                  (t/is-eq (get-in (handle-info hh) ["digest" "verified"]) true "verified")))))]])))))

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
                      (t/is-eq (:code (refused #(handle-save-into (h (via f)) d))) "binary_path_refused" header)
                      (do (handle-save-into (h (via f)) d)
                          (t/is-eq (ls d) [want] header))))))]
    (vec
     (concat
      (resume-hardening has found)
      (when r
        [["H1: a 204, a 300 and a redirect past the hop limit are their status errors"
          (fn []
            (doseq [[status body] [[204 nil] [300 "CHOICES"]]]
              (let [[f _] (scripted (fn [_ _ _] (answer status (typed) body)))
                    e (refused #(handle-bytes (h (via f))))]
                (t/is-eq (:code e) "request_status" (str status))
                (t/is-eq (core/err-status e) status "status")))
            (let [[f calls] (scripted (fn [url _ _] (answer 302 (typed ["location" url]) "NOT-THE-FILE")))
                  e (refused #(handle-bytes (h (via f))))]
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
                (t/is-eq (:code (refused #(handle-bytes (h (via f)) {:range rg}))) "binary_truncated" header)))
            (let [[f _] (scripted (fn [_ _ _] (answer 206 (typed ["content-range" "bytes 0-9/1000"] ["content-length" "10"]) (slice HFILE 0 10))))]
              (t/is-true (same? (handle-bytes (h (via f)) {:range {:start 0 :length 10}}) (slice HFILE 0 10)) "the range")))]
         ["H3: a Content-Length not all digits is undeclared; one that does not fit is too large"
          (fn []
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-length" "0x10"]) HFILE)))]
              (t/is-true (same? (handle-bytes (h (via f))) HFILE) "0x10 undeclared"))
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-length" "99999999999999999999"]) HFILE)))]
              (t/is-eq (:code (refused #(handle-bytes (h (via f))))) "binary_too_large" "20 digits"))
            (when (has "stream")
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-length" "99999999999999999999"]) HFILE)))]
                (t/is-eq (:code (refused #(dorun (handle-stream (h (via f)))))) "binary_too_large" "20 digits, streamed"))))]
         ["H4: a body that ends before its declared length is binary_truncated, its cause unseen"
          (fn []
            (let [body (lazy-seq (cons (byte-array 5) (lazy-seq (throw (java.io.IOException. "terminated at /local/x")))))
                  [f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-length" "10"]) body)))
                  e (refused #(handle-bytes (h (via f))))]
              (t/is-eq (:code e) "binary_truncated" (:msg e))
              (t/is-true (str/includes? (:msg e) "The transfer stopped after 5 of 10 bytes.") (:msg e))
              (t/is-false (str/includes? (pr-str e) "/local/x") (pr-str e))))]
         ["H5: a numeric option out of range takes its default; a range past 2^53 is invalid"
          (fn []
            ;; The options' own validation may refuse a value before any call.
            (doseq [bad [-1 1.5 9007199254740992]]
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))
                    built (fn [label opts sdkopts]
                            (try (via f opts sdkopts)
                                 (catch Throwable _
                                   (println (str "binary: H5: " label " " bad " is refused by the options validation"))
                                   nil)))]
                (when-let [c (built "size.max" [["size" (jmap [["max" bad]])] ["idle" bad] ["connect" bad]] [])]
                  (t/is-true (same? (handle-bytes (h c)) HFILE) (str bad)))
                (when-let [c (built "limit.buffer" [] [["limit" (jmap [["buffer" bad]])]])]
                  (t/is-true (same? (handle-bytes (h c)) HFILE) (str "limit.buffer " bad)))))
            (let [[f calls] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))]
              (t/is-eq (:code (refused #(handle-bytes (h (via f)) {:range {:start 9007199254740991 :length 2}}))) "binary_range_invalid" "range")
              (t/is-eq (count @calls) 0 "no request")))]
         ["H6: a digest that does not parse fails closed; of two, the last counts"
          (fn []
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["repr-digest" "sha-256=:not base64!:"]) HFILE)))]
              (t/is-eq (:code (refused #(handle-bytes (h (via f))))) "binary_digest_mismatch" "bad"))
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["repr-digest" (str (sha "sha-256" (.getBytes "x")) ", " (sha "sha-256" HFILE))]) HFILE)))
                  hh (h (via f))]
              (t/is-true (same? (handle-bytes hh) HFILE) "bytes")
              (t/is-eq (get-in (handle-info hh) ["digest" "verified"]) (has "digest") "verified")))]
         ["H7: an error answer to a file point is read to 64 KiB, the rest let go"
          (fn []
            (let [[body seen] (counted 1024 1024)
                  [f _] (scripted (fn [_ _ _] (answer 500 [["content-type" "application/octet-stream"]] body)))
                  e (refused #(handle-bytes (h (via f))))]
              (t/is-eq (core/err-status e) 500 "status")
              (t/is-true (<= (:pulls @seen) 70) (str "pulled " (:pulls @seen)))
              (t/is-true (:closed @seen) "the rest was not let go")))]
         ["H13: the explain record never holds the transfer record"
          (fn []
            (let [canary (str "H13-CANARY-" (apply str (repeat 40 "z")))
                  [f _] (scripted (fn [_ _ _] (answer 200 (typed) canary)))
                  explain (vs/jm)]
              (handle-bytes (h (via f)) nil {"explain" explain})
              (let [shown (vs/getprop explain "fetchdef")]
                (t/is-some shown "no explain record")
                (t/is-false (or (vs/haskey shown "transfer") (vs/haskey shown "reopen")) "the transfer is shown")
                (t/is-false (str/includes? (str (vs/jsonify explain) (pr-str explain)) canary) "the content reached the record"))))]
         ["H16: a refused download releases its body; a stream() is let go by cancel()"
          (fn []
            (let [[body seen] (counted 10 100)
                  [f _] (scripted (fn [_ _ _] (answer 200 [["content-type" "text/html"]] body)))]
              (t/is-eq (:code (refused #(handle-bytes (h (via f))))) "binary_type_unexpected" "type")
              (t/is-true (:closed @seen) "the refused body was not let go")))]
         ["H17: the feature keeps nothing per transfer; a slot's info lives on its entity"
          (fn []
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))
                  c (via f)
                  fa (core/client-track c :_binary)
                  before (set (keys @fa))]
              (dotimes [_ 3] (handle-bytes (h c)))
              (t/is-eq (set (keys @fa)) before "the feature kept something")))]
         ["H20: a supplied fetch is asked not to follow, and its own redirect is refused"
          (fn []
            (let [[f calls] (scripted (fn [_ _ _] (answer 302 (typed ["location" "http://elsewhere.test/f"]) "")))]
              (t/is-eq (:code (refused #(handle-bytes (h (via f))))) "binary_redirect_refused" "302")
              (t/is-eq (vs/getprop (:def (first @calls)) "redirect") "manual" "asked to follow"))
            (doseq [extra [[["redirected" true]] [["url" "http://elsewhere.test/f"]]]]
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed) HFILE extra)))]
                (t/is-eq (:code (refused #(handle-bytes (h (via f))))) "binary_redirect_refused" (pr-str extra)))))]
         ["H22: a progress callback that throws never changes a read"
          (fn []
            (doseq [p [(fn [_] (throw (RuntimeException. "CALLER-CALLBACK"))) (fn [_] (throw (AssertionError. "caller")))]]
              (let [[f calls] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))]
                (t/is-true (same? (handle-bytes (h (via f)) nil {"progress" p}) HFILE) "bytes")
                (t/is-eq (count @calls) 1 "asked again"))))]
         ["H29: a coded answer is never digest-verified; identity listed twice is identity"
          (fn []
            (let [coded (let [o (java.io.ByteArrayOutputStream.)] (with-open [z (java.util.zip.GZIPOutputStream. o)] (.write z HFILE)) (.toByteArray o))
                  digests [["content-digest" (sha "sha-256" coded)] ["repr-digest" (sha "sha-256" coded)]]
                  [f _] (scripted (fn [_ _ _] (answer 200 (apply typed ["content-encoding" "gzip"] digests) HFILE)))
                  hh (h (via f [["identity" false]]))]
              (t/is-true (same? (handle-bytes hh) HFILE) "bytes")
              (t/is-eq (get (handle-info hh) "digest") {"algorithm" "sha-256" "verified" false "reason" "coded"} "info")
              (let [[g _] (scripted (fn [_ _ _] (answer 200 (apply typed ["content-encoding" "gzip"] digests) HFILE)))
                    e (refused #(handle-bytes (h (via g [["identity" false] ["digest" (jmap [["required" true]])]]))))]
                (t/is-eq (:code e) "binary_digest_required" "required")
                (t/is-true (str/includes? (str (:msg e)) (str "(option " (t/path-of "feature.binary.digest.required") ")"))
                           (:msg e))))
            (doseq [listed ["identity, identity" " IDENTITY ,identity"]]
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-encoding" listed] ["repr-digest" (sha "sha-256" HFILE)]) HFILE)))
                    hh (h (via f))]
                (t/is-true (same? (handle-bytes hh) HFILE) listed)
                (t/is-eq (get-in (handle-info hh) ["digest" "verified"]) (has "digest") listed))))]
         ["A11: a slot name is a name, never a key that changes a table; nor is a digest name"
          (fn []
            (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["repr-digest" (str "__proto__=:AAAA:, constructor=x, " (sha "sha-256" HFILE))]) HFILE)))
                  c (via f)
                  [ent hh] (handle-of c r)]
              (handle-bytes hh)
              (t/is-eq (get-in (handle-info hh) ["digest" "verified"]) (has "digest") "verified")
              (doseq [nm ["toString" "__proto__" "constructor" "nope"]]
                (t/is-eq (:code (refused #(handle-info (assoc hh :slot nm :def nil)))) "binary_slot_unknown" nm))))]
         ["A11: an unread body is released"
          (fn []
            (doseq [[status type] [[304 (:media r)] [200 "text/html"] [500 "text/html"]]]
              (let [[body seen] (counted 3 10)
                    [f _] (scripted (fn [_ _ _] (answer status [["content-type" type]] body)))]
                (refused #(handle-bytes (h (via f))))
                (t/is-true (:closed @seen) (str "the body of a " status " was kept")))))]
         ;; The timer cannot stop a supplied fetch, only interrupt it: the answer
         ;; comes after the call gave up, or as it gives up.
         ["H47: an answer that comes once the transfer timer has lapsed is let go"
          (fn []
            (let [let-go (fn [wait]
                           (let [released (atom 0)
                                 [f calls] (quiet (fn [_ _ _]
                                                    (wait)
                                                    (answer 200 (typed) HFILE [["cancel" #(swap! released inc)]])))
                                 ;; A project may start retry for every client: one body serves one attempt.
                                 c (sdk "http://api.test" [["connect" 20]] [["system" (jmap [["fetch" f]])]]
                                        [["retry" (jmap [["active" false]])]])]
                             (t/is-eq (:code (refused #(handle-bytes (h c)))) "timeout" "code")
                             (loop [n 0] (when (and (zero? @released) (< n 100)) (Thread/sleep 10) (recur (inc n))))
                             (Thread/sleep 50)
                             (t/is-eq (count @calls) 1 "one request")
                             @released))
                  got {"after the lapse" (let-go #(let [until (+ (System/currentTimeMillis) 150)]
                                                    (while (< (System/currentTimeMillis) until)
                                                      (try (Thread/sleep 10) (catch InterruptedException _ nil)))))
                       "as the call gives up" (let-go #(try (Thread/sleep 5000) (catch InterruptedException _ nil)))}]
              (when-not (= {"after the lapse" 1 "as the call gives up" 1} got)
                (t/fail! (str "the answers were let go " got " time(s)")))))]
         ["a download is answered while the application holds every worker of the common pool"
          (fn []
            (let [server (HttpServer/create (InetSocketAddress. "127.0.0.1" 0) 0)
                  workers (ForkJoinPool/getCommonPoolParallelism)
                  busy (CountDownLatch. workers)
                  free (CountDownLatch. 1)]
              (.createContext server "/" (reify HttpHandler
                                           (handle [_ ex]
                                             (.add (.getResponseHeaders ^HttpExchange ex) "content-type" (str (:media r)))
                                             (.sendResponseHeaders ^HttpExchange ex 200 (alength ^bytes HFILE))
                                             (.write (.getResponseBody ^HttpExchange ex) ^bytes HFILE)
                                             (.close ^HttpExchange ex))))
              (.start server)
              (dotimes [_ workers]
                (.execute (ForkJoinPool/commonPool) ^Runnable (fn [] (.countDown busy) (.await free))))
              (.await busy)
              (try
                (t/is-true (same? (handle-bytes (h (sdk (str "http://127.0.0.1:" (.getPort (.getAddress server)))
                                                        [["connect" 2000]])))
                                  HFILE)
                           "the file")
                (finally (.countDown free) (.stop server 0)))))]])
      (when (and r (has "stream"))
        [["H42: a stream() that was never read is let go by cancel()"
          (fn []
            (doseq [times [1 2]]
              (let [[body seen] (counted 10 100)
                    [f _] (scripted (fn [_ _ _] (answer 200 (typed) body)))
                    reader (handle-stream (h (via f)))]
                (dotimes [_ times] ((requiring-resolve 'sdk.feature.binary.plugin.stream.stream/cancel) reader))
                (t/is-true (:closed @seen) (str times ": the response of an unread stream was kept")))))]
         ["H19: a slow reader holds the download back"
          (fn []
            (let [[body seen] (counted 64 1024)
                  [f _] (scripted (fn [_ _ _] (answer 200 (typed) body)))
                  reader (handle-stream (h (via f)))]
              (t/is-eq (count (take 3 reader)) 3 "taken")
              (t/is-true (<= (:pulls @seen) 6) (str "pulled " (:pulls @seen)))))]
         ["A6: a stream() that fails while it is read is the SDK's error, with its prefix"
          (fn []
            (when (has "digest")
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["repr-digest" (sha "sha-256" (.getBytes "other"))]) HFILE)))
                    e (refused #(dorun (handle-stream (h (via f)))))]
                (t/is-eq (:code e) "binary_digest_mismatch" (:msg e))
                (t/is-true (re-find #"^\w+SDK: \w+: The file does not match" (:msg e)) (:msg e)))))]
         ["A6: a stream() is recorded as handed over, with no byte count"
          (fn []
            (when (let [fcfg (vs/getprop (config/shared-config) "feature")]
                    (and (some? (vs/getprop fcfg "metrics")) (some? (vs/getprop fcfg "audit"))))
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-length" (str (alength HFILE))]) HFILE)))
                    c (client/make-sdk (t/at-path (jmap [["base" "http://api.test"] ["auth" (jmap [["active" false]])] ["system" (jmap [["fetch" f]])]
                                                         ["feature" (jmap [["binary" (jmap [["active" true]])] ["metrics" (jmap [["active" true]])]
                                                                           ["audit" (jmap [["active" true]])]])]])))
                    hh (h c)
                    track (fn [k] (or (core/client-track c k) (core/client-track c (keyword k))))
                    last-rec (fn [] (let [^java.util.List recs (vs/getprop (track "_audit") "records")] (.get recs (dec (.size recs)))))]
                (t/is-eq (reduce + (map alength (handle-stream hh))) (alength HFILE) "streamed")
                (t/is-nil (vs/getprop (vs/getprop (track "_metrics") "total") "bytes") "a streamed transfer counted bytes")
                (t/is-eq (vs/getprop (last-rec) "streamed") true "streamed mark")
                (t/is-false (vs/haskey (last-rec) "bytes") "bytes on a stream")
                (handle-bytes hh)
                (t/is-eq (vs/getprop (vs/getprop (vs/getprop (track "_metrics") "total") "bytes") "read") (alength HFILE) "read bytes")
                (t/is-eq (vs/getprop (last-rec) "bytes") (alength HFILE) "audit bytes"))))]])
      (when (and r (has "fs"))
        [["H1: a 304 to a conditional save leaves the file and creates nothing"
          (fn []
            (let [d (htmp) file (str d "/keep.wav")]
              (write-file file (.getBytes "PRECIOUS-LOCAL-COPY"))
              (let [[f _] (scripted (fn [_ _ _] (answer 304 (typed ["etag" "\"v1\""]))))
                    e (refused #(handle-save (h (via f)) file {:overwrite true :ifNoneMatch "\"v1\""}))]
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
                      e (refused #(handle-save (h (via f)) file nil {"explain" explain}))
                      text (str (:msg e) (pr-str e) (vs/jsonify explain))]
                  (t/is-eq (:code e) "binary_path_refused" (:msg e))
                  (t/is-eq (count @calls) 0 "a request was made")
                  (t/is-false (or (str/includes? text d) (str/includes? text secret)) text)))))]
         ["H9: a special file is never a destination, nor a source"
          (fn []
            (let [d (htmp) fifo (str d "/pipe")]
              (if (mkfifo fifo)
                (let [[f calls] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))]
                  (t/is-eq (:code (refused #(handle-save (h (via f)) fifo {:overwrite true}))) "binary_path_refused" "fifo")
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
                (handle-save-into (h (via f)) d)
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
              (handle-save (h (via f)) (str d "/p.wav") nil {"progress" (fn [_] (throw (RuntimeException. "caller")))})
              (t/is-eq (ls d) ["p.wav"] "saved"))
            (let [d (htmp)
                  body (lazy-seq (cons (slice HFILE 0 100) (lazy-seq (throw (java.io.IOException. "cut")))))
                  [f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-length" (str (alength HFILE))]) body)))]
              (refused #(handle-save (h (via f)) (str d "/p.wav")))
              (t/is-eq (ls d) [] "a partial was left")))]
         ["H12: the partial is owner-only from its creation"
          (fn []
            (let [d (htmp) seen (atom [])
                  [f _] (scripted (fn [_ _ _] (answer 200 (typed) [HFILE HFILE])))]
              (handle-save (h (via f)) (str d "/o.wav") nil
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
              (handle-save hh file nil {"progress" (fn [_] (swap! seen conj (get (handle-info hh) "status")) (throw (RuntimeException. "caller")))})
              (t/is-eq (count @calls) 1 "asked again")
              (t/is-eq (last @seen) 200 "the final report came before the record")
              (t/is-eq (ls d) ["g.bin"] "files")))]
         ["H27: a name the server gives never replaces a file, whatever overwrite says"
          (fn []
            (let [d (htmp)]
              (write-file (str d "/keep-me.cfg") (.getBytes "LOCAL"))
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed ["content-disposition" "attachment; filename=\"keep-me.cfg\""]) HFILE)))
                    e (refused #(handle-save-into (h (via f)) d {:overwrite true :name "mine.bin"}))]
                (t/is-eq (:code e) "binary_exists" (:msg e))
                (t/is-true (and (str/includes? (:msg e) "keep-me.cfg") (str/includes? (:msg e) "server")) (:msg e))
                (t/is-false (str/includes? (:msg e) d) (:msg e))
                (t/is-eq (slurp (str d "/keep-me.cfg")) "LOCAL" "kept"))
              (write-file (str d "/mine.bin") (.getBytes "OLD"))
              (let [[f _] (scripted (fn [_ _ _] (answer 200 (typed) HFILE)))]
                (handle-save-into (h (via f)) d {:overwrite true :name "mine.bin"})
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
                      e (refused #(handle-save (h (sdk (str "http://127.0.0.1:" (.getPort (.getAddress server))))) (str d "/s.wav") nil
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
              (handle-put hh (byte-array 300) nil {"progress" (fn [_] (throw (RuntimeException. "caller")))})
              (t/is-eq (get (handle-info hh) "size") 300 "size")
              (when (has "stream")
                (handle-put hh (client/binary-stream c [(byte-array 400)] {:size 400}) nil {"progress" (fn [_] (throw (RuntimeException. "caller")))})
                (t/is-eq (get (handle-info hh) "size") 400 "stream size"))))]])
      (when (and w (has "fs"))
        [["H8: a path source removed after it was made fails naming no path"
          (fn []
            (let [d (htmp) src (str d "/secret-source-name.wav")
                  [f _] (scripted ok-json)
                  c (via f)]
              (write-file src HFILE)
              (let [source (client/binary-path c src)]
                (.delete (io/file src))
                (let [e (refused #(handle-put (h c w) source))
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
                (Thread/sleep 20)
                (write-file (str src ".new") (byte-array (alength HFILE) (byte 1)))
                (.renameTo (io/file (str src ".new")) (io/file src))
                (t/is-eq (:code (refused #(handle-put (h c w) same))) "binary_source_refused" "another file"))
              (let [fifo (client/binary-path c src)]
                (.delete (io/file src))
                (if (mkfifo src)
                  (let [began (System/currentTimeMillis)]
                    (t/is-eq (:code (refused #(handle-put (h c w) fifo))) "binary_source_refused" "fifo")
                    (t/is-true (< (- (System/currentTimeMillis) began) 5000) "the open blocked"))
                  (println "binary: H37 has no FIFO on this platform")))))]
         ["an empty file that has grown when it is sent again is refused"
          (fn []
            (let [src (str (htmp) "/late.bin")
                  asked (atom 0)
                  c (via (fn [_ _]
                           (swap! asked inc)
                           (write-file src (.getBytes "late" "UTF-8"))
                           [(answer 307 [["location" "/moved"]]) nil]))]
              (write-file src (byte-array 0))
              (let [source (client/binary-path c src)]
                (t/is-eq (:code (refused #(handle-put (h c w) source))) "binary_source_refused" "code")
                (t/is-eq @asked 1 "requests"))))]])
      (when (and w (has "stream"))
        [["a stream source declaring more bytes than it yields, or fewer, is refused"
          (fn []
            (doseq [size [10 3]]
              (let [[f _] (scripted ok-json) c (via f)]
                (t/is-eq (:code (refused #(handle-put (h c w) (client/binary-stream c [(byte-array 5)] {:size size})))) "binary_source_refused" (str size)))))]
         ["a stream that declares no bytes and gives some sends nothing"
          (fn []
            (let [asked (atom 0)
                  c (via (fn [_ _] (swap! asked inc) [(json-answer 200 "{}") nil]))]
              (t/is-eq (:code (refused #(handle-put (h c w) (client/binary-stream c [(byte-array 3)] {:size 0})))) "binary_source_refused" "code")
              (t/is-eq @asked 0 "requests")))]
         ;; A program ends with the last of its threads that is no daemon.
         ["a transfer keeps no program alive"
          (fn []
            (let [daemons (atom #{})
                  on (fn [what] (swap! daemons conj [what (.isDaemon (Thread/currentThread))]))
                  in (proxy [java.io.InputStream] []
                       (read ([] (on :read) -1) ([b] (on :read) -1) ([b off len] (on :read) -1)))
                  c (via (fn [_ _] (on :sent) [(json-answer 200 "{}") nil]))]
              (handle-put (h c w) (client/binary-stream c in {:size 0}))
              (t/is-eq @daemons #{[:read true] [:sent true]} "the threads that ran it")))]
         ["a call given up on as its stream stalls ends at once"
          (fn []
            (let [[f calls] (scripted ok-json) c (via f)]
              (ends-at-once #(handle-put (h c w) (client/binary-stream c (stalled) {:size 0}) nil %))
              (t/is-eq (count @calls) 0 "requests")))]
         ["a stream longer than it declares gives no request the whole of that length"
          (fn []
            (let [got (atom 0)
                  c (via (fn [_ fetchdef]
                           (let [in ^java.io.InputStream (vs/getprop fetchdef "body") buf (byte-array 8)]
                             (loop []
                               (let [n (.read in buf)]
                                 (when-not (neg? n) (swap! got + n) (recur))))
                             [(json-answer 200 "{}") nil])))
                  e (refused #(handle-put (h c w) (client/binary-stream c [(byte-array 3) (byte-array 2)] {:size 3})))]
              (t/is-eq (:code e) "binary_source_refused" "code")
              (t/is-true (< @got 3) (str @got " of the 3 bytes went"))))]
         ["a source that fills one buffer again for each piece has every piece sent as it was given"
          (fn []
            (doseq [opts [{:size 3000} {}]]
              (let [piece (byte-array 1000)
                    fill (fn [n] (java.util.Arrays/fill piece (byte n)) piece)
                    refill (fn refill [n] (lazy-seq (if (<= n 3) (cons (fill n) (refill (inc n))) (do (fill 0) nil))))
                    got (atom nil)
                    c (via (fn [_ fetchdef]
                             (reset! got (.readAllBytes ^java.io.InputStream (vs/getprop fetchdef "body")))
                             [(json-answer 200 "{}") nil]))]
                (handle-put (h c w) (client/binary-stream c (refill 1) opts))
                (t/is-true (same? @got (byte-array (mapcat #(repeat 1000 (byte %)) [1 2 3]))) (str opts)))))]
         ["H15: an upload answered early releases its stream source"
          (fn []
            (let [closed (atom false)
                  in (proxy [java.io.InputStream] []
                       (read ([] 0) ([b] (alength ^bytes b)) ([b off len] len))
                       (close [] (reset! closed true)))
                  [f _] (quiet (fn [_ _ _] (json-answer 413 "{}")))
                  c (via f)]
              (refused #(handle-put (h c w) (client/binary-stream c in)))
              (t/is-true @closed "the caller's stream was not let go")))]
         ["a read that lands after its call has ended is not reported"
          (fn []
            (let [asked (promise)
                  land (promise)
                  reads (atom 0)
                  held (proxy [java.io.InputStream] []
                         (read ([] (throw (UnsupportedOperationException.)))
                           ([b] (.read ^java.io.InputStream this b 0 (alength ^bytes b)))
                           ([b off len]
                            (when (= 2 (swap! reads inc))
                              (deliver asked true)
                              (deref land 30000 nil))
                            (min (long len) 1024))))
                  reading (atom nil)
                  [f _] (quiet (fn [_ def _]
                                 (let [^java.io.InputStream b (vs/getprop def "body")]
                                   (reset! reading (future (try (.readNBytes b 2048) (catch Throwable _ nil)))))
                                 (deref asked 30000 nil)
                                 (json-answer 413 "{}")))
                  c (via f)
                  reports (atom 0)
                  e (refused #(handle-put (h c w) (client/binary-stream c held) nil
                                          {"progress" (fn [_] (swap! reports inc))}))
                  during @reports]
              (t/is-eq (:status e) 413 "status")
              ;; Reports come at most ten a second.
              (Thread/sleep 150)
              (deliver land true)
              (deref @reading 30000 nil)
              (t/is-eq [during @reports] [1 1] "reports")))]
         ["H19: a slow transport holds the upload back"
          (fn []
            (let [made (atom 0)
                  [f _] (quiet (fn [_ def _]
                                    (let [b (vs/getprop def "body")]
                                      (when (instance? java.io.InputStream b) (.read ^java.io.InputStream b (byte-array 2048))))
                                    (json-answer 413 "{}")))
                  c (via f)]
              (refused #(handle-put (h c w) (client/binary-stream c (repeatedly (fn [] (swap! made inc) (byte-array 1024))))))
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
(defn- feature-on? [nm] (some? (vs/getprop (vs/getprop (config/shared-config) "feature") nm)))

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
                    e (refused #(handle-pipe (h (sdk (str (base) "/early"))) (fn [^bytes c] (swap! took + (alength c)) (Thread/sleep 15))))]
                (t/is-eq (:code e) "binary_truncated" (:msg e))
                (t/is-true (< @took BIG) (str "took " @took))))]
           ;; Each reader waits once, half as long again as the limit; the
           ;; three run side by side.
           ["H30: the idle limit times the network, not a reader that waits"
            (fn []
              (let [opts [["idle" 1000]]
                    wait 1500
                    streamed #(reduce + (map-indexed (fn [i ^bytes c] (when (zero? i) (Thread/sleep wait)) (alength c))
                                                     (handle-stream (h (sdk (str (base) "/flood") opts)))))
                    piped #(let [n (atom 0)]
                             (handle-pipe (h (sdk (str (base) "/flood") opts))
                                          (fn [^bytes c] (when (zero? @n) (Thread/sleep wait)) (swap! n + (alength c))))
                             @n)
                    unread #(let [reader (handle-stream (h (sdk (str (base) "/flood") opts)))]
                              (Thread/sleep wait)
                              (reduce + (map alength reader)))
                    [s p u] (mapv deref (mapv future-call [streamed piped unread]))]
                (t/is-eq s CUT "stream")
                (t/is-eq p CUT "pipe")
                (t/is-eq u CUT "unread")))]])
        (when (and r (has "fs"))
          [["H23: a body closed early fails a save and leaves nothing behind"
            (fn []
              (let [d (htmp)
                    e (refused #(handle-save (h (sdk (str (base) "/early"))) (str d "/early.bin")))]
                (t/is-eq (:code e) "binary_truncated" (:msg e))
                (t/is-eq (ls d) [] "files")))]])
        (when (and r (has "fs") (has "resume"))
          [["H23: a body closed early is asked again from where it stopped, and completes"
            (fn []
              (reset! early-asked [])
              (let [f (str (htmp) "/resumed.bin")
                    whole (let [b (byte-array BIG)] (dotimes [i BIG] (aset-byte b i (unchecked-byte (+ (* i 13) 5)))) b)]
                (handle-save (h (sdk (str (base) "/resumable"))) f)
                (t/is-eq (count @early-asked) 2 (pr-str @early-asked))
                (t/is-eq (first @early-asked) "" "the first request asked a range")
                (t/is-true (< 0 (Long/parseLong (second @early-asked)) (inc CUT)) (pr-str @early-asked))
                (t/is-eq (sha "sha-256" (java.nio.file.Files/readAllBytes (.toPath (io/file f)))) (sha "sha-256" whole) "the file")))]])
        (when (and r (feature-on? "netsim"))
          [["H38: a simulated body fault touches a transfer and nothing else"
            (fn []
              (let [[f _] (scripted (fn [url _ _] (if (str/ends-with? url "/ping") (json-answer 200 "{\"x\":\"whole\"}")
                                                      (answer 200 (typed ["content-length" (str (alength HFILE))]) HFILE))))
                    c (client/make-sdk (t/at-path (jmap [["base" "http://api.test"] ["auth" (jmap [["active" false]])] ["system" (jmap [["fetch" f]])]
                                                         ["feature" (jmap [["binary" (jmap [["active" true]])]
                                                                           ["netsim" (jmap [["active" true]
                                                                                            ["body" (jmap [["cut" (jmap [["after" 10]])]
                                                                                                           ["corrupt" (jmap [["at" 2]])]])]])]])]])))
                    res (client/direct c (jmap [["path" "/ping"]]))]
                (t/is-eq (vs/getprop res "ok") true "the JSON call")
                (t/is-eq (vs/getprop (vs/getprop res "data") "x") "whole" "the JSON call's data")
                (t/is-eq (:code (refused #(handle-bytes (h c)))) "binary_truncated" "the first read")
                (t/is-true (same? (handle-bytes (h c)) HFILE) "the next read")))]])
        (when r
          [["H28: a suffix range is answered whole, or refused"
            (fn []
              (let [[f _] (scripted (fn [_ _ _] (answer 206 (typed ["content-range" "bytes 998-999/1000"] ["content-length" "2"]) "ab")))]
                (t/is-eq (:code (refused #(handle-bytes (h (via f)) {:range {:last 100}}))) "binary_truncated" "short"))
              (let [part (slice HFILE 0 70)
                    [f _] (scripted (fn [_ _ _] (answer 206 (typed ["content-range" "bytes 0-69/70"] ["content-length" "70"]) part)))]
                (t/is-true (same? (handle-bytes (h (via f)) {:range {:last 100}}) part) "whole")))]
           ["A11: a redirect's body is released, followed or refused"
            (fn []
              (let [released (atom [])
                    body (fn [nm] (proxy [java.io.InputStream] [] (read ([] -1) ([b] -1) ([b o l] -1)) (close [] (swap! released conj nm))))
                    [f _] (scripted (fn [url _ _] (if (str/ends-with? url "/g") (answer 200 (typed) HFILE)
                                                      (answer 302 [["location" "/g"]] (body "hop")))))]
                (t/is-true (same? (handle-bytes (h (via f))) HFILE) "followed")
                (let [[g _] (scripted (fn [_ _ _] (answer 302 [["location" "http://elsewhere.test/f"]] (body "away"))))]
                  (t/is-eq (:code (refused #(handle-bytes (h (via g))))) "binary_redirect_refused" "refused"))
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

;; ---- the arguments of a handle's call ----------------------------------------
;;
;; Each call through a slot's handle takes the query, header and cookie
;; arguments of its endpoint from the entity's match. The fetch is scripted,
;; and each request is read for the arguments it carries.

(def ^:private KINDS ["query" "header" "cookie"])

;; Headers that state a transfer's length, range or condition.
(def ^:private TRANSFER-HEADERS
  #{"accept-encoding" "content-length" "if-match" "if-none-match" "if-range" "range"})

;; Headers that the client, a transfer, or a feature that is on, sends by itself.
(def ^:private SET-HEADERS
  (let [own (vs/getprop (vs/getprop (config/shared-config) "options") "headers")]
    (into (conj TRANSFER-HEADERS "accept" "content-digest" "content-type" "cookie" "idempotency-key" "repr-digest"
                "traceparent" "user-agent" "x-client-id" "x-request-id" "x-span-id" "x-trace-id")
          (map core/lower (if (vs/ismap own) (vs/keysof own) [])))))

(def ^:private ARG-FILE (.getBytes (str "FILE-" (apply str (repeat 995 "z"))) "UTF-8"))

(defn- entity-points [ename opname]
  (let [points (vs/getprop (vs/getprop (vs/getpath (config/shared-config) (str "entity." ename)) "op") opname)
        points (vs/getprop points "points")]
    (if (vs/islist points) (vec points) [])))

(defn- exist-of [point] (set (named (vs/getprop (vs/getprop point "select") "exist"))))

(defn- cased [kind nm] (if (= "header" kind) (core/lower nm) nm))

(defn- every-arg [point] (mapcat #(core/declared-args point %) (cons "params" KINDS)))

(defn- wire-of [arg] (or (not-empty (vs/getprop arg "orig")) (vs/getprop arg "name")))

;; Whether a call reaches a slot's endpoint without a transfer header, for which the
;; suite has no value: else it is left out, by name. A call reaches its operation's
;; only endpoint, and the only one without an action, whatever it lacks.
(defn- reached? [{:keys [entity op slot point]}]
  (let [unnamed? #(nil? (vs/getprop (vs/getprop % "select") "$action"))
        rivals (filter #(or (not= "" slot) (unnamed? %)) (entity-points entity op))
        wire (when (< 1 (count rivals))
               (first (for [arg (core/declared-args point "header")
                            :when (and (contains? (exist-of point) (vs/getprop arg "name"))
                                       (TRANSFER-HEADERS (cased "header" (wire-of arg))))]
                        (wire-of arg))))]
    (when wire
      (println (str "binary: " entity "." op (when (not= "" slot) (str ":" slot))
                    " left out, its endpoint requires " wire)))
    (nil? wire)))

;; What a slot's entity holds: what the endpoint requires, less each transfer header, and
;; less any other header sent by itself where the endpoint is its operation's only one.
(defn- held-by [{:keys [entity op point] :as slot}]
  (let [sent (if (= 1 (count (entity-points entity op))) SET-HEADERS TRANSFER-HEADERS)
        gone (set (for [arg (core/declared-args point "header") :when (sent (cased "header" (wire-of arg)))]
                    (vs/getprop arg "name")))]
    (filterv (fn [[nm _]] (not (contains? gone nm))) (params slot))))

;; A value of its own for the nth argument, where its type is a plain one.
(defn- plain-value [arg n]
  (case (str/replace (str (vs/getprop arg "type")) #"[^A-Z]" "")
    ("STRING" "ANY") (str "a" n)
    ("INTEGER" "NUMBER") (+ 10 n)
    "BOOLEAN" true
    nil))

;; The arguments an endpoint takes outside its path that hold one plain value,
;; each by a name no other one has.
(defn- slot-args [point]
  (let [times (frequencies (map #(vs/getprop % "name") (every-arg point)))]
    (reduce (fn [out [kind arg]]
              (let [nm (vs/getprop arg "name")
                    wire (wire-of arg)
                    value (plain-value arg (count out))]
                (if (or (nil? value) (not= 1 (get times nm)) (and (= "header" kind) (SET-HEADERS (cased kind wire))))
                  out
                  (conj out {:kind kind :name nm :wire wire :value value :needed (contains? (exist-of point) nm)}))))
            []
            (for [kind KINDS arg (core/declared-args point kind)] [kind arg]))))

;; The arguments, those of these kinds each with another value.
(defn- changed-args [given kinds]
  (mapv (fn [arg]
          (if (some #{(:kind arg)} kinds)
            (update arg :value #(cond (string? %) (str % "x") (number? %) (+ 100 %) :else %))
            arg))
        given))

(defn- arg-pairs [given] (mapv (juxt :name :value) given))

(defn- sent-pairs [text between]
  (let [decoded (fn [^String s] (java.net.URLDecoder/decode s "UTF-8"))]
    (vec (for [pair (str/split (str text) between)
               :let [[nm value] (str/split (str/trim pair) #"=" 2)]
               :when (some? value)]
           [(decoded nm) (decoded value)]))))

;; What a request carries under any name of these arguments, and what it is to.
(defn- carried-args [url fetchdef given]
  (let [headers (vs/getprop fetchdef "headers")
        pairs {"query" (sent-pairs (second (str/split url #"\?" 2)) #"&")
               "header" (mapv (fn [k] [k (str (vs/getprop headers k))]) (vs/keysof headers))
               "cookie" (sent-pairs (core/header-value headers "cookie") #";")}]
    (vec (sort (for [kind KINDS
                     [nm value] (get pairs kind)
                     :let [at (cased kind nm)]
                     :when (and (not (and (= "header" kind) (SET-HEADERS at)))
                                (some (fn [arg] (some #(= at (cased kind %)) [(:name arg) (:wire arg)])) given))]
                 (str kind " " at "=" value))))))

(defn- expected-args [given]
  (vec (sort (map (fn [{:keys [kind wire value]}] (str kind " " (cased kind wire) "=" value)) given))))

;; A slot's file, whole or the range asked for, cut short at each of `cuts` in turn.
(defn- arg-file [slot cuts]
  (let [left (atom cuts)
        size (alength ^bytes ARG-FILE)]
    (fn [_ fetchdef _]
      (let [[_ a b] (re-matches #"bytes=(\d+)-(\d*)" (core/header-value (vs/getprop fetchdef "headers") "range"))
            start (if a (Long/parseLong a) 0)
            end (if (not-empty b) (Long/parseLong b) (dec size))
            body (slice ARG-FILE start (- (inc end) start))
            cut (first @left)]
        (swap! left rest)
        (answer (if a 206 200)
                (cond-> [["content-type" (or (:media slot) "application/octet-stream")] ["etag" ETAG]
                         ["content-length" (str (alength body))]]
                  a (conj ["content-range" (str "bytes " start "-" end "/" size)]))
                (if cut (slice body 0 cut) body))))))

;; A slot's handle on an entity that holds `held` alone: the entity, the
;; handle, a call through it, and a check of what each request carried. A read
;; is cut short at each of `cuts` in turn, or answered by a `record`.
(defn- arg-call [slot given held & {:keys [cuts record opts defaults features]}]
  (let [reads (= "load" (:op slot))
        [fetch calls] (scripted (if (and reads (not record)) (arg-file slot cuts) ok-json))
        sdkopts (cond-> [["system" (jmap [["fetch" fetch]])]] defaults (conj ["params" (jmap defaults)]))
        [ent h] (handle-of (sdk "http://api.test" opts sdkopts features) slot held)]
    {:ent ent
     :h h
     :send (fn [& [ctrl]] (if reads (handle-bytes h nil ctrl) (handle-put h (binary/bytes ARG-FILE) nil ctrl)))
     :carried (fn [& want]
                (t/is-eq (mapv #(carried-args (:url %) (:def %) given) @calls) (mapv expected-args want)
                         "what the requests carried"))}))

(defn- argument-cases [has slot]
  (let [{:keys [entity op point]} slot
        action (fn [p] (or (vs/getprop (vs/getprop p "select") "$action") ""))
        points (entity-points entity op)
        all (if (= 1 (count (filter #(= (:slot slot) (action %)) points))) (slot-args point) [])
        of-kind (fn [kind] (filterv #(= kind (:kind %)) all))
        ;; The client's params are strings and numbers.
        query (filterv #(not (true? (:value %))) (of-kind "query"))
        reads (= "load" op)
        needed (filterv :needed all)
        names (set (map #(vs/getprop % "name") (every-arg point)))
        renamed (filterv #(not (contains? names (:wire %))) all)
        own-load (first (remove #(or (not= "" (action %)) (true? (vs/getprop (vs/getprop % "response") "binary")))
                                (entity-points entity "load")))
        shared (filterv (fn [arg]
                          (and (not (contains? (exist-of own-load) (:name arg)))
                               (some #(= (:name arg) (vs/getprop % "name")) (core/declared-args own-load (:kind arg)))))
                        all)
        ;; What every call gives, each a value of its type where that is a plain one.
        plain (let [held (into {} (held-by slot))]
                (for [arg (every-arg point) :when (contains? held (vs/getprop arg "name"))]
                  [(vs/getprop arg "name") (plain-value arg 0)]))
        matching (fn [given] (jmap (concat (held-by slot) (arg-pairs given))))
        without (fn [gone]
                  (let [match (matching all)]
                    (doseq [arg gone] (.remove ^java.util.Map match (:name arg)))
                    match))
        call (partial arg-call slot all)
        add (fn [nm f] [(str entity "." op ":" (if (= "" (:slot slot)) "(unnamed)" (:slot slot)) ": " nm) f])]
    (when (seq all)
      (remove
       nil?
       [(add "each argument the match holds is sent once, by its own name"
             (fn []
               (let [{:keys [h send carried]} (call (matching all))]
                 (send)
                 (when reads
                   (handle-bytes h {:range {:start 0 :length 5}})
                   (when (has "stream") (dorun (handle-stream h))))
                 (apply carried (repeat (cond (not reads) 1 (has "stream") 3 :else 2) all)))))
        (add "an argument the match leaves out is not sent"
             (fn []
               (let [{:keys [send carried]} (call (matching needed))]
                 (send)
                 (carried needed))))
        (when (seq renamed)
          (add "the match may hold an argument by the name it is sent under"
               (fn []
                 (let [match (without renamed)
                       _ (doseq [arg renamed] (.put ^java.util.Map match (:wire arg) (:value arg)))
                       {:keys [send carried]} (call match)]
                   (send)
                   (carried all)))))
        (add "a call leaves the match as it was, and the next one sends what it then holds"
             (fn []
               (let [others (changed-args all KINDS)
                     {:keys [ent send carried]} (call (matching all))]
                 (send)
                 (send)
                 (t/is-deep ((:match-get ent)) (matching all) "the match")
                 ((:match-set ent) (matching others))
                 (send)
                 (carried all all others))))
        (when-let [header (first (of-kind "header"))]
          (add "a header the call passes itself is sent instead"
               (fn []
                 (let [{:keys [send carried]} (call (matching all))]
                   (send {"headers" (vs/jm (:wire header) "own")})
                   (carried (mapv #(if (= header %) (assoc % :value "own") %) all))))))
        (when (seq query)
          (add "the match comes before the client's params, which give what it lacks"
               (fn []
                 (let [{:keys [ent send carried]}
                       (call (matching all) :defaults (arg-pairs (changed-args query KINDS)))]
                   (send)
                   ((:match-set ent) (without query))
                   (send)
                   (carried all (changed-args all ["query"]))))))
        ;; An operation's only endpoint is taken whatever the match lacks.
        (when (and (seq needed) (not= "" (:slot slot)) (< 1 (count points)))
          (add "a required argument the match lacks stops the call before a request"
               (fn []
                 (let [{:keys [send carried]} (call (without [(last needed)]))]
                   (t/is-eq (:code (refused send)) "point_no_match" "code")
                   (carried)))))
        (when (seq shared)
          (add "the entity's own load takes them from its call alone"
               (fn []
                 (let [{:keys [ent carried]} (arg-call slot shared (matching all) :record true)]
                   (doseq [given [[] shared]]
                     ((ens entity "load") ent (jmap (concat (map #(vector % "p1") (args own-load)) (arg-pairs given))) nil))
                   (carried [] shared)))))
        (when (and (feature-on? "validate") (every? (comp some? second) plain))
          (add "validate passes what the match holds, strict or not"
               (fn []
                 (let [held (jmap (concat (held-by slot) plain (arg-pairs all)))]
                   (doseq [strict [false true]]
                     (let [{:keys [send carried]}
                           (call held :features [["validate" (vs/jm "active" true "strict" strict)]])]
                       (send)
                       (carried all)))))))
        (when (and reads (has "fs") (has "resume"))
          (add "a save that is resumed sends them on each request, from a kept token too"
               (fn []
                 (let [path (str (tmpdir) "/args.bin")
                       saved (fn [at opts]
                               (handle-save (:h at) path opts)
                               (t/is-true (same? (java.nio.file.Files/readAllBytes (.toPath (io/file path))) ARG-FILE) "the saved file")
                               (.delete (io/file path)))
                       whole (call (matching all) :cuts [400])
                       broken (call (matching all) :cuts [400] :opts [["attempts" 1]])
                       next-call (call (matching all))]
                   (saved whole nil)
                   ((:carried whole) all all)
                   (let [token (:resume (refused #(handle-save (:h broken) path {:keepPartial true})))]
                     (t/is-some token "a token on the error")
                     (saved next-call {:resume token})
                     ((:carried next-call) all))))))]))))

(defn- run-arguments [rec has found]
  (let [cases (mapcat #(argument-cases has %) (concat (:read found) (:write found)))]
    (if (empty? cases)
      (lacking "arguments" "this SDK declares no binary slot that takes an argument outside its path")
      (run-block-cases rec "arguments" "this SDK has a slot whose endpoint takes an argument" cases))))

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
              (recur (if (pos? i) (assoc headers (core/lower (subs l 0 i)) (str/trim (subs l (inc i)))) headers)))))))))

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
                (let [[status headers body cut sized]
                      (locking lock
                        (let [n (count (swap! gets conj req))
                              _ (when (and (:retag-after @plan) (< (:retag-after @plan) n)) (swap! plan assoc :version 2))
                              {:keys [cuts weak norange lie unsized short-range star-short nodigest] v :version} @plan
                              _ (swap! plan update :cuts #(vec (rest %)))
                              body (version v)
                              tag (str (when weak "W/") "\"r" v "\"")
                              rng (re-matches #"bytes=(\d+)-(\d*)" (str (get req "range")))
                              if-range (get req "if-range")
                              honour (and rng (not norange) (or (nil? if-range) (= if-range tag)))
                              partial? (or honour (and lie rng))
                              ;; A star answer is sent once.
                              star (when partial? star-short)
                              _ (when star (swap! plan assoc :star-short nil))
                              base (cond-> [["content-type" media] ["etag" tag] ["accept-ranges" "bytes"]]
                                     (not nodigest) (conj ["repr-digest" (sha "sha-256" body)]))]
                          (if partial?
                            (let [a (Long/parseLong (nth rng 1))
                                  b (- (if (= "" (nth rng 2)) (dec SIZE) (Long/parseLong (nth rng 2))) (or short-range 0))
                                  part (java.util.Arrays/copyOfRange body (int a) (int (inc b)))]
                              [206 (conj base ["content-range" (str "bytes " a "-" b "/" (if star "*" SIZE))])
                               (if star (java.util.Arrays/copyOf part (int (- (alength part) star))) part)
                               (first cuts) (nil? star)])
                            [200 base body (first cuts) (not unsized)])))
                      o (.getOutputStream ^java.net.Socket s)
                      ;; An answer of no declared length is chunked, so a cut
                      ;; inside it is not read as its end.
                      open (if sized "" (str (Integer/toHexString (alength ^bytes body)) "\r\n"))]
                  (.write o (.getBytes (str "HTTP/1.1 " status (if (= 206 status) " Partial Content" " OK") "\r\n"
                                            (apply str (for [[k v] headers] (str k ": " v "\r\n")))
                                            (if sized (str "content-length: " (alength ^bytes body)) "transfer-encoding: chunked")
                                            "\r\nconnection: close\r\n\r\n" open) "ISO-8859-1"))
                  (if (nil? cut)
                    (do (.write o ^bytes body)
                        (when-not sized (.write o (.getBytes "\r\n0\r\n\r\n" "ISO-8859-1"))))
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
               (handle-save (h (client)) f nil {"progress" #(swap! seen conj %)})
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
               (handle-save (h (client)) f)
               (t/is-true (same? (read-file f) (version 1)) "the file")
               (t/is-eq (count @gets) 4 "requests")
               (t/is-eq (mapv range-of [1 2 3]) ["bytes=500-69999" "bytes=20500-69999" "bytes=29500-69999"] "ranges")))]
          ["a server that ignores the range restarts the file from zero, and says so"
           (fn []
             (swap! plan assoc :cuts [4000] :norange true)
             (let [f (file-in (htmp)) seen (atom [])]
               (handle-save (h (client)) f nil {"progress" #(swap! seen conj %)})
               (t/is-true (same? (read-file f) (version 1)) "the file")
               (t/is-eq (get (last @seen) "restarted") true "restarted")))]
          ["a file that changes between attempts is never joined: it restarts whole"
           (fn []
             (swap! plan assoc :cuts [30000] :retag-after 1)
             (let [f (file-in (htmp))]
               (handle-save (h (client)) f)
               (t/is-true (same? (read-file f) (version 2)) "the file")
               (t/is-eq (get (nth @gets 1) "if-range") "\"r1\"" "if-range")))]
          ["with restart: false a changed file fails binary_changed, and leaves nothing"
           (fn []
             (swap! plan assoc :cuts [30000] :retag-after 1)
             (let [d (htmp)]
               (t/is-eq (:code (refused #(handle-save (h (client [["restart" false]])) (file-in d)))) "binary_changed" "code")
               (t/is-eq (ls d) [] "files")))]
          ["a server that answers a resume with another version is refused"
           (fn []
             (swap! plan assoc :cuts [30000] :retag-after 1 :lie true)
             (let [d (htmp)]
               (t/is-eq (:code (refused #(handle-save (h (client)) (file-in d)))) "binary_truncated" "code")
               (t/is-eq (ls d) [] "files")))]
          ["a cut body of no declared length takes its length from the resume"
           (fn []
             (swap! plan assoc :cuts [1000] :unsized true)
             (let [f (file-in (htmp)) seen (atom [])]
               (handle-save (h (client)) f nil {"progress" #(swap! seen conj %)})
               (t/is-true (same? (read-file f) (version 1)) "the file")
               (t/is-eq (range-of 1) "bytes=1000-" "range")
               (t/is-eq (get (last @seen) "total") SIZE "total")))]
          ["a resume of no declared length that stops short of the file is refused"
           (fn []
             (swap! plan assoc :cuts [1000] :unsized true :short-range 100 :nodigest true)
             (let [d (htmp)]
               (t/is-eq (:code (refused #(handle-save (h (client)) (file-in d)))) "binary_truncated" "code")
               (t/is-eq (ls d) [] "files")))]
          ["a resume of unknown total is held to its own range, and asked again"
           (fn []
             (swap! plan assoc :cuts [1000] :unsized true :star-short 2000 :nodigest true)
             (let [f (file-in (htmp))]
               (handle-save (h (client)) f)
               (t/is-true (same? (read-file f) (version 1)) "the file")
               (t/is-eq (mapv range-of (range 1 (count @gets))) ["bytes=1000-" (str "bytes=" (- SIZE 2000) "-" (dec SIZE))]
                        "ranges")))]
          ["a weak validator means no resume: one request, and the failure is final"
           (fn []
             (swap! plan assoc :cuts [1000] :weak true)
             (let [d (htmp) hh (h (client))]
               (refused #(handle-save hh (file-in d) {:keepPartial true}))
               (t/is-eq (count @gets) 1 "requests")
               (t/is-eq (ls d) [] "files")
               (t/is-nil (handle-token hh) "token")))]
          ["the attempts option bounds the loop"
           (fn []
             (swap! plan assoc :cuts [100 100 100 100])
             (let [d (htmp)]
               (refused #(handle-save (h (client [["attempts" 3]])) (file-in d)))
               (t/is-eq (count @gets) 3 "requests")
               (t/is-eq (ls d) [] "files")))]]
         (when (has "digest")
           [["the digest is verified over the whole resumed file"
             (fn []
               (swap! plan assoc :cuts [33333])
               (let [hh (h (client))]
                 (handle-save hh (file-in (htmp)))
                 (t/is-eq (get (handle-info hh) "digest") {"algorithm" "sha-256" "verified" true} "digest")))]])
         [["a kept partial resumes in another client from its token"
           (fn []
             (swap! plan assoc :cuts [5000])
             (let [d (htmp) f (file-in d)
                   first-h (h (client [["attempts" 1]]))]
               (refused #(handle-save first-h f {:keepPartial true}))
               (let [token (handle-token first-h)]
                 (t/is-eq (get token "offset") 5000 "offset")
                 (t/is-eq (get token "size") SIZE "size")
                 (t/is-eq (get token "etag") "\"r1\"" "etag")
                 (t/is-false (str/includes? (pr-str token) d) "the token names a path")
                 (t/is-eq (count (partials d)) 1 "one partial")
                 (let [other (h (client))]
                   (doseq [bad [(assoc token "slot" "other") (assoc token "offset" 4000)
                                (assoc token "etag" "W/\"r1\"") (assoc token "part" "../x.part")]]
                     (t/is-eq (:code (refused #(handle-save other f {:resume bad}))) "binary_resume_invalid" (pr-str bad)))
                   (t/is-eq (count @gets) 1 "a refused token made a request")
                   (handle-save other f {:resume token})
                   (t/is-true (same? (read-file f) (version 1)) "the file")
                   (t/is-eq (range-of 1) "bytes=5000-69999" "range")
                   (t/is-eq (get (nth @gets 1) "if-range") "\"r1\"" "if-range")
                   (t/is-eq (partials d) [] "partials")))))]]
         (when (has "stream")
           [["stream() is not resumed: a cut stream fails once"
             (fn []
               (swap! plan assoc :cuts [1000])
               (let [reader (handle-stream (h (client)))]
                 (refused #(dorun reader))
                 (t/is-eq (count @gets) 1 "requests")))]])))
      (when (and r (has "fs") (not (has "resume")))
        [["without the resume plugin a cut save fails once, and a token is refused"
          (fn []
            (swap! plan assoc :cuts [1000])
            (let [d (htmp) hh (h (client))]
              (refused #(handle-save hh (file-in d) {:keepPartial true}))
              (t/is-eq (count @gets) 1 "requests")
              (t/is-eq (ls d) [] "files")
              (let [e (refused #(handle-save hh (file-in d) {:resume {"binary$" "resume"}}))]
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
                                            (t/at-path (vs/jm "feature" (vs/jm "binary" (vs/jm "active" true)))))))]
          (concat
           [["offline: a cut in the store's answer is resumed to the whole file"
             (fn []
               (let [hh (offline (vs/jm "body" (vs/jm "cut" (vs/jm "after" 12345 "times" 2))))
                     f (file-in (htmp))]
                 (handle-save hh f)
                 (t/is-true (same? (read-file f) seed) "the file")
                 (when (has "digest") (t/is-eq (get-in (handle-info hh) ["digest" "verified"]) true "verified"))))]]
           (when (has "digest")
             [["offline: a corrupt byte fails the digest, and nothing is kept"
               (fn []
                 (let [hh (offline (vs/jm "body" (vs/jm "corrupt" (vs/jm "at" 777))))
                       d (htmp)]
                   (t/is-eq (:code (refused #(handle-save hh (file-in d) {:keepPartial true}))) "binary_digest_mismatch" "code")
                   (t/is-eq (ls d) [] "files")))]])
           [["offline: a stall shorter than the idle limit is waited through"
             (fn []
               (let [slept (atom [])
                     hh (offline (vs/jm "sleep" (fn [ms] (swap! slept conj ms)) "body" (vs/jm "stall" (vs/jm "after" 100 "ms" 5))))
                     f (file-in (htmp))]
                 (handle-save hh f)
                 (t/is-true (same? (read-file f) seed) "the file")
                 (t/is-eq @slept [5] "slept")))]])))))))

(defn- run-resume [rec has found]
  (if (empty? (:read found))
    (lacking "resume" READ)
    (run-resume-cases rec has found)))

(defn- run-resume-cases [rec has found]
  (let [plan (atom {})
        gets (atom [])
        fresh {:cuts [] :version 1 :weak false :norange false :lie false :retag-after nil :unsized false
               :short-range 0 :star-short nil :nodigest false}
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


;; ---- session -----------------------------------------------------------------
;;
;; Every upload session entity this SDK has, driven by send against a
;; listener that speaks the entity's dialect (tus 1.0.0, or the IETF draft
;; "Resumable Uploads for HTTP", revision 16) and misbehaves per case: drops
;; the connection mid-append, moves the offset on, expires the session, or
;; puts it on another origin. Then what a session server, a token or the
;; caller's own code may not do to a send, each scripted on system.fetch.

;; An upload session entity, by the definition its namespace carries.
(defn- session-entity? [ename] (some? (some-> (ens ename "SESSION") deref)))

(def ^:private SESSION-SIZE 5000)

(def ^:private SESSION-SIGNED "q8Zt4LmW2xYb")

(defn- session-content ^bytes [seed]
  (let [b (byte-array SESSION-SIZE)]
    (dotimes [i SESSION-SIZE] (aset-byte b i (unchecked-byte (bit-and (+ (* i 13) seed) 255))))
    b))

(defn- sessions []
  (vec (for [[ename ent] (entries (vs/getprop (config/shared-config) "entity"))
             :when (session-entity? ename)
             :let [create (first (let [p (vs/getpath ent "op.create.points")] (if (vs/islist p) (vec p) [])))]
             :when (some? create)]
         {:entity ename
          :dialect (get @(ens ename "SESSION") "dialect")
          :path (str "/" (str/join "/" (map str (let [p (vs/getprop create "parts")] (if (vs/islist p) p [])))))})))

(defn- s-make [c ref] ((ens (:entity ref) "make") c nil))
(defn- s-send [ref ent & args] (apply (ens (:entity ref) "send") ent args))
(defn- s-token [ref ent] ((ens (:entity ref) "token") ent))
(defn- s-resume [ref ent token] ((ens (:entity ref) "resume") ent token))
(defn- s-create [ref ent size] ((ens (:entity ref) "create") ent (jmap [["size" size]]) nil) ent)
(defn- s-id [ent] (get ((:data-get ent)) "id"))

(defn- session-opts [& pairs] [["session" (jmap (partition 2 pairs))]])

(defn- json-of [v] (core/json-parse (vs/jsonify v (vs/jm "indent" 0))))

(defn- cleaned ^String [c v]
  (vs/jsonify (core/ucall (client/get-root-ctx c) :clean v) (vs/jm "indent" 0)))

(defn- sha256-of [^bytes b]
  (.encodeToString (java.util.Base64/getEncoder) (.digest (java.security.MessageDigest/getInstance "SHA-256") b)))

(defn- concat-bytes ^bytes [^bytes a ^bytes b]
  (let [out (byte-array (+ (alength a) (alength b)))]
    (System/arraycopy a 0 out 0 (alength a))
    (System/arraycopy b 0 out (alength a) (alength b))
    out))

(defn- chunks-of [^bytes b n] (mapv #(slice b % (min n (- (alength b) %))) (range 0 (alength b) n)))

(defn- read-exactly ^bytes [^java.io.InputStream in n]
  (let [out (java.io.ByteArrayOutputStream.) buf (byte-array 8192)]
    (loop [left n]
      (if (pos? left)
        (let [r (.read in buf 0 (int (min left (alength buf))))]
          (if (neg? r) (.toByteArray out) (do (.write out buf 0 r) (recur (- left r)))))
        (.toByteArray out)))))

(defn- write-answer [^java.net.Socket s status headers body]
  (let [b (if (nil? body) (byte-array 0) (.getBytes (vs/jsonify body (vs/jm "indent" 0)) "UTF-8"))
        o (.getOutputStream s)]
    (.write o (.getBytes (str "HTTP/1.1 " status " X\r\n"
                              (apply str (for [[k v] headers] (str k ": " v "\r\n")))
                              "content-length: " (alength b) "\r\nconnection: close\r\n\r\n") "ISO-8859-1"))
    (.write o b)
    (.flush o)))

(defn- read-request-head [^java.io.InputStream in]
  (let [line (fn [] (let [sb (StringBuilder.)]
                      (loop []
                        (let [c (.read in)]
                          (cond (neg? c) (when (pos? (.length sb)) (str sb))
                                (= 10 c) (str/replace (str sb) #"\r$" "")
                                :else (do (.append sb (char c)) (recur)))))))
        first-line (line)]
    (when first-line
      (let [[method target] (str/split first-line #" ")]
        (loop [headers {}]
          (let [l (line)]
            (if (or (nil? l) (= "" l))
              {:method method :url (first (str/split (str target) #"\?")) :headers headers}
              (let [i (.indexOf ^String l ":")]
                (recur (if (pos? i) (assoc headers (core/lower (subs l 0 i)) (str/trim (subs l (inc i)))) headers))))))))))

;; A ServerSocket answering each connection on a thread of its own. A
;; request takes its case's fault in one step under one lock when it
;; arrives, before a byte is answered; the store changes under the same lock.
(defn- session-listener [net found]
  (let [ss (java.net.ServerSocket. 0 50 (java.net.InetAddress/getByName "127.0.0.1"))
        lock (Object.)
        dialect-of (fn [url] (some #(when (or (= url (:path %)) (str/starts-with? url (str (:path %) "/"))) (:dialect %)) found))]
    (future
      (loop []
        (when-let [s (try (.accept ss) (catch Throwable _ nil))]
          (future
            (try
              (let [in (.getInputStream ^java.net.Socket s)]
                (when-let [{:keys [method url headers]} (read-request-head in)]
                  (let [fault (locking lock
                                (let [f @(:fault net)]
                                  (when (and (= "PATCH" method) (#{"drop" "advance"} f)) (reset! (:fault net) nil))
                                  (if (and (#{"drop" "advance"} f) (not= "PATCH" method)) nil f)))
                        dialect (dialect-of url)
                        own (if (= "tus" dialect) {"tus-resumable" "1.0.0"} {})
                        length (Long/parseLong (or (get headers "content-length") "0"))
                        id (last (str/split url #"/"))]
                    (if (= "drop" fault)
                      (let [body (read-exactly in 1000)]
                        (locking lock
                          (when-let [k (get @(:kept net) id)]
                            (swap! (:kept net) assoc-in [id :bytes] (concat-bytes (:bytes k) (slice body 0 600))))))
                      (let [body (read-exactly in length)
                            [status hs answer]
                            (locking lock
                              (let [k (get @(:kept net) id)]
                                (cond
                                  (= "POST" method)
                                  (let [size (long (get (core/json-parse (String. ^bytes body "UTF-8")) "size"))
                                        sid (str "s" (count @(:kept net)))
                                        location (if (= "elsewhere" fault)
                                                   (str @(:other net) url "/" sid "?signature=" SESSION-SIGNED)
                                                   (str url "/" sid))]
                                    (swap! (:kept net) assoc sid {:size size :bytes (byte-array 0) :dialect dialect :location location})
                                    [201 (merge {"content-type" "application/json" "location" location} own)
                                     {"id" sid "size" size "offset" 0}])

                                  (or (nil? k) (= "expire" fault) (and (= "lapse" fault) (= "PATCH" method)))
                                  [404 {"content-type" "application/json"} {"error" "gone"}]

                                  (= "GET" method)
                                  (do (swap! (:reads net) conj id)
                                      [200 (cond-> (merge {"content-type" "application/json"} own)
                                             (= "ietf" (:dialect k)) (assoc "upload-offset" (str (alength ^bytes (:bytes k))))
                                             (= "limit" fault) (assoc "upload-limit" "max-append-size=1024"))
                                       {"id" id "size" (:size k) "offset" (alength ^bytes (:bytes k))}])

                                  (= "DELETE" method)
                                  (do (swap! (:kept net) dissoc id) [204 own nil])

                                  :else
                                  (let [_ (swap! (:patches net) conj {:headers headers :length (alength ^bytes body)})
                                        type (get headers "content-type" "")
                                        offset (Long/parseLong (or (get headers "upload-offset") "-1"))]
                                    (cond
                                      (and (= "tus" (:dialect k)) (or (not= "1.0.0" (get headers "tus-resumable"))
                                                                      (not= "application/offset+octet-stream" type)))
                                      [412 own nil]
                                      (and (= "ietf" (:dialect k)) (or (not= "11" (get headers "upload-draft-interop-version"))
                                                                       (not= "application/partial-upload" type)))
                                      [400 {} nil]
                                      :else
                                      (let [held (if (= "advance" fault) (concat-bytes (:bytes k) (slice body 0 100)) (:bytes k))]
                                        (swap! (:kept net) assoc-in [id :bytes] held)
                                        (if (not= offset (alength ^bytes held))
                                          [409 (cond-> (assoc own "upload-offset" (str (alength ^bytes held)))
                                                 (= "ietf" (:dialect k)) (assoc "upload-complete" "?0")) nil]
                                          (let [now (concat-bytes held body)
                                                complete (= (alength now) (:size k))]
                                            (if (and (= "ietf" (:dialect k)) (not= complete (= "?1" (get headers "upload-complete"))))
                                              [400 {} nil]
                                              (do (swap! (:kept net) assoc-in [id :bytes] now)
                                                  [204 (cond-> (assoc own "upload-offset" (str (alength now)))
                                                         (= "ietf" (:dialect k)) (assoc "upload-complete" (if complete "?1" "?0")))
                                                   nil]))))))))))]
                        (write-answer s status hs answer))))))
              (catch Throwable _ nil)
              (finally (try (.close ^java.net.Socket s) (catch Throwable _ nil)))))
          (recur))))
    ss))

(defn- other-listener []
  (let [ss (java.net.ServerSocket. 0 50 (java.net.InetAddress/getByName "localhost"))]
    (future
      (loop []
        (when-let [s (try (.accept ss) (catch Throwable _ nil))]
          (future (try (read-request-head (.getInputStream ^java.net.Socket s)) (write-answer s 500 {} nil)
                       (catch Throwable _ nil) (finally (try (.close ^java.net.Socket s) (catch Throwable _ nil)))))
          (recur))))
    ss))

;; A session server that keeps one upload and answers as its dialect does,
;; unless the case's script answers first.
(defn- scripted-session
  ([ref] (scripted-session ref {}))
  ([ref script]
   (let [s (atom {:size 0 :bytes (byte-array 0) :patches 0 :reads 0 :puts [] :complete false})
         tus (= "tus" (:dialect ref))
         say (fn [{:keys [status headers body]}]
               (let [text (when (some? body) (vs/jsonify body (vs/jm "indent" 0)))
                     parsed (when text (core/json-parse text))
                     m (vs/jm "status" status "statusText" "X"
                              "headers" (jmap (concat [["content-type" "application/json"]]
                                                      (when tus [["tus-resumable" "1.0.0"]]) headers))
                              "json" (fn [] parsed))]
                 (when text (.put ^java.util.Map m "body" text))
                 m))
         header (fn [fd nm] (or (some (fn [item] (when (= nm (core/lower (str (vs/getprop item 0)))) (str (vs/getprop item 1))))
                                      (or (vs/items (vs/getprop fd "headers")) []))
                                ""))
         body-of (fn [fd] (let [b (vs/getprop fd "body")]
                            (cond (nil? b) (byte-array 0)
                                  (bytes? b) b
                                  (string? b) (.getBytes ^String b "UTF-8")
                                  (instance? java.io.InputStream b) (.readAllBytes ^java.io.InputStream b)
                                  :else (byte-array 0))))
         done (fn [c] (if tus [] [["upload-complete" (if c "?1" "?0")]]))
         fetch (fn [url fd]
                 (let [method (core/upper (str (or (vs/getprop fd "method") "GET")))
                       body (body-of fd)]
                   [(cond
                      (= "POST" method)
                      (let [size (long (get (core/json-parse (String. ^bytes body "UTF-8")) "size"))]
                        (swap! s assoc :size size :complete (and tus (zero? size)) :asked url)
                        (say {:status 201 :headers [["location" (or (:location script)
                                                                    (str (.getPath (java.net.URI. url)) "/s1"))]]
                              :body {"id" "s1" "size" size "offset" 0}}))

                      (= "GET" method)
                      (do (swap! s update :reads inc)
                          (say (or (when-let [r (:read script)] (r s))
                                   {:status 200 :headers (concat [["upload-offset" (str (alength ^bytes (:bytes @s)))]]
                                                                 (done (:complete @s)))
                                    :body {"id" "s1" "size" (:size @s) "offset" (alength ^bytes (:bytes @s))}})))

                      :else
                      (let [_ (swap! s #(-> % (update :patches inc) (update :puts conj (header fd "upload-complete"))))
                            offset (Long/parseLong (let [o (header fd "upload-offset")] (if (= "" o) "-1" o)))
                            last? (= "?1" (header fd "upload-complete"))]
                        (say (or (when-let [a (:append script)] (a s offset body last?))
                                 (if (not= offset (alength ^bytes (:bytes @s)))
                                   {:status 409 :headers [["upload-offset" (str (alength ^bytes (:bytes @s)))]]}
                                   (do (swap! s (fn [m] (let [b (concat-bytes (:bytes m) body)]
                                                          (assoc m :bytes b :complete (and (= (alength b) (:size m)) (or tus last?))))))
                                       {:status 204 :headers (concat [["upload-offset" (str (alength ^bytes (:bytes @s)))]]
                                                                     (done (:complete @s)))}))))))
                    nil]))]
     (swap! s assoc :fetch fetch)
     s)))

(defn- scripted-open
  ([ref s] (scripted-open ref s [] SESSION-SIZE []))
  ([ref s opts] (scripted-open ref s opts SESSION-SIZE []))
  ([ref s opts size] (scripted-open ref s opts size []))
  ([ref s opts size sdkopts]
   (let [c (sdk "http://api.test" opts (cons ["system" (jmap [["fetch" (:fetch @s)]])] sdkopts))]
     [c (s-create ref (s-make c ref) size)])))

(defn- conflicted [f why]
  (let [err (refused f)]
    (t/is-eq (:code err) "binary_session_conflict" (str why ": " (:msg err)))
    (t/is-eq (:status err) 409 why)
    err))

;; A caller's stream that says whether it was let go.
(defn- caller-stream [total]
  (let [seen (atom {:closed false :given 0})]
    [(proxy [java.io.InputStream] []
       (read
         ([] (throw (UnsupportedOperationException.)))
         ([b] (.read ^java.io.InputStream this b 0 (alength ^bytes b)))
         ([b off len]
          (let [given (:given @seen)]
            (if (<= total given)
              -1
              (let [n (int (min len 500 (- total given)))]
                (java.util.Arrays/fill ^bytes b (int off) (int (+ off n)) (unchecked-byte (bit-and given 255)))
                (swap! seen update :given + n)
                n)))))
       (close [] (swap! seen assoc :closed true)))
     seen]))

(defn- ietf-done [ref c] (if (= "ietf" (:dialect ref)) [["upload-complete" (if c "?1" "?0")]] []))

;; The arguments outside their path that both endpoints send calls declare.
(defn- session-args [ref]
  (let [append (first (filter (fn [point]
                                (let [body (vs/getprop point "body")]
                                  (and (= "raw" (vs/getprop body "kind")) (true? (vs/getprop body "binary")))))
                              (mapcat #(entity-points (:entity ref) %) ["update" "patch" "create"])))
        same (juxt :kind :name :wire)
        others (set (map same (slot-args append)))]
    (filterv #(contains? others (same %)) (slot-args (first (entity-points (:entity ref) "load"))))))

(def ^:private HELD-ARGUMENTS "send() takes the arguments its entity's match holds")

(declare session-dropped)

(defn- session-cases [has found net base]
  (let [stored (fn [ent] (:bytes (get @(:kept net) (s-id ent))))
        opened (fn [c ref] (s-create ref (s-make c ref) SESSION-SIZE))
        client (fn ([] (sdk base)) ([opts] (sdk base opts)))
        plugin (fn [ref] (if (= "tus" (:dialect ref)) "session-tus" "session-rufh"))
        write (first (:write found))
        refs (sessions)]
    [[HELD-ARGUMENTS
      (fn [ref]
        (let [given (session-args ref)
              s (scripted-session ref)
              carried (atom [])
              fetch (fn [url fd]
                      (when-not (= "POST" (vs/getprop fd "method")) (swap! carried conj (carried-args url fd given)))
                      ((:fetch @s) url fd))
              c (sdk "http://api.test" (session-opts "chunk" 2000) [["system" (jmap [["fetch" fetch]])]])
              ent (s-create ref (s-make c ref) SESSION-SIZE)]
          ((:match-set ent) (jmap (concat ((:match-get ent)) (arg-pairs given))))
          (s-send ref ent (session-content 16))
          (t/is-true (same? (:bytes @s) (session-content 16)) "held")
          (t/is-true (and (pos? (:reads @s)) (pos? (:patches @s))) "reads and appends")
          (t/is-eq @carried (vec (repeat (+ (:reads @s) (:patches @s)) (expected-args given))) "what the requests carried")))]

     ["send() moves the whole source in chunks, with the dialect's own headers"
      (fn [ref]
        (let [c (client (session-opts "chunk" 1000))
              ent (opened c ref)
              seen (atom [])]
          (t/is-true (identical? ent (s-send ref ent (session-content 1) nil {"progress" #(swap! seen conj %)})) "the entity")
          (t/is-true (same? (stored ent) (session-content 1)) "stored")
          (t/is-eq (count @(:patches net)) 5 "appends")
          (let [last-h (:headers (last @(:patches net)))]
            (if (= "tus" (:dialect ref))
              (t/is-eq (get last-h "tus-resumable") "1.0.0" "tus")
              (do (t/is-eq (get last-h "upload-complete") "?1" "last")
                  (t/is-eq (get-in (first @(:patches net)) [:headers "upload-complete"]) "?0" "first"))))
          (t/is-eq (get (last @seen) "count") SESSION-SIZE "the last progress")))]

     ["a dropped append resumes from the offset the server holds"
      (fn [ref]
        (when (has "fs")
          (let [file (str (tmpdir) "/up.bin")
                _ (write-file file (session-content 2))
                c (client (session-opts "chunk" 2000))
                ent (opened c ref)]
            (reset! (:fault net) "drop")
            (s-send ref ent (client/binary-path c file))
            (t/is-true (same? (stored ent) (session-content 2)) "stored"))))]

     ["a stream source that failed after bytes left is spent, never buffered"
      (fn [ref]
        (when (has "stream")
          (let [c (client (session-opts "chunk" 2000))
                ent (opened c ref)]
            (reset! (:fault net) "drop")
            (t/is-eq (:code (refused #(s-send ref ent (client/binary-stream c (chunks-of (session-content 3) 500) {:size SESSION-SIZE}))))
                     "binary_source_spent" "code")
            (t/is-eq (count @(:reads net)) 1 "offset reads"))))]

     ["a 409 moves the append to the offset read after it"
      (fn [ref]
        (let [c (client (session-opts "chunk" 1000))
              ent (opened c ref)]
          (reset! (:fault net) "advance")
          (s-send ref ent (session-content 4))
          (t/is-true (same? (stored ent) (session-content 4)) "stored")
          (t/is-eq (count @(:reads net)) 2 "offset reads")))]

     ["an expired session is final, with its status"
      (fn [ref]
        (doseq [lapse ["expire" "lapse"]]
          (let [ent (opened (client) ref)]
            (reset! (:fault net) lapse)
            (let [err (refused #(s-send ref ent (session-content 5)))]
              (t/is-eq (:code err) "binary_session_expired" lapse)
              (t/is-eq (:status err) 404 lapse)))))]

     ["a token resumes the session in another client"
      (fn [ref]
        (let [ent (opened (client (session-opts "chunk" 2000 "attempts" 1)) ref)]
          (reset! (:fault net) "drop")
          (refused #(s-send ref ent (session-content 6)))
          (let [token (json-of (s-token ref ent))
                again (s-resume ref (s-make (client (session-opts "chunk" 2000)) ref) token)]
            (t/is-eq (get token "binary$") "session" "binary$")
            (t/is-eq (get token "entity") (:entity ref) "entity")
            (s-send ref again (session-content 6))
            (t/is-true (same? (:bytes (get @(:kept net) (get (get token "match") "id"))) (session-content 6)) "stored"))))]

     ["a token on the server its operations declare resumes there"
      (fn [ref]
        (let [points (for [op (vals (vs/getpath (config/shared-config) (vs/jt "entity" (:entity ref) "op")))
                           point (vs/getprop op "points")]
                       point)
              held (mapv #(.put ^java.util.Map % "servers" (vs/jt (vs/jm "url" base))) points)
              unbased #(sdk "" (session-opts "chunk" 2000 "attempts" 1))]
          (try
            (let [ent (opened (unbased) ref)]
              (reset! (:fault net) "drop")
              (refused #(s-send ref ent (session-content 10)))
              (let [token (json-of (s-token ref ent))
                    own (s-make (unbased) ref)]
                (t/is-true (str/starts-with? (str (get token "url")) base) (pr-str token))
                (s-send ref (s-resume ref own token) (session-content 10))
                (t/is-true (same? (:bytes (get @(:kept net) (get (get token "match") "id"))) (session-content 10)) "stored")
                (t/is-eq (:code (refused #(s-resume ref own (assoc (into {} token) "url" "http://elsewhere.test/x"))))
                         "binary_resume_invalid" "another origin")))
            (finally
              (doseq [[^java.util.Map point servers] (map vector points held)]
                (if (nil? servers) (.remove point "servers") (.put point "servers" servers)))))))]

     ["a token for another entity, or none, is refused"
      (fn [ref]
        (let [ent (s-make (client) ref)]
          (doseq [token [nil
                         {"binary$" "session" "entity" "other" "dialect" (:dialect ref) "match" {} "offset" 0}
                         {"binary$" "session" "entity" (:entity ref) "dialect" (:dialect ref) "match" {"id" {}} "offset" 0}
                         {"binary$" "session" "entity" (:entity ref) "dialect" (:dialect ref) "match" {} "offset" -1}]]
            (t/is-eq (:code (refused #(s-resume ref ent token))) "binary_resume_invalid" (pr-str token)))))]

     ["a session on another origin is refused, and its URL is a secret"
      (fn [ref]
        (let [c (client)]
          (reset! (:fault net) "elsewhere")
          (let [ent (opened c ref)
                _ (reset! (:fault net) nil)
                told (:location (get @(:kept net) (s-id ent)))
                forms (vs/jt told (str/replace-first told "http://" "") (str "signature=" SESSION-SIGNED) SESSION-SIGNED)
                hidden (vs/jsonify (apply vs/jt (repeat 4 "[redacted]")) (vs/jm "indent" 0))]
            (t/is-false (str/includes? (cleaned c (jmap [["told" told]])) told) "the Location before token()")
            (t/is-eq (cleaned c forms) hidden "each form of it")
            (t/is-eq (:code (refused #(s-send ref ent (session-content 7)))) "binary_redirect_refused" "code")
            (let [url (get (s-token ref ent) "url")]
              (t/is-true (str/starts-with? (str url) @(:other net)) (str url))
              (t/is-false (str/includes? (cleaned c (jmap [["url" url]])) url) "the token's URL"))
            (let [later (client [["hosts" (vs/jt "localhost")]])]
              (s-resume ref (s-make later ref) (s-token ref ent))
              (t/is-eq (cleaned later forms) hidden "each form of it, in a client that resumes the session")))))]

     ["write: false refuses before any request"
      (fn [ref]
        (let [ent (opened (client [["write" false]]) ref)]
          (reset! (:patches net) [])
          (t/is-eq (:code (refused #(s-send ref ent (session-content 8)))) "binary_denied" "code")
          (t/is-eq (count @(:patches net)) 0 "appends")))]

     ["a server's max-append-size bounds each append"
      (fn [ref]
        (when (= "ietf" (:dialect ref))
          (let [ent (opened (client (session-opts "chunk" 4000)) ref)]
            (reset! (:fault net) "limit")
            (s-send ref ent (session-content 9))
            (t/is-true (every? #(<= (:length %) 1024) @(:patches net)) (pr-str (map :length @(:patches net))))
            (t/is-true (same? (stored ent) (session-content 9)) "stored"))))]

     ["send() names the dialect's plugin when the SDK lacks it"
      (fn [ref]
        (when-not (has (plugin ref))
          (let [err (refused #(s-send ref (opened (client) ref) (session-content 10)))]
            (t/is-eq (:code err) "binary_feature_inactive" "code")
            (t/is-true (str/includes? (:msg err) (str (plugin ref) " plugin")) (:msg err)))))]

     ["H32: an append answered with an offset past what it sent is refused for good"
      (fn [ref]
        (let [s (scripted-session ref {:append (fn [s _ body _]
                                                 (swap! s update :bytes concat-bytes body)
                                                 {:status 204 :headers [["upload-offset" (str SESSION-SIZE)]]})})
              [_ ent] (scripted-open ref s (session-opts "chunk" 1000))]
          (conflicted #(s-send ref ent (session-content 11)) "offset past the bytes sent")
          (t/is-eq (:patches @s) 1 "appends")
          (t/is-eq (alength ^bytes (:bytes @s)) 1000 "held")))]

     ["H32: an offset read past the size is refused before any append"
      (fn [ref]
        (let [s (scripted-session ref {:read (fn [s] {:status 200 :headers [["upload-offset" "999999"]]
                                                      :body {"id" "s1" "size" (:size @s) "offset" 999999}})})
              [_ ent] (scripted-open ref s (session-opts "chunk" 1000))]
          (conflicted #(s-send ref ent (session-content 12)) "read past the size")
          (t/is-eq (:patches @s) 0 "appends")))]

     ["H32: an offset that does not fit a safe integer is refused, read or answered"
      (fn [ref]
        (let [huge "99999999999999999999"
              read (scripted-session ref {:read (fn [s] {:status 200 :headers [["upload-offset" huge]] :body {"id" "s1" "size" (:size @s)}})})
              [_ ent] (scripted-open ref read)]
          (conflicted #(s-send ref ent (session-content 13)) "read")
          (t/is-eq (:patches @read) 0 "appends after the read")
          (let [answered (scripted-session ref {:append (fn [_ _ _ _] {:status 204 :headers [["upload-offset" huge]]})})
                [_ ent] (scripted-open ref answered (session-opts "chunk" 1000))]
            (t/is-true (str/includes? (:msg (conflicted #(s-send ref ent (session-content 13)) "answered")) "safe integer") "message")
            (t/is-eq (:patches @answered) 1 "appends"))))]

     ["H32: a 409 is judged by the offset read after it, never by its own header"
      (fn [ref]
        (let [s (scripted-session ref {:append (fn [_ _ _ _] {:status 409 :headers [["upload-offset" (str SESSION-SIZE)]]})})
              [_ ent] (scripted-open ref s (session-opts "chunk" 1000 "attempts" 3))]
          (refused #(s-send ref ent (session-content 14)))
          (t/is-eq (alength ^bytes (:bytes @s)) 0 "held")
          (t/is-eq (:patches @s) 3 "appends")
          (t/is-eq (:reads @s) 3 "offset reads")))]

     ["H32: an append answered without the offset it reached is refused"
      (fn [ref]
        (let [s (scripted-session ref {:append (fn [s _ body _] (swap! s update :bytes concat-bytes body) {:status 204})})
              [_ ent] (scripted-open ref s (session-opts "chunk" 1000))]
          (t/is-true (str/includes? (:msg (conflicted #(s-send ref ent (session-content 15)) "no offset")) "without the offset") "message")
          (t/is-eq (:patches @s) 1 "appends")))]

     ["H32: an offset short of what was sent is continued from"
      (fn [ref]
        (let [s (scripted-session ref {:append (fn [s offset ^bytes body last?]
                                                 (when (= offset (alength ^bytes (:bytes @s)))
                                                   (let [taken (if (<= (alength body) 100) body (slice body 0 (- (alength body) 100)))]
                                                     (swap! s (fn [m] (let [b (concat-bytes (:bytes m) taken)]
                                                                        (assoc m :bytes b :complete (and (= (alength b) (:size m))
                                                                                                         (or (= "tus" (:dialect ref)) last?))))))
                                                     {:status 204 :headers (concat [["upload-offset" (str (alength ^bytes (:bytes @s)))]]
                                                                                   (ietf-done ref (:complete @s)))})))})
              [_ ent] (scripted-open ref s (session-opts "chunk" 1000))]
          (s-send ref ent (session-content 16))
          (t/is-true (same? (:bytes @s) (session-content 16)) "held")))]

     ["H32: an append the server takes no bytes of is a failure"
      (fn [ref]
        (let [s (scripted-session ref {:append (fn [s _ _ _]
                                                 (if (< 20 (:patches @s))
                                                   {:status 410 :body {}}
                                                   {:status 204 :headers (concat [["upload-offset" (str (alength ^bytes (:bytes @s)))]]
                                                                                 (ietf-done ref false))}))})
              [_ ent] (scripted-open ref s (session-opts "chunk" 1000 "attempts" 3))]
          (conflicted #(s-send ref ent (session-content 17)) "no advance")
          (t/is-eq (:patches @s) 3 "appends")))]

     ["H32: an empty source completes the session the dialect's way"
      (fn [ref]
        (doseq [streamed (if (has "stream") [false true] [false])]
          (let [s (scripted-session ref)
                [c ent] (scripted-open ref s [] 0)
                source (if streamed (client/binary-stream c [] {:size 0}) (byte-array 0))]
            (t/is-true (identical? ent (s-send ref ent source)) "the entity")
            (t/is-eq (:puts @s) (if (= "ietf" (:dialect ref)) ["?1"] []) "appends")
            (t/is-true (:complete @s) "the server does not hold the upload complete"))))]

     ["a stream that declares no bytes and gives some is refused by send()"
      (fn [ref]
        (when (has "stream")
          (let [s (scripted-session ref)
                [c ent] (scripted-open ref s [] 0)
                source (client/binary-stream c [(byte-array 3)] {:size 0})]
            (t/is-eq (:code (refused #(s-send ref ent source))) "binary_source_refused" "code")
            (t/is-eq (:patches @s) 0 "appends"))))]

     ["a send given up on as its stream stalls ends at once"
      (fn [ref]
        (when (has "stream")
          (let [s (scripted-session ref)
                [c ent] (scripted-open ref s [] 0)]
            (ends-at-once #(s-send ref ent (client/binary-stream c (stalled) {:size 0}) nil %))
            (t/is-eq (:patches @s) 0 "appends"))))]

     ["H32: the IETF upload ends only when the server says it is complete"
      (fn [ref]
        (when (= "ietf" (:dialect ref))
          (let [unconfirmed (scripted-session ref {:append (fn [s offset body last?]
                                                             (when (= offset (alength ^bytes (:bytes @s)))
                                                               (swap! s update :bytes concat-bytes body)
                                                               {:status 204 :headers (concat [["upload-offset" (str (alength ^bytes (:bytes @s)))]]
                                                                                             (when last? [["upload-complete" "?0"]]))}))})
                [_ ent] (scripted-open ref unconfirmed (session-opts "chunk" 1000))]
            (conflicted #(s-send ref ent (session-content 18)) "unconfirmed")
            (t/is-eq (:reads @unconfirmed) 2 "offset reads"))
          (let [confirmed (scripted-session ref {:append (fn [s offset body last?]
                                                           (when (= offset (alength ^bytes (:bytes @s)))
                                                             (swap! s #(-> % (update :bytes concat-bytes body) (assoc :complete last?)))
                                                             (if last?
                                                               {:status 200 :headers [["upload-complete" "?1"]] :body {"id" "s1"}}
                                                               {:status 204 :headers [["upload-offset" (str (alength ^bytes (:bytes @s)))]]})))})
                [_ ent] (scripted-open ref confirmed (session-opts "chunk" 1000))]
            (t/is-true (identical? ent (s-send ref ent (session-content 18))) "the entity")
            (t/is-true (same? (:bytes @confirmed) (session-content 18)) "held"))))]

     ["H32: an IETF append answered with Upload-Complete alone took all it was sent"
      (fn [ref]
        (when (= "ietf" (:dialect ref))
          (let [s (scripted-session ref {:append (fn [s offset body last?]
                                                   (when (= offset (alength ^bytes (:bytes @s)))
                                                     (swap! s #(-> % (update :bytes concat-bytes body) (assoc :complete last?)))
                                                     {:status 204 :headers (ietf-done ref last?)}))})
                [_ ent] (scripted-open ref s (session-opts "chunk" 1000))]
            (t/is-true (identical? ent (s-send ref ent (session-content 18))) "the entity")
            (t/is-true (same? (:bytes @s) (session-content 18)) "held")
            (t/is-eq [(:patches @s) (:reads @s)] [5 1] "appends and offset reads"))))]

     ["H32: an IETF upload whose target refuses it is over"
      (fn [ref]
        (when (= "ietf" (:dialect ref))
          (doseq [[status nth-append] [[403 1] [422 5]]]
            (let [s (scripted-session ref {:append (fn [s _ body _]
                                                     (when (= nth-append (:patches @s))
                                                       (swap! s #(-> % (update :bytes concat-bytes body) (assoc :complete true)))
                                                       {:status status :headers (ietf-done ref true) :body {"message" "refused"}}))})
                  [c ent] (scripted-open ref s (session-opts "chunk" 1000))]
              (t/is-eq (:status (refused #(s-send ref ent (session-content 18)))) status "status")
              (let [again (:msg (conflicted #(s-send ref ent (session-content 18)) "sent again"))]
                (t/is-true (str/includes? again (str "ended with HTTP " status)) again))
              (t/is-eq [(:patches @s) (:reads @s)] [nth-append 1] "appends and offset reads")
              (let [token (json-of (s-token ref ent))]
                (t/is-eq (long (get token "refused")) status "the token")
                (t/is-eq (:code (refused #(s-resume ref (s-make c ref) token))) "binary_resume_invalid" "resume"))))))]

     ["H32: an IETF upload that is complete before its last byte is refused"
      (fn [ref]
        (when (= "ietf" (:dialect ref))
          (let [early (fn [patches script]
                        (let [s (scripted-session ref script)
                              [_ ent] (scripted-open ref s (session-opts "chunk" 1000))
                              msg (:msg (conflicted #(s-send ref ent (session-content 18)) "complete early"))]
                          (t/is-true (str/includes? msg "before its last byte") msg)
                          (t/is-eq [(:patches @s) (:reads @s)] [patches 1] "appends and offset reads")))]
            (doseq [stated [[["upload-offset" "1000"]] []]]
              (early 1 {:append (fn [_ _ _ _] {:status 204 :headers (concat stated (ietf-done ref true))})}))
            (early 0 {:read (fn [s] {:status 200 :headers (concat [["upload-offset" "1000"]] (ietf-done ref true))
                                     :body {"id" "s1" "size" (:size @s) "offset" 1000}})}))))]

     ["H32: a parameter on a header of the IETF dialect changes nothing"
      (fn [ref]
        (when (= "ietf" (:dialect ref))
          (let [stated (fn [s] [["upload-offset" (str (alength ^bytes (:bytes @s)) ";a=1")]
                                ["upload-length" (str (:size @s) ";a")]
                                ["upload-complete" (str (if (:complete @s) "?1" "?0") ";a=\"b;c\"")]
                                ["upload-limit" "max-size=9000;a, max-append-size=2000;a=\"b\""]])
                s (scripted-session ref {:read (fn [s] {:status 200 :headers (stated s)
                                                        :body {"id" "s1" "offset" (alength ^bytes (:bytes @s))}})
                                         :append (fn [s offset body last?]
                                                   (when (= offset (alength ^bytes (:bytes @s)))
                                                     (swap! s #(-> % (update :bytes concat-bytes body) (assoc :complete last?)))
                                                     {:status 204 :headers (stated s)}))})
                [_ ent] (scripted-open ref s)]
            (t/is-true (identical? ent (s-send ref ent (session-content 18))) "the entity")
            (t/is-true (same? (:bytes @s) (session-content 18)) "held")
            (t/is-eq [(:patches @s) (:reads @s)] [3 1] "appends and offset reads"))))]

     ["H33: a server that rewinds after every success fails within attempts"
      (fn [ref]
        (let [s (scripted-session ref {:append (fn [s offset body _]
                                                 (when-not (< 50 (:patches @s))
                                                   (if (not= 0 offset)
                                                     (do (swap! s assoc :bytes (byte-array 0))
                                                         {:status 409 :headers [["upload-offset" "0"]]})
                                                     (do (swap! s assoc :bytes body)
                                                         {:status 204 :headers (concat [["upload-offset" (str (alength ^bytes body))]]
                                                                                       (ietf-done ref false))}))))})
              [_ ent] (scripted-open ref s (session-opts "chunk" 1000 "attempts" 3))]
          (conflicted #(s-send ref ent (session-content 19)) "rewinds")
          (t/is-true (<= (:patches @s) 6) (str "appends sent: " (:patches @s)))))]

     ["H22: a progress callback that throws changes nothing in send()"
      (fn [ref]
        (doseq [[kind make] (concat [["bytes" (fn [_] (session-content 20))]]
                                    (when (has "stream")
                                      [["stream" (fn [c] (client/binary-stream c (chunks-of (session-content 20) 500) {:size SESSION-SIZE}))]]))
                fail [(fn [_] (throw (RuntimeException. "caller bug")))
                      (fn [_] (throw (AssertionError. "caller bug")))]]
          (let [s (scripted-session ref)
                [c ent] (scripted-open ref s (session-opts "chunk" 1000))
                calls (atom 0)]
            (t/is-true (identical? ent (s-send ref ent (make c) nil {"progress" (fn [p] (swap! calls inc) (fail p))})) kind)
            (t/is-true (same? (:bytes @s) (session-content 20)) kind)
            (t/is-eq (:reads @s) 1 kind)
            (t/is-true (pos? @calls) kind))))]

     ["H22: a progress callback that throws does not cut a put()'s body"
      (fn [ref]
        (when (and (= ref (first refs)) (some? write))
          (let [content (byte-array 70000 (byte 7))
                file (str (tmpdir) "/up.bin")]
            (write-file file content)
            (doseq [[kind make] (concat (when (has "stream")
                                          [["stream" (fn [c] (client/binary-stream c (chunks-of content 7000) {:size 70000}))]])
                                        (when (has "fs") [["path" (fn [c] (client/binary-path c file))]]))]
              (let [arrived (atom [])
                    c (via (fn [_ fd]
                             (let [b (vs/getprop fd "body")]
                               (swap! arrived conj (cond (instance? java.io.InputStream b) (alength (.readAllBytes ^java.io.InputStream b))
                                                         (bytes? b) (alength ^bytes b)
                                                         :else 0)))
                             [(json-answer 200 "{}") nil]))
                    [ent h] (handle-of c write)]
                (t/is-true (identical? ent (handle-put h (make c) nil {"progress" (fn [_] (throw (RuntimeException. "caller bug")))})) kind)
                (t/is-eq @arrived [70000] kind))))))]

     ["H35: send() lets the caller's stream go, whatever the end"
      (fn [ref]
        (when (has "stream")
          (doseq [status [410 413]]
            (let [s (scripted-session ref {:append (fn [_ _ _ _] {:status status :body {}})})
                  [c ent] (scripted-open ref s (session-opts "chunk" 1000))
                  [in seen] (caller-stream SESSION-SIZE)]
              (refused #(s-send ref ent (client/binary-stream c in {:size SESSION-SIZE})))
              (t/is-true (:closed @seen) (str status ": the caller's stream was kept"))))
          (let [unread (scripted-session ref {:read (fn [_] {:status 410 :body {}})})
                [c ent] (scripted-open ref unread)
                [in seen] (caller-stream SESSION-SIZE)]
            (t/is-eq (:code (refused #(s-send ref ent (client/binary-stream c in {:size SESSION-SIZE})))) "binary_session_expired" "code")
            (t/is-true (:closed @seen) "the unread stream was kept"))
          (let [s (scripted-session ref)
                [c ent] (scripted-open ref s (session-opts "chunk" 1000) 3000)
                [in seen] (caller-stream SESSION-SIZE)]
            (t/is-true (identical? ent (s-send ref ent (client/binary-stream c in) {:size 3000})) "the entity")
            (t/is-eq (alength ^bytes (:bytes @s)) 3000 "held")
            (t/is-true (:closed @seen) "the longer stream was kept after the send"))))]

     ["H36: a resumed session refuses a source of another size"
      (fn [ref]
        (let [[s token] (session-dropped ref (session-content 21))
              again (s-make (sdk "http://api.test" [] [["system" (jmap [["fetch" (:fetch @s)]])]]) ref)
              patches (:patches @s)]
          (t/is-eq (long (get token "offset")) 1000 "the token's offset")
          (t/is-eq (:code (refused #(s-send ref (s-resume ref again token) (concat-bytes (session-content 21) (session-content 21)))))
                   "binary_resume_invalid" "bigger")
          (t/is-eq (:code (refused #(s-send ref (s-resume ref again token) (session-content 21) {:size 6000})))
                   "binary_resume_invalid" "size option")
          (t/is-eq (:patches @s) patches "appends")
          (let [fresh (scripted-session ref)
                [_ ent] (scripted-open ref fresh)
                told (scripted-session ref {:read (fn [s] {:status 200 :headers [["upload-offset" "0"] ["upload-length" "6000"]]
                                                           :body {"id" "s1" "size" (:size @s) "offset" 0}})})
                [_ opened] (scripted-open ref told)]
            (t/is-eq (:code (refused #(s-send ref ent (session-content 21) {:size 6000}))) "binary_source_refused" "fresh")
            (t/is-eq (:code (refused #(s-send ref opened (session-content 21)))) "binary_source_refused" "told")
            (t/is-eq (+ (:patches @fresh) (:patches @told)) 0 "appends"))))]

     ["H36: a resumed session refuses a source of other content, and takes its own"
      (fn [ref]
        (let [[s token] (session-dropped ref (session-content 22))
              again (s-make (sdk "http://api.test" (session-opts "chunk" 1000) [["system" (jmap [["fetch" (:fetch @s)]])]]) ref)
              patches (:patches @s)]
          (t/is-eq (get token "sha256") (sha256-of (slice (session-content 22) 0 1000)) "the token's digest")
          (t/is-eq (:code (refused #(s-send ref (s-resume ref again token) (session-content 23)))) "binary_resume_invalid" "other content")
          (t/is-eq (:patches @s) patches "appends")
          (let [resumed (s-resume ref again token)]
            (t/is-true (identical? resumed (s-send ref resumed (session-content 22))) "the entity")
            (t/is-true (same? (:bytes @s) (session-content 22)) "held")
            (t/is-eq (get (s-token ref resumed) "sha256") (sha256-of (session-content 22)) "the next digest"))))]

     ["H39: a token naming credentials, another scheme or an unlisted origin is refused"
      (fn [ref]
        (let [token (fn [extra] (merge {"binary$" "session" "entity" (:entity ref) "dialect" (:dialect ref)
                                        "match" {"id" "s1"} "offset" 0 "size" 10} extra))
              ent (s-make (sdk "http://api.test" [["hosts" (vs/jt "cdn.test")]]) ref)]
          (doseq [extra [{"url" "http://user:pw@api.test/upload/s1"} {"url" "ftp://api.test/upload/s1"}
                         {"url" "ftp://cdn.test/upload/s1"} {"url" "javascript:alert(1)"}
                         {"url" "http://elsewhere.test/upload/s1"} {"offset" 11} {"sha256" "not a digest"}]]
            (t/is-eq (:code (refused #(s-resume ref ent (token extra)))) "binary_resume_invalid" (pr-str extra)))
          (doseq [url ["http://api.test/upload/s1" "https://cdn.test/upload/s1"]]
            (t/is-eq (get (s-token ref (s-resume ref ent (token {"url" url}))) "url") url url))))]

     ["H39: a session whose Location is a query alone keeps the path of its create"
      (fn [ref]
        (let [s (scripted-session ref {:location "?upload_id=s1"})
              [_ ent] (scripted-open ref s)]
          (t/is-eq (get (s-token ref ent) "url") (str (first (str/split (:asked @s) #"[?]")) "?upload_id=s1") "url")))]

     ["H39: resume() makes the token's URL and record a secret of the client"
      (fn [ref]
        (let [c (sdk "http://api.test")
              url "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9"
              id "CAPID-o9i8u7y6t5"]
          (s-resume ref (s-make c ref) {"binary$" "session" "entity" (:entity ref) "dialect" (:dialect ref)
                                        "match" {"id" id} "offset" 0 "url" url})
          (let [seen (cleaned c (jmap [["url" url] ["id" id]]))]
            (t/is-true (not (or (str/includes? seen "CAPSIG") (str/includes? seen id))) seen))))]

     ["H39: an append limit below the floor is refused; a limit of zero is none"
      (fn [ref]
        (when (= "ietf" (:dialect ref))
          (doseq [[limit patches] [["500" 0] ["0" 5]]]
            (let [s (scripted-session ref {:read (fn [s] {:status 200
                                                          :headers (concat [["upload-offset" (str (alength ^bytes (:bytes @s)))]
                                                                            ["upload-limit" (str "max-append-size=" limit)]]
                                                                           (ietf-done ref (:complete @s)))
                                                          :body {"id" "s1" "size" (:size @s) "offset" (alength ^bytes (:bytes @s))}})})
                  [_ ent] (scripted-open ref s (session-opts "chunk" 1000))]
              (if (= "500" limit)
                (t/is-true (str/includes? (:msg (conflicted #(s-send ref ent (session-content 24)) "limit")) "500") "names the limit")
                (s-send ref ent (session-content 24)))
              (t/is-eq (:patches @s) patches (str "max-append-size=" limit))))))]

     ["a chunk option of 0 takes the default chunk"
      (fn [ref]
        (let [s (scripted-session ref)
              [_ ent] (scripted-open ref s (session-opts "chunk" 0))]
          (s-send ref ent (session-content 25))
          (t/is-eq (:patches @s) 1 "appends")
          (t/is-true (same? (:bytes @s) (session-content 25)) "held")))]

     ["a source in a field the operation does not declare binary is refused, unsent"
      (fn [ref]
        (let [s (scripted-session ref)
              c (sdk "http://api.test" [] [["system" (jmap [["fetch" (:fetch @s)]])]])
              err (refused #((ens (:entity ref) "create") (s-make c ref) (jmap [["size" 5] ["note" (binary/bytes "x")]]) nil))]
          (t/is-eq (:code err) "binary_source_refused" "code")
          (t/is-eq (:size @s) 0 "nothing created")))]

     ["a source that changes, says more than it has, or is spent is refused"
      (fn [ref]
        (when (and (= ref (first refs)) (some? write))
          (let [calls (atom [])
                c (via (fn [_ fd]
                         (let [b (vs/getprop fd "body")]
                           (swap! calls conj (cond (instance? java.io.InputStream b) (alength (.readAllBytes ^java.io.InputStream b))
                                                   (bytes? b) (alength ^bytes b)
                                                   :else 0)))
                         [(json-answer 200 "{}") nil]))
                h (fn [] (second (handle-of c write)))]
            (when (has "stream")
              (let [err (refused #(handle-put (h) (client/binary-stream c [(byte-array 4000)] {:size 3000})))]
                (t/is-eq (:code err) "binary_source_refused" "more")
                (t/is-true (str/includes? (:msg err) "more than the 3000 bytes") (:msg err)))
              (reset! calls [])
              (let [once (client/binary-stream c [(byte-array 100)] {:size 100})]
                (handle-put (h) once)
                (t/is-eq (:code (refused #(handle-put (h) once))) "binary_source_spent" "spent")
                (t/is-eq @calls [100] "sent once")))
            (when (has "fs")
              (let [file (str (tmpdir) "/grows.bin")]
                (write-file file (byte-array 3000 (byte 1)))
                (let [named (client/binary-path c file)]
                  (java.nio.file.Files/write (.toPath (io/file file)) (byte-array 10 (byte 2))
                                             ^"[Ljava.nio.file.OpenOption;" (into-array java.nio.file.OpenOption [java.nio.file.StandardOpenOption/APPEND]))
                  (let [err (refused #(handle-put (h) named))]
                    (t/is-eq (:code err) "binary_source_refused" "grows")
                    (t/is-true (str/includes? (:msg err) "changed size") (:msg err)))))))))]]))

;; A session the server dropped after its first append, and its token.
(defn- session-dropped [ref content]
  (let [s (scripted-session ref {:append (fn [s _ _ _] (when (= 2 (:patches @s)) {:status 500 :body {}}))})
        [_ ent] (scripted-open ref s (session-opts "chunk" 1000 "attempts" 1))]
    (refused #(s-send ref ent content))
    [s (json-of (s-token ref ent))]))

(def ^:private PUTS #{"H22: a progress callback that throws does not cut a put()'s body"
                      "a source that changes, says more than it has, or is spent is refused"})

(defn- run-session [rec has found]
  (let [refs (sessions)]
    (when (empty? refs)
      (lacking "session" "this SDK declares no upload session"))
    (when (seq refs)
      (let [net {:fault (atom nil) :kept (atom {}) :patches (atom []) :reads (atom []) :other (atom "")}
            ss (session-listener net refs)
            other (other-listener)
            _ (reset! (:other net) (str "http://localhost:" (.getLocalPort ^java.net.ServerSocket other)))
            base (str "http://127.0.0.1:" (.getLocalPort ^java.net.ServerSocket ss))
            cases (session-cases has found net base)
            plugin (fn [ref] (if (= "tus" (:dialect ref)) "session-tus" "session-rufh"))
            ran (atom 0) failed (atom 0)]
        (try
          (doseq [ref refs
                  [nm f] cases
                  :let [named (str/starts-with? nm "send() names")]
                  :when (and (not= named (has (plugin ref))) (or (seq (:write found)) (not (PUTS nm)))
                             (or (not= HELD-ARGUMENTS nm) (seq (session-args ref))))]
            (reset! (:fault net) nil)
            (reset! (:patches net) [])
            (reset! (:reads net) [])
            (swap! ran inc)
            (t/run-check (fn [n ok? msg] (when-not ok? (swap! failed inc)) (rec n ok? msg))
                         (str "binary: session: " (:entity ref) " (" (:dialect ref) "): " nm) #(f ref)))
          (finally
            (try (.close ss) (catch Throwable _ nil))
            (try (.close other) (catch Throwable _ nil))
            (clean-dirs!)))
        (println (str "binary: session ran " @ran " case(s), " @failed " failed"))))))
