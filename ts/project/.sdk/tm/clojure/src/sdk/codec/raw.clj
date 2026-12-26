;; ProjectName SDK raw codec: a success body read whole, to the buffer limit.
(ns sdk.codec.raw
  (:refer-clojure :exclude [read])
  (:require [voxgig.struct :as vs]
            [clojure.string :as str]
            [sdk.core :as core]))

(defn max-buffer [ctx] (core/buffer-max ctx))

(defn- too-large [ctx code max declared]
  (core/ctx-error ctx code (str "response: body " (if (nil? declared) "is longer than"
                                                       (str "of " declared " bytes exceeds"))
                                " " (:path (core/OPTION "limit.buffer")) " (" max " bytes)")))

;; The transport's bytes where it kept them beside the text it decoded; a
;; body that arrives in chunks is a stream or a sequence of chunks.
(defn- chunks [response]
  (let [read (core/oget response :bytes)
        stream (core/oget response :stream)
        body (cond (some? stream) stream (fn? read) (read) :else (core/oget response :body))]
    (cond
      (nil? body) []
      (bytes? body) [body]
      (string? body) [(.getBytes ^String body "UTF-8")]
      (instance? java.io.InputStream body)
      (let [^java.io.InputStream in body
            step (fn step [] (lazy-seq (let [buf (byte-array 8192) n (.read in buf)]
                                         (when (pos? n) (cons (java.util.Arrays/copyOf buf n) (step))))))]
        (step))
      ;; One chunk at a time: a chunked seq would pull past the bound.
      :else ((fn step [cs] (lazy-seq (when-let [cs (seq cs)]
                                       (let [c (first cs)]
                                         (cons (if (bytes? c) c (.getBytes (str c) "UTF-8")) (step (rest cs)))))))
             body))))

;; Releases a body left unread.
(defn cancel [response] (core/cancel-body response))

;; [bytes nil] or [nil err]: refused by the declared length before a byte is
;; pulled, else by the count as it arrives. A file (`strict`) is also held to
;; its declared length, and a read that fails is truncated.
(defn read-bounded
  ([ctx response max code] (read-bounded ctx response max code false))
  ([ctx response max code strict]
   (let [declared (core/header-integer (core/oget response :headers) "content-length")
         length (when (and strict (integer? declared)) declared)]
     (cond
       (= :unfit declared)
       (do (cancel response) [nil (core/ctx-error ctx code "response: body declares a length that does not fit a safe integer")])

       (and (integer? declared) (< max declared))
       (do (cancel response) [nil (too-large ctx code max declared)])

       :else
       (let [out (java.io.ByteArrayOutputStream.)
             pull (fn [cs n] (try [(seq cs) nil]
                                  (catch Throwable e [nil (core/body-failure ctx e n length)])))]
         (loop [cs (chunks response) n 0]
           (let [[s err] (pull cs n)]
             (cond
               err (do (cancel response) [nil err])
               s (let [^bytes c (first s)
                       n (+ n (alength c))]
                   (cond
                     (core/length-failure ctx n length false) (do (cancel response) [nil (core/length-failure ctx n length false)])
                     (< max n) (do (cancel response) [nil (too-large ctx code max nil)])
                     :else (do (.write out c 0 (alength c)) (recur (rest s) n))))
               :else (if-let [e (core/length-failure ctx n length true)]
                       [nil e]
                       [(.toByteArray out) nil])))))))))

;; Text into the record under `$body`, and as the result's text; bytes only
;; into a binary handle's read, never into the record.
(defn read [ctx]
  (let [response (core/oget ctx :response)
        result (core/oget ctx :result)
        transfer (core/oget (core/oget ctx :ctrl) :transfer)
        max (max-buffer ctx)
        take (when (vs/ismap transfer) (vs/getprop transfer "receive"))]
    (cond
      ;; The binary feature's sink copy, when a transfer of its own asks.
      (fn? take)
      (let [err (take ctx response)]
        (when (some? err) (core/oset! result :err err)))

      (true? (vs/getprop (vs/getprop (core/oget ctx :point) "response") "binary"))
      (do (core/oset! result :body nil)
          (when (and (vs/ismap transfer) (= "read" (vs/getprop transfer "direction")))
            ;; The rules the binary feature holds a file to, by the same functions.
            (let [[bs err] (try (core/answered-status ctx response)
                                (core/answered-file ctx (core/oget response :headers) true)
                                (read-bounded ctx response max "binary_too_large" true)
                                (catch clojure.lang.ExceptionInfo e
                                  (cancel response)
                                  [nil (or (core/ex->sdk e) (throw e))]))]
              (if err (core/oset! result :err err) (.put ^java.util.Map transfer "bytes" bs)))))

      :else
      (let [[bs err] (read-bounded ctx response max "response_too_large")]
        (if err
          (core/oset! result :err err)
          (let [text (String. ^bytes bs "UTF-8")]
            (core/oset! result :body (vs/jm "$body" text))
            (core/oset! result :text text)))))
    result))
