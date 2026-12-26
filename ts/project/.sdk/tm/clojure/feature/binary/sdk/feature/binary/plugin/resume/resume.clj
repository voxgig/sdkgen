;; ProjectName SDK binary feature, resume plugin: a broken save() asked again
;; from where it stopped with If-Range, restarted where the file changed,
;; never joining two versions; and the token that resumes a kept partial
;; later. The feature hands it what it needs as plain functions (`env`), so
;; neither names the other.
(ns sdk.feature.binary.plugin.resume.resume
  (:require [clojure.string :as str]
            [voxgig.struct :as vs]
            [sdk.core :as core]))

(def ^:private ATTEMPTS 5)

;; Failures another attempt cannot mend.
(def ^:private FINAL #{"binary_truncated" "binary_too_large" "binary_digest_mismatch" "binary_type_unexpected"
                       "binary_changed" "binary_range_ignored" "binary_resume_invalid" "binary_path_refused"
                       "binary_exists" "request_aborted"})

;; Only a strong validator names one version of a file.
(defn- strong? [etag] (and (string? etag) (boolean (re-matches #"\"[^\"]*\"" (str/trim etag)))))

;; Plain data with string keys, whatever map or list carried it.
(defn- plain [v]
  (cond
    (instance? java.util.Map v) (into {} (map (fn [^java.util.Map$Entry e]
                                                (let [k (.getKey e)] [(if (keyword? k) (name k) (str k)) (plain (.getValue e))]))
                                              (.entrySet ^java.util.Map v)))
    (instance? java.util.List v) (mapv plain v)
    :else v))

(defn- raise [ctx code msg] (core/sdk-throw (core/ctx-error ctx code msg)))

;; A response's release runs once, whoever asks for it first.
(defn- once! [response]
  (when (instance? clojure.lang.IAtom response)
    (swap! response update :cancel
           (fn [release]
             (when (fn? release)
               (let [done (java.util.concurrent.atomic.AtomicBoolean. false)]
                 (fn [] (when (.compareAndSet done false true) (release))))))))
  response)

(defn- invalid [ctx why]
  (core/ctx-error ctx "binary_resume_invalid" (str "The resume token does not fit this download: " why ".")))

;; A partial answer that continues a partial file: the same strong
;; validator, from the offset, to the end of the file. The file's length, or
;; nil where it does not continue; one not yet known is the answer's.
(defn- continues [env res offset total etag]
  (let [h (core/oget res :headers)
        r (core/content-range ((:header env) h "content-range"))]
    (when (and (= 206 (core/oget res :status)) (strong? etag)
               (= etag (str/trim ((:header env) h "etag")))
               (some? r) (= offset (:first r)))
      (let [end (or total (:total r) (inc (:last r)))]
        (when (and (or (nil? total) (= total (:total r))) (= (dec end) (:last r)))
          end)))))

;; A token the caller kept, checked against the call that would use it.
(defn check [ctx token call]
  (let [t (plain token)
        offset (get t "offset")
        size (get t "size")
        sha (get t "sha256")
        match (or (:match call) {})
        ;; The token an error carries is a cleaned copy, its match too.
        matches (set (map plain [match (core/ucall ctx :clean match)]))
        refuse #(core/sdk-throw (invalid ctx %))]
    (cond
      (not (and (map? t) (= "resume" (get t "binary$")))) (refuse "it is not a resume token")
      (or (not= (get t "entity") (:entity call)) (not= (get t "slot") (:slot call))) (refuse "it is for another entity or slot")
      (not (contains? matches (plain (or (get t "match") {})))) (refuse "it is for another record")
      (not (strong? (get t "etag"))) (refuse "it holds no strong validator")
      (not (and (integer? offset) (integer? size) (<= 1 offset) (< offset size) (<= size core/SAFE)))
      (refuse "its offset is not within its size")
      (not (and (string? sha) (re-matches #"[A-Za-z0-9+/]{43}=" sha))) (refuse "it does not bind its partial file's content")
      :else {"binary$" "resume" "entity" (get t "entity") "match" (plain (or (get t "match") {})) "slot" (get t "slot")
             "part" (str (get t "part")) "offset" (long offset) "size" (long size) "etag" (get t "etag") "sha256" sha})))

(defn- code-of [f]
  (cond (core/sdk-error? f) (str (:code f))
        (instance? Throwable f) (str (:code (core/ex->sdk f)))
        :else ""))

;; A failure as the SDK's error: its own refusal as it is, anything else a
;; truncated transfer.
(defn- failure-of [ctx f offset total]
  (cond
    (core/sdk-error? f) (core/body-failure ctx (core/sdk-ex f) offset total)
    (instance? Throwable f) (core/body-failure ctx f offset total)
    :else (core/ctx-error ctx "binary_truncated" (str "The transfer stopped after " offset
                                                      (when (some? total) (str " of " total)) " bytes."))))

;; A download into a file that survives a broken body: asked again from the
;; verified offset with If-Range, appended where the answer is the same
;; version, restarted from zero where it is not, and never a file that joins
;; one version to another. Runs in the receive step, so the operation is
;; still one.
(defn receive [env ctx response ^java.util.Map transfer expect out]
  (let [option (:option env)
        from (get transfer "resumeFrom")
        ;; A range the caller asked for is one answer, never resumed.
        attempts (if (and (some? (get transfer "range")) (nil? from)) 1 (core/numeric-option (option "attempts") ATTEMPTS 1))
        restart (not (false? (option "restart")))
        hasher (fn [digest] (when (and digest (:hasher env)) ((:hasher env) (get digest "algorithm"))))
        header (fn [r nm] ((:header env) (core/oget r :headers) nm))
        slot (get transfer "slot")
        st (volatile! (:state out))
        res (volatile! (once! response))
        etag (volatile! (str/trim (header response "etag")))
        total (volatile! (:length expect))
        digest (volatile! (:digest expect))
        ex (volatile! expect)
        offset (volatile! 0)
        ;; A continuation's own digest: of its part, never of the file.
        part (volatile! nil)
        hash (volatile! nil)
        aborted? #(core/cancelled? (core/oget (core/oget ctx :ctrl) :signal))
        resumable? (fn [kind f] (and (some? f) (or (= :short kind) (not (FINAL (code-of f)))) (not (aborted?))))

        fail (fn [failure]
               (let [err (failure-of ctx failure @offset @total)
                     ;; A partial is kept only while it holds exactly the bytes its token binds.
                     keep (and (true? (get transfer "keepPartial")) (pos? @offset) (= @offset ((:size out)))
                               (strong? @etag) (some? @total) (< @offset @total)
                               (not= "binary_digest_mismatch" (:code err)))]
                 ((:cancel env) @res)
                 (if keep
                   (let [token {"binary$" "resume" "entity" (:entity env) "match" (:match env) "slot" slot
                                "part" (:part out) "offset" @offset "size" @total "etag" @etag "sha256" ((:sha256 out))}]
                     ((:keep out) @st)
                     ((:keep-token env) slot token)
                     (core/sdk-throw (assoc err :resume token)))
                   (do ((:abort out) @st)
                       ((:drop-token env) slot (:part out))
                       (core/sdk-throw err)))))

        ;; The Content-Digest a continuation offers, checked over its own bytes.
        part-of (fn [answer]
                  (let [offered (when (and (= "" (core/content-coding (core/oget answer :headers))) (:hasher env))
                                  ((:offered-digest env) (header answer "content-digest")))]
                    (when (true? (get offered "invalid"))
                      (fail (core/ctx-error ctx "binary_digest_mismatch" (str "The server's " (get offered "algorithm")
                                                                              " digest is not a base64 value."))))
                    (vreset! part (when offered {:digest offered :hash (hasher offered)}))))

        ;; A whole answer (a 200) replaces whatever the partial held.
        whole (fn [answer e]
                (vreset! st ((:truncate out) @st))
                (vreset! offset 0)
                (vreset! total (:length e))
                (vreset! digest (:digest e))
                (vreset! etag (str/trim (header answer "etag"))))

        ;; An answer the loop leaves behind is let go as it is replaced.
        adopt (fn [next]
                ((:cancel env) @res)
                (vreset! res (once! next)))

        ;; One answer's body appended to the partial: nil when it is whole,
        ;; else [kind failure]. The answer is let go however its body ends,
        ;; before the rest is asked for.
        drain (fn []
                (let [answer @res]
                  (try
                    (loop [cs ((:body-chunks env) answer)]
                      (let [s (try (seq cs) (catch Throwable e e))]
                        (cond
                          (instance? Throwable s) [:failed s]
                          (nil? s) (when (and (some? @total) (not= @offset @total))
                                     [:short (core/ctx-error ctx "binary_truncated" (str "The server sent " @offset " of the "
                                                                                         @total " bytes it declared."))])
                          :else
                          (let [^bytes chunk (first s)
                                n (+ @offset (alength chunk))
                                {:keys [cap cap-name]} @ex]
                            (cond
                              (and (some? @total) (< @total n))
                              [:failed (core/ctx-error ctx "binary_truncated" (str "The server sent more than the " @total " bytes it declared."))]
                              (and (number? cap) (< cap n))
                              [:failed (core/ctx-error ctx "binary_too_large" (str "response: body is longer than " cap-name " (" (long cap) " bytes)"))]
                              :else
                              (let [w (try (vreset! st ((:write out) @st chunk)) nil (catch Throwable e e))]
                                (if w
                                  [:failed w]
                                  (do (when @hash ((:update @hash) chunk))
                                      (when-let [h (:hash @part)] ((:update h) chunk))
                                      (vreset! offset n)
                                      (.put transfer "count" n)
                                      ((get transfer "tick") false)
                                      ;; Checked before the next chunk is pulled, as the feature's own copy
                                      ;; does, since a pull can wait on the wire.
                                      (if (aborted?)
                                        [:failed (core/ctx-error ctx "request_aborted" "request aborted by its signal")]
                                        (recur (rest s)))))))))))
                    (finally ((:cancel env) answer)))))

        ;; The rest of the file asked again through the transport seam, from
        ;; what is verified so far: the answer, or what failed.
        again (fn []
                (let [[def err] (core/ucall ctx :make-fetch-def)]
                  (if err
                    err
                    (let [headers (vs/jm)]
                      (doseq [item (or (vs/items (vs/getprop def "headers")) [])]
                        (let [k (vs/getprop item 0)]
                          (when-not (#{"range" "if-range"} (core/lower (str k)))
                            (.put ^java.util.Map headers k (vs/getprop item 1)))))
                      (.put ^java.util.Map headers "range" (str "bytes=" @offset "-" (when (some? @total) (dec @total))))
                      (.put ^java.util.Map headers "if-range" @etag)
                      (.put ^java.util.Map def "headers" headers)
                      (try
                        (let [[r e] (core/ucall ctx :fetcher (vs/getprop def "url") def)]
                          ;; A transport may return an answer beside its error.
                          (cond (some? e) (do ((:cancel env) r) e)
                                (vs/ismap r) (core/make-response r)
                                :else (core/ctx-error ctx "request_no_response" "response: undefined")))
                        (catch Throwable e e))))))

        ;; Asked again until an answer continues or restarts the file; the
        ;; attempt it was.
        ask (fn [attempt failure]
              (loop [attempt attempt]
                (.put transfer "attempt" attempt)
                (let [next (again)]
                  (cond
                    (not (instance? clojure.lang.IAtom next))
                    (do (when (or (<= attempts attempt) (and (some? next) (not (resumable? nil next))))
                          (fail (or next failure)))
                        (recur (inc attempt)))

                    (= 206 (core/oget next :status))
                    (do (adopt next)
                        (let [end (continues env next @offset @total @etag)]
                          (when (nil? end)
                            (fail (core/ctx-error ctx "binary_truncated" "The server answered a resume with a range other than the rest of the file.")))
                          (vreset! total end)
                          (.put transfer "total" end))
                        (try (core/answered-file ctx (core/oget next :headers) (not (false? (option "identity"))))
                             (catch Throwable e (fail e)))
                        (part-of next)
                        (.put transfer "restarted" false)
                        attempt)

                    (= 200 (core/oget next :status))
                    (do (adopt next)
                        (when (and (not restart) (not= @etag (str/trim (header next "etag"))))
                          (fail (core/ctx-error ctx "binary_changed" "The file changed during the download, and this SDK does not restart one (option restart: false).")))
                        (let [asked (.remove transfer "range")
                              e (try ((:expect env) ctx next transfer)
                                     (catch Throwable e (fail e))
                                     (finally (when (some? asked) (.put transfer "range" asked))))]
                          (vreset! part nil)
                          (try (whole next e)
                               (catch Throwable err
                                 ;; Thrown as it is, past fail: the answer in hand and the
                                 ;; partial are still let go.
                                 ((:cancel env) @res)
                                 ((:abort out) @st)
                                 ((:drop-token env) slot (:part out))
                                 (throw err)))
                          (vreset! ex e)
                          (vreset! hash (hasher @digest))
                          (.put transfer "total" @total)
                          (.put transfer "count" 0)
                          (.put transfer "restarted" true)
                          attempt))

                    :else
                    (do (adopt next)
                        (fail (core/ctx-error ctx "binary_truncated"
                                              (str "The download broke at " @offset (when (some? @total) (str " of " @total))
                                                   " bytes, and a resume was answered with status " (core/oget next :status) "."))))))))]

    ;; A token's partial takes only its continuation, or a whole file where a
    ;; restart is allowed; anything else leaves it as it was.
    (when from
      (cond
        (some? (continues env response (get from "offset") (get from "size") (get from "etag")))
        (let [d (when-not (true? (:coded expect)) ((:offered-digest env) (header response "repr-digest")))]
          (vreset! offset (get from "offset"))
          (vreset! total (get from "size"))
          (when (true? (get d "invalid"))
            (fail (core/ctx-error ctx "binary_digest_mismatch" (str "The server's " (get d "algorithm") " digest is not a base64 value."))))
          (vreset! digest (when (:hasher env) d))
          ;; Only a digest of the whole file can stand for it.
          (when (and (nil? @digest) (true? (option "requireDigest")))
            ((:cancel env) response)
            ((:keep out) @st)
            (raise ctx "binary_digest_required" (str "The server offered no digest of the whole file with the rest of it, "
                                                     "and this SDK requires one (option " (core/feature-path "binary" "requireDigest") ").")))
          (part-of response)
          (.put transfer "restarted" false))

        (or (= 206 (core/oget response :status)) (not restart))
        (do ((:cancel env) response)
            ((:keep out) @st)
            (core/sdk-throw (cond (= 206 (core/oget response :status)) (invalid ctx "the server answered a range other than the rest of the file")
                                  (not= @etag (get from "etag")) (core/ctx-error ctx "binary_changed" "The file changed since the partial was kept.")
                                  :else (invalid ctx "the server answered the whole file where the rest was asked for"))))

        :else
        (do (try (whole response expect) (catch Throwable e (fail e)))
            (.put transfer "restarted" true))))

    (vreset! hash (hasher @digest))
    (when (and @hash (pos? @offset))
      (doseq [chunk ((:read out))] ((:update @hash) chunk)))
    (.put transfer "total" @total)
    (.put transfer "count" @offset)

    (loop [attempt 1]
      (.put transfer "attempt" attempt)
      (when-let [[kind failure] (drain)]
        (when (or (not (resumable? kind failure)) (zero? @offset) (not (strong? @etag)) (<= attempts attempt))
          (fail failure))
        (recur (ask (inc attempt) failure))))

    (when-let [{d :digest h :hash} @part]
      (when (and h (not= ((:final h)) (get d "value")))
        (fail (core/ctx-error ctx "binary_digest_mismatch" (str "The rest of the file does not match its " (get d "algorithm") " digest.")))))

    (cond
      @hash
      (do (when (not= ((:final @hash)) (get @digest "value"))
            (fail (core/ctx-error ctx "binary_digest_mismatch" (str "The file does not match its " (get @digest "algorithm") " digest."))))
          (.put transfer "info" (assoc (or (get transfer "info") {}) "digest" {"algorithm" (get @digest "algorithm") "verified" true})))
      @digest
      (.put transfer "info" (assoc (or (get transfer "info") {}) "digest" {"algorithm" (get @digest "algorithm") "verified" false})))

    (try ((:commit out) @st)
         (catch Throwable e ((:abort out) @st) (throw e)))
    ((:drop-token env) slot (:part out))
    nil))

(def plugin {:name "resume" :check check :receive receive})
