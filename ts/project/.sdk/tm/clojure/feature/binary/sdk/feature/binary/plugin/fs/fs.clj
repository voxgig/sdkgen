;; ProjectName SDK binary feature, fs plugin: path sources, save and
;; save-into, atomic writes. The only code in this SDK that opens a file.
(ns sdk.feature.binary.plugin.fs.fs
  (:require [clojure.string :as str]
            [sdk.core :as core]
            [sdk.binary :as binary]
            [sdk.feature.binary.BinaryFeature :as engine])
  (:import [java.nio.file Files LinkOption Path Paths StandardCopyOption StandardOpenOption
            FileAlreadyExistsException NoSuchFileException]
           [java.nio.file.attribute PosixFilePermissions FileAttribute]))

(def ^:private CHUNK 65536)

(def ^:private NOFOLLOW (into-array LinkOption [LinkOption/NOFOLLOW_LINKS]))

(defn- raise [ctx code msg] (core/sdk-throw (core/ctx-error ctx code msg)))

(defn- path-of ^Path [^String p] (Paths/get p (make-array String 0)))

;; A filesystem failure as the SDK's error: a fixed message naming the cause
;; by its errno where Java says which, else by its class, never a path.
(defn- errno [^Throwable e]
  (let [reason (when (instance? java.nio.file.FileSystemException e) (str (.getReason ^java.nio.file.FileSystemException e)))]
    (cond
      (instance? NoSuchFileException e) "ENOENT"
      (instance? FileAlreadyExistsException e) "EEXIST"
      (instance? java.nio.file.AccessDeniedException e) "EACCES"
      (instance? java.nio.file.NotDirectoryException e) "ENOTDIR"
      (and reason (re-find #"(?i)name too long" reason)) "ENAMETOOLONG"
      (and reason (re-find #"(?i)not a directory" reason)) "ENOTDIR"
      (and reason (re-find #"(?i)no space" reason)) "ENOSPC"
      (and reason (re-find #"(?i)symbolic links" reason)) "ELOOP"
      :else (.getSimpleName (class e)))))

(defn- failed [ctx code what ^Throwable e]
  (core/sdk-throw (vary-meta (core/ctx-error ctx code (str what " (" (errno e) ").")) assoc :cause e)))

(defmacro ^:private guard [ctx code what & body]
  `(try ~@body
        (catch clojure.lang.ExceptionInfo e# (throw e#))
        (catch Throwable e# (failed ~ctx ~code ~what e#))))

(defn- attrs [^Path p follow]
  (Files/readAttributes p java.nio.file.attribute.BasicFileAttributes
                        ^"[Ljava.nio.file.LinkOption;" (if follow (make-array LinkOption 0) NOFOLLOW)))

(declare read-file place*)

;; A file's identity across a rename: its key where the platform gives one,
;; else its creation time. Windows gives no key, and there a file that takes
;; a name another just left inherits its creation time (tunneling), so
;; without a key the last write is compared as well.
(defn- identity-of [^java.nio.file.attribute.BasicFileAttributes a]
  (or (.fileKey a) (.creationTime a)))

(defn- unwritten? [^java.nio.file.attribute.BasicFileAttributes now ^java.nio.file.attribute.BasicFileAttributes was]
  (or (some? (.fileKey now)) (= (.lastModifiedTime now) (.lastModifiedTime was))))

;; A local file the caller named in their own code. The only reader of a
;; path in the SDK: a string anywhere else is content.
(defn source [ctx path opts]
  (when-not (and (string? path) (not= "" path))
    (raise ctx "binary_source_refused" "binary-path takes the path of a file."))
  (let [p (path-of path)
        ^java.nio.file.attribute.BasicFileAttributes named
        (guard ctx "binary_source_refused" "The file given to binary-path cannot be opened" (attrs p true))
        nm (binary/opt opts "name")
        t (binary/opt opts "type")]
    (when-not (.isRegularFile named) (raise ctx "binary_source_refused" "The path given to binary-path is not a file."))
    (sdk.binary.BinarySource.
     "path" nil (if (string? nm) nm (str (.getFileName p))) (when (and (string? t) (not= "" t)) t) (.size named) true
     (fn ([octx] (read-file octx p named 0)) ([octx offset] (read-file octx p named offset)))
     nil)))

;; Exactly the file named at construction, in chunks, from an offset (its
;; channel positioned there). Its type is read again just before the open,
;; which a FIFO would block (the JVM opens no file without blocking), so the
;; remaining window is the platform's; its identity and size are read once
;; more after it. The channel is let go when the request ends, read or not.
(defn- read-file [ctx ^Path p ^java.nio.file.attribute.BasicFileAttributes named offset]
  (let [refuse #(raise ctx "binary_source_refused" %)
        size (.size named)]
    (lazy-seq
     (let [^java.nio.file.attribute.BasicFileAttributes before
           (guard ctx "binary_source_refused" "The file given to binary-path cannot be opened" (attrs p true))
           _ (when-not (.isRegularFile before) (refuse "The path given to binary-path is no longer the file it named."))
           ^java.nio.channels.SeekableByteChannel ch
           (guard ctx "binary_source_refused" "The file given to binary-path cannot be opened"
                  (Files/newByteChannel p (make-array java.nio.file.OpenOption 0)))
           _ (core/on-release! ctx #(.close ch))
           ^java.nio.file.attribute.BasicFileAttributes now
           (guard ctx "binary_source_refused" "The file given to binary-path cannot be read" (attrs p true))]
       (when-not (and (.isRegularFile now) (= (identity-of now) (identity-of named)))
         (.close ch) (refuse "The path given to binary-path is no longer the file it named."))
       (when (not= size (.size now))
         (.close ch) (refuse "The file given to binary-path changed size since it was named."))
       (when-not (unwritten? now named)
         (.close ch) (refuse "The path given to binary-path is no longer the file it named."))
       (guard ctx "binary_source_refused" "The file given to binary-path cannot be read" (.position ch (long (min offset size))))
       ((fn step [left]
          (lazy-seq
           (if (<= left 0)
             (do (.close ch) nil)
             (let [buf (java.nio.ByteBuffer/allocate (int (min CHUNK left)))
                   n (guard ctx "binary_source_refused" "The file given to binary-path cannot be read" (.read ch buf))]
               (when (<= n 0) (.close ch) (refuse "The file given to binary-path changed size since it was named."))
               (cons (java.util.Arrays/copyOf (.array buf) n) (step (- left n)))))))
        (- size (min offset size)))))))

(defn- kind-name [^Path p]
  (cond (Files/isSymbolicLink p) "link" (Files/isDirectory p NOFOLLOW) "directory" :else "special file"))

(defn- exists [ctx] (raise ctx "binary_exists" "The destination exists; pass :overwrite true to replace it."))

;; The caller's destination, checked whole before any request: its directory
;; must be one, and a link, a directory or a special file there is refused;
;; an existing file is kept unless overwrite.
(defn target [ctx path opts]
  (when-not (and (string? path) (not= "" path))
    (raise ctx "binary_path_refused" "save() takes the path of the file to write."))
  (let [p (guard ctx "binary_path_refused" "The destination cannot be inspected" (.toAbsolutePath (path-of path)))
        ^java.nio.file.attribute.BasicFileAttributes parent
        (guard ctx "binary_path_refused" "The destination's directory cannot be used" (attrs (.getParent p) true))]
    (when-not (.isDirectory parent) (raise ctx "binary_path_refused" "The destination's directory is not a directory."))
    (when (< 255 (alength (.getBytes (str (.getFileName p)) "UTF-8")))
      (raise ctx "binary_path_refused" "The destination cannot be inspected (ENAMETOOLONG)."))
    (cond
      (not (guard ctx "binary_path_refused" "The destination cannot be inspected" (Files/exists p NOFOLLOW))) p
      (or (Files/isSymbolicLink p) (not (Files/isRegularFile p NOFOLLOW)))
      (raise ctx "binary_path_refused" (str "The destination is a " (kind-name p) ", which a download never writes through."))
      (true? (get opts "overwrite")) p
      :else (exists ctx))))

(defn directory [ctx dir]
  (let [real (try (.toRealPath (path-of (str dir)) (make-array LinkOption 0)) (catch Exception _ nil))]
    (if (and real (Files/isDirectory real (make-array LinkOption 0)))
      real
      (raise ctx "binary_path_refused" "save-into() takes an existing directory."))))

;; A name joined to the directory, which the result must stay inside.
(defn inside [ctx ^Path dir ^String nm]
  (let [file (.normalize (.resolve dir nm))]
    (if (and (not (#{"" "." ".."} nm)) (= dir (.getParent file)) (= nm (str (.getFileName file))))
      (str file)
      (raise ctx "binary_path_refused" "The file name does not stay inside the directory."))))

;; The start of every partial file of a destination. The base inside the
;; partial's name is cut so the whole fits a 255-byte name.
(defn- part-prefix [^Path file] (str "." (engine/cut-utf8 (str (.getFileName file)) 232) "."))

(def ^:private PART-TAIL #"[0-9a-f]{16}\.part")

(defn- part-of ^Path [^Path file]
  (let [bs (byte-array 8)]
    (.nextBytes (java.security.SecureRandom.) bs)
    (.resolveSibling file (str (part-prefix file) (apply str (map #(format "%02x" (bit-and (int %) 0xff)) bs)) ".part"))))

;; Owner-only where the file system is POSIX; elsewhere (Windows) the mode is
;; left to the platform and exclusive creation still holds.
(defn- create-part [^Path part]
  (let [posix (contains? (.supportedFileAttributeViews (.getFileSystem part)) "posix")
        attrs (if posix
                (into-array FileAttribute [(PosixFilePermissions/asFileAttribute (PosixFilePermissions/fromString "rw-------"))])
                (make-array FileAttribute 0))]
    (Files/createFile part attrs)))

(defn- lstat [^Path p] (try (attrs p false) (catch Throwable _ nil)))

;; The file a sink wrote, still under its name: never a link, never another.
(defn- ours? [^Path p id]
  (let [^java.nio.file.attribute.BasicFileAttributes now (lstat p)]
    (and (some? now) (.isRegularFile now) (= id (.fileKey now)))))

(defn- unchanged? [^java.nio.file.attribute.BasicFileAttributes now ^java.nio.file.attribute.BasicFileAttributes was]
  (and (some? now) (.isRegularFile now) (= (.size now) (.size was))
       (= (.lastModifiedTime now) (.lastModifiedTime was))))

(defn- place [ctx ^Path part ^Path file opts]
  (guard ctx "binary_path_refused" "The download cannot be moved into place" (place* ctx part file opts)))

(defn- place* [ctx ^Path part ^Path file opts]
  (if (true? (get opts "overwrite"))
    (do (when (and (Files/exists file NOFOLLOW) (or (Files/isSymbolicLink file) (not (Files/isRegularFile file NOFOLLOW))))
          (raise ctx "binary_path_refused" "The destination became a link or a directory."))
        (Files/move part file (into-array java.nio.file.CopyOption [StandardCopyOption/REPLACE_EXISTING StandardCopyOption/ATOMIC_MOVE])))
    (try
      (Files/createLink file part)
      (Files/delete part)
      (catch FileAlreadyExistsException _ (exists ctx))
      ;; No hard links here: check, then move without replacing.
      (catch UnsupportedOperationException _
        (try (Files/move part file (make-array java.nio.file.CopyOption 0))
             (catch FileAlreadyExistsException _ (exists ctx))))
      (catch java.nio.file.FileSystemException e
        (if (instance? FileAlreadyExistsException e)
          (exists ctx)
          (try (Files/move part file (make-array java.nio.file.CopyOption 0))
               (catch FileAlreadyExistsException _ (exists ctx))))))))

(defn- closer [^java.nio.channels.FileChannel ch]
  (let [done (atom false)]
    (fn [] (when (compare-and-set! done false true) (.close ch)))))

(defn- sha256-of [^java.security.MessageDigest md]
  (.encodeToString (java.util.Base64/getEncoder) (.digest ^java.security.MessageDigest (.clone md))))

;; The SHA-256 of a file of the given size, read without following a link;
;; nil when it cannot be read or holds another count of bytes.
(defn- hash-of [^Path p size]
  (try
    (with-open [^java.nio.channels.FileChannel ch (java.nio.channels.FileChannel/open p (into-array java.nio.file.OpenOption [StandardOpenOption/READ LinkOption/NOFOLLOW_LINKS]))]
      (let [md (java.security.MessageDigest/getInstance "SHA-256")
            buf (java.nio.ByteBuffer/allocate CHUNK)
            at (loop [at 0]
                 (.clear buf)
                 (let [n (.read ch buf (long at))]
                   (if (pos? n)
                     (do (.update md (.array buf) 0 n) (recur (+ at n)))
                     at)))]
        (when (= at size) (sha256-of md))))
    (catch Throwable _ nil)))

;; The process's user where the platform names one.
(def ^:private uid
  (delay (try (let [c (Class/forName "com.sun.security.auth.module.UnixSystem")]
                (.invoke (.getMethod c "getUid" (make-array Class 0)) (.newInstance (.getConstructor c (make-array Class 0)) (object-array 0)) (object-array 0)))
              (catch Throwable _ nil))))

(defn- unix-attr [^Path p ^String nm]
  (try (Files/getAttribute p (str "unix:" nm) NOFOLLOW) (catch Throwable _ nil)))

;; The partial a resume token names, opened before any request without
;; following a link and checked: this destination's own, a regular file with
;; one name, of the process's user, holding exactly the bytes the token
;; binds. The JVM gives no attributes of an open channel, so the name is read
;; before and after the bytes are read through the channel, and must name the
;; same file each time. Everything after uses the channel.
(defn resume-part [ctx file token]
  (let [refused #(raise ctx "binary_resume_invalid" (str "The resume token does not fit this download: " % "."))
        ^Path file (if (instance? Path file) file (path-of (str file)))
        nm (get token "part")
        prefix (part-prefix file)]
    (when-not (and (string? nm) (str/starts-with? nm prefix) (re-matches PART-TAIL (subs nm (count prefix))))
      (refused "it names no partial file of this destination"))
    (let [part (.resolveSibling file ^String nm)
          ch (try (java.nio.channels.FileChannel/open part (into-array java.nio.file.OpenOption
                                                                       [StandardOpenOption/READ StandardOpenOption/WRITE LinkOption/NOFOLLOW_LINKS]))
                  (catch Throwable e (refused (str "its partial file cannot be opened (" (errno e) ")"))))
          close (closer ch)]
      (try
        (let [alone "its partial file is not a file of this download alone"
              ^java.nio.file.attribute.BasicFileAttributes named (lstat part)
              nlink (unix-attr part "nlink")
              owner (unix-attr part "uid")]
          (when-not (and named (.isRegularFile named) (or (nil? nlink) (= 1 (long nlink)))
                         (or (nil? owner) (nil? @uid) (= (long owner) (long @uid))))
            (refused alone))
          (let [size (.size ch)
                offset (get token "offset")
                md (java.security.MessageDigest/getInstance "SHA-256")]
            (when (or (not= size (.size named)))
              (refused alone))
            (when-not (= size offset)
              (refused (str "its partial file holds " size " bytes, not " offset)))
            (let [buf (java.nio.ByteBuffer/allocate CHUNK)]
              (loop [at 0]
                (when (< at size)
                  (.clear buf)
                  (let [n (.read ch buf (long at))]
                    (when (pos? n)
                      (.update md (.array buf) 0 n)
                      (recur (+ at n)))))))
            (let [^java.nio.file.attribute.BasicFileAttributes again (lstat part)]
              (when-not (and again (.isRegularFile again) (= (identity-of again) (identity-of named))
                             (unwritten? again named) (= size (.size again)))
                (refused alone)))
            (when-not (= (sha256-of md) (get token "sha256"))
              (refused "its partial file does not hold the bytes it was kept with"))
            {:part part :channel ch :id (.fileKey named) :size size :hash md :close close}))
        (catch Throwable e
          (try (close) (catch Throwable _ nil))
          (throw e))))))

;; The calls a partial is written and cut back through, replaced only by this
;; SDK's own tests.
(defn- write-at [^java.nio.channels.FileChannel ch ^java.nio.ByteBuffer buf at] (.write ch buf (long at)))

(defn- truncate-to [^java.nio.channels.FileChannel ch at] (.truncate ch (long at)))

;; A temporary file beside the destination, created afresh and owner-only,
;; or a kept partial already opened; written at its own positions, moved into
;; place whole, removed, or kept for a later resume. A running SHA-256 of what
;; it holds binds a token.
(defn sink
  ([ctx file opts] (sink ctx file opts nil))
  ([ctx file opts kept]
   (let [^Path file (if (instance? Path file) file (path-of (str file)))
         part (or (:part kept) (part-of file))
         _ (when-not kept (guard ctx "binary_path_refused" "The partial file cannot be created" (create-part part)))
         ^java.nio.channels.FileChannel ch
         (or (:channel kept)
             (try (java.nio.channels.FileChannel/open part (into-array java.nio.file.OpenOption [StandardOpenOption/WRITE StandardOpenOption/READ]))
                  (catch Throwable e
                    (try (Files/deleteIfExists part) (catch Throwable _ nil))
                    (failed ctx "binary_path_refused" "The partial file cannot be created" e))))
         close (or (:close kept) (closer ch))
         id (if kept (:id kept)
                (let [^java.nio.file.attribute.BasicFileAttributes a (lstat part)]
                  (when (nil? a)
                    (try (close) (catch Throwable _ nil))
                    (raise ctx "binary_path_refused" "The partial file cannot be created (ENOENT)."))
                  (.fileKey a)))
         hash (atom (or (:hash kept) (java.security.MessageDigest/getInstance "SHA-256")))
         position (atom (long (or (:size kept) 0)))
         replaced #(raise ctx (if kept "binary_resume_invalid" "binary_path_refused")
                          "The partial file was replaced while it was written.")
         ;; Where the platform gives no file key (Windows), the partial is held
         ;; by its content: before the move its bytes hash to what was written,
         ;; and after it the destination has the size and last write it had then.
         holding (fn [^Path p]
                   (let [^java.nio.file.attribute.BasicFileAttributes now (lstat p)]
                     (when (and (some? now) (.isRegularFile now) (= (.size now) @position)
                                (= (sha256-of @hash) (hash-of p @position))
                                (unchanged? (lstat p) now))
                       now)))]
     {:state ch
      :part (str (.getFileName ^Path part))
      :size (fn [] @position)
      :write (fn [ch ^bytes chunk]
               (guard ctx "binary_path_refused" "The download cannot be written"
                      (let [buf (java.nio.ByteBuffer/wrap chunk)
                            start @position]
                        (try
                          (while (.hasRemaining buf)
                            (swap! position + (write-at ch buf @position)))
                          (catch Throwable e
                            ;; A chunk is kept whole or not at all; a partial that cannot
                            ;; be cut back keeps the position of what it holds.
                            (when (< start @position)
                              (try (truncate-to ch start) (reset! position start) (catch Throwable _ nil)))
                            (throw e)))))
               (.update ^java.security.MessageDigest @hash chunk)
               ch)
      :truncate (fn [ch]
                  (guard ctx "binary_path_refused" "The download cannot be written" (truncate-to ch 0))
                  (reset! position 0)
                  (reset! hash (java.security.MessageDigest/getInstance "SHA-256"))
                  ch)
      :sha256 (fn [] (sha256-of @hash))
      ;; The partial's bytes so far, for a digest carried over from a token.
      :read (fn []
              (let [end @position]
                ((fn step [at]
                   (lazy-seq
                    (when (< at end)
                      (let [buf (java.nio.ByteBuffer/allocate (int (min CHUNK (- end at))))
                            n (.read ch buf (long at))]
                        (when (pos? n)
                          (cons (java.util.Arrays/copyOf (.array buf) n) (step (+ at n))))))))
                 0)))
      :keep (fn [ch]
              (try (.force ^java.nio.channels.FileChannel ch true) (catch Throwable _ nil))
              (try (close) (catch Throwable _ nil)))
      :commit (fn [ch]
                (guard ctx "binary_path_refused" "The download cannot be written" (.force ^java.nio.channels.FileChannel ch true) (close))
                (let [was (when (nil? id) (holding part))]
                  (when-not (if id (ours? part id) was) (replaced))
                  (place ctx part file opts)
                  (when-not (if id (ours? file id) (unchanged? (lstat file) was))
                    (try (Files/deleteIfExists file) (catch Throwable _ nil))
                    (replaced))))
      :abort (fn [_]
               (try (close) (catch Throwable _ nil))
               (when (if id (ours? part id) (holding part))
                 (try (Files/deleteIfExists part) (catch Throwable _ nil))))})))

(def plugin {:name "fs" :source source :target target :directory directory :inside inside :sink sink :resume-part resume-part})
