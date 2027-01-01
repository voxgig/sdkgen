;; ProjectName SDK binary feature, stream plugin: stream sources, stream()
;; readers, and pipe() into a function or an OutputStream.
(ns sdk.feature.binary.plugin.stream.stream
  (:require [sdk.core :as core]
            [sdk.binary :as binary]))

(defn- raise [ctx code msg] (core/sdk-throw (core/ctx-error ctx code msg)))

(defn- chunks-of [stream]
  (if (instance? java.io.InputStream stream)
    (let [^java.io.InputStream in stream
          step (fn step [] (lazy-seq (let [buf (byte-array 65536) n (.read in buf)]
                                       (when-not (neg? n) (cons (java.util.Arrays/copyOf buf n) (step))))))]
      (step))
    (map binary/to-bytes stream)))

;; Content read as it is sent, once: an InputStream or a seq of byte arrays
;; or strings. It is never buffered to be sent again.
(defn source [ctx stream opts]
  (let [size (binary/opt opts "size")
        nm (binary/opt opts "name")
        t (binary/opt opts "type")
        spent (atom false)]
    (when-not (or (instance? java.io.InputStream stream) (and (seqable? stream) (not (string? stream)) (not (bytes? stream))))
      (raise ctx "binary_source_refused" "binary-stream takes an InputStream or a seq of byte arrays."))
    (when (and (some? size) (not (and (integer? size) (>= size 0))))
      (raise ctx "binary_source_refused" "The size given to binary-stream is not a whole number of bytes."))
    (sdk.binary.BinarySource.
     "stream" nil (when (string? nm) nm) (when (and (string? t) (not= "" t)) t) size false
     ;; From an offset, the bytes before it are read and dropped: a stream
     ;; cannot seek, and is read once either way.
     (fn open
       ([octx] (open octx 0))
       ([octx offset]
        (when @spent
          (raise octx "binary_source_spent" "A stream source is read once, and this one has been: build a new one to send it again."))
        (reset! spent true)
        ;; A caller's stream is let go when the request ends, read or not.
        (when (instance? java.io.InputStream stream) (core/on-release! octx #(.close ^java.io.InputStream stream)))
        (letfn [(step [cs n]
                  (lazy-seq
                   (if-let [cs (seq cs)]
                     (let [^bytes chunk (first cs) n (+ n (alength chunk))
                           ;; The source may fill the same array again when it is asked for more.
                           ^bytes chunk (if (and (some? size) (= n size)) (aclone chunk) chunk)
                           skip (max 0 (- offset (- n (alength chunk))))]
                       ;; A request is whole with the bytes declared, so the last go once
                       ;; the source has ended.
                       (when (and (some? size) (or (> n size) (and (= n size) (some #(pos? (alength ^bytes %)) (rest cs)))))
                         (raise octx "binary_source_refused" (str "A stream source gave more than the " size " bytes it declared.")))
                       (if (< skip (alength chunk))
                         (cons (if (zero? skip) chunk (java.util.Arrays/copyOfRange chunk (int skip) (alength chunk)))
                               (step (rest cs) n))
                         (step (rest cs) n)))
                     (when (and (some? size) (not= n size))
                       (raise octx "binary_source_refused" (str "A stream source gave " n " of the " size " bytes it declared."))))))]
          (step (chunks-of stream) 0))))
     spent)))

;; A download as it arrives, one chunk in memory: a seq whose last read
;; verifies the length and the digest. It does not resume.
(defn readable [chunks ^java.util.Map transfer]
  (with-meta
    (concat chunks (lazy-seq ((.get transfer "tick") true) nil))
    {:info (fn [] (.get transfer "info"))
     :cancel (fn [] (let [c (.get transfer "cancel")] (when (fn? c) (c))))}))

;; What stream() read: its TransferInfo.
(defn info [reader] ((:info (meta reader))))

;; Releases the connection of a reader left unread.
(defn cancel [reader] ((:cancel (meta reader))))

;; Where pipe() writes: a function called per chunk, or an OutputStream.
(defn sink [ctx target]
  (cond
    (fn? target)
    {:state nil :write (fn [st chunk] (target chunk) st) :commit (fn [_] nil) :abort (fn [_] nil)}

    (instance? java.io.OutputStream target)
    {:state target
     :write (fn [^java.io.OutputStream out ^bytes chunk] (.write out chunk 0 (alength chunk)) out)
     :commit (fn [^java.io.OutputStream out] (.flush out))
     :abort (fn [_] nil)}

    :else (raise ctx "binary_sink_required" "pipe() takes a function of one chunk or an OutputStream.")))

(def plugin {:name "stream" :source source :readable readable :sink sink})
