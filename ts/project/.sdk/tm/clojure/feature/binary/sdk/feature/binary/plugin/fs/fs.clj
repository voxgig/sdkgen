;; ProjectName SDK binary feature, fs plugin: path sources, save and
;; save-into, atomic writes. The only code in this SDK that opens a file.
(ns sdk.feature.binary.plugin.fs.fs
  (:require [sdk.core :as core]
            [sdk.binary-source :as binary])
  (:import [java.nio.file Files LinkOption Path Paths StandardCopyOption StandardOpenOption
            FileAlreadyExistsException NoSuchFileException]
           [java.nio.file.attribute PosixFilePermissions FileAttribute]))

(def ^:private CHUNK 65536)

(def ^:private NOFOLLOW (into-array LinkOption [LinkOption/NOFOLLOW_LINKS]))

(defn- raise [ctx code msg] (core/sdk-throw (core/ctx-error ctx code msg)))

(defn- path-of ^Path [^String p] (Paths/get p (make-array String 0)))

(declare read-file)

;; A local file the caller named in their own code. The only reader of a
;; path in the SDK: a string anywhere else is content.
(defn source [ctx path opts]
  (when-not (and (string? path) (not= "" path))
    (raise ctx "binary_source_refused" "binary-path takes the path of a file."))
  (let [p (path-of path)
        size (try
               (if (Files/isRegularFile p (make-array LinkOption 0))
                 (Files/size p)
                 (raise ctx "binary_source_refused" "The path given to binary-path is not a file."))
               (catch clojure.lang.ExceptionInfo e (throw e))
               (catch Exception _ (raise ctx "binary_source_refused" "The file given to binary-path cannot be read.")))
        nm (binary/opt opts "name")
        t (binary/opt opts "type")]
    (when-not (Files/isReadable p) (raise ctx "binary_source_refused" "The file given to binary-path cannot be read."))
    (sdk.binary_source.BinarySource.
     "path" nil (if (string? nm) nm (str (.getFileName p))) (when (and (string? t) (not= "" t)) t) size true
     (fn [octx] (read-file octx p size))
     nil)))

;; Exactly the size named at construction, in chunks; a file that changed
;; size since is refused.
(defn- read-file [ctx ^Path p size]
  (let [changed #(raise ctx "binary_source_refused" "The file given to binary-path changed size since it was named.")]
    (lazy-seq
     (let [in (Files/newInputStream p (make-array java.nio.file.OpenOption 0))]
       (when (not= size (Files/size p)) (.close in) (changed))
       ((fn step [left]
          (lazy-seq
           (if (zero? left)
             (do (.close in) nil)
             (let [buf (byte-array (min CHUNK left)) n (.read in buf)]
               (when (neg? n) (.close in) (changed))
               (cons (java.util.Arrays/copyOf buf n) (step (- left n)))))))
        size)))))

(defn- kind-name [^Path p]
  (cond (Files/isSymbolicLink p) "link" (Files/isDirectory p NOFOLLOW) "directory" :else "special file"))

(defn- exists [ctx] (raise ctx "binary_exists" "The destination exists; pass :overwrite true to replace it."))

;; The caller's destination, checked before any request: a link or a
;; directory there is refused, and an existing file is kept unless overwrite.
(defn target [ctx path opts]
  (when-not (and (string? path) (not= "" path))
    (raise ctx "binary_path_refused" "save() takes the path of the file to write."))
  (let [p (.toAbsolutePath (path-of path))]
    (cond
      (not (Files/exists p NOFOLLOW)) p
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

;; The longest prefix of a name within `max` bytes of UTF-8, never cutting a
;; character.
(defn- cut-utf8 [^String text max]
  (loop [i 0 n 0]
    (if (>= i (.length text))
      text
      (let [cp (.codePointAt text i)
            w (alength (.getBytes (String. (Character/toChars cp)) "UTF-8"))]
        (if (> (+ n w) max) (subs text 0 i) (recur (+ i (Character/charCount cp)) (+ n w)))))))

;; The base inside the partial's name is cut so the whole fits a 255-byte name.
(defn- part-of ^Path [^Path file]
  (let [bs (byte-array 8)]
    (.nextBytes (java.security.SecureRandom.) bs)
    (.resolveSibling file (str "." (cut-utf8 (str (.getFileName file)) 232) "." (apply str (map #(format "%02x" (bit-and (int %) 0xff)) bs)) ".part"))))

;; Owner-only where the file system is POSIX; elsewhere (Windows) the mode is
;; left to the platform and exclusive creation still holds.
(defn- create-part [^Path part]
  (let [posix (contains? (.supportedFileAttributeViews (.getFileSystem part)) "posix")
        attrs (if posix
                (into-array FileAttribute [(PosixFilePermissions/asFileAttribute (PosixFilePermissions/fromString "rw-------"))])
                (make-array FileAttribute 0))]
    (Files/createFile part attrs)))

(defn- place [ctx ^Path part ^Path file opts]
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

;; A temporary file beside the destination, created afresh and owner-only,
;; moved into place whole or removed.
(defn sink [ctx file opts]
  (let [^Path file (if (instance? Path file) file (path-of (str file)))
        part (part-of file)
        _ (create-part part)
        ch (java.nio.channels.FileChannel/open part (into-array java.nio.file.OpenOption [StandardOpenOption/WRITE]))]
    {:state ch
     :write (fn [^java.nio.channels.FileChannel ch ^bytes chunk]
              (let [buf (java.nio.ByteBuffer/wrap chunk)] (while (.hasRemaining buf) (.write ch buf)))
              ch)
     :commit (fn [^java.nio.channels.FileChannel ch]
               (.force ch true)
               (.close ch)
               (place ctx part file opts))
     :abort (fn [^java.nio.channels.FileChannel ch]
              (try (.close ch) (catch Throwable _ nil))
              (try (Files/deleteIfExists part) (catch Throwable _ nil)))}))

(def plugin {:name "fs" :source source :target target :directory directory :inside inside :sink sink})
