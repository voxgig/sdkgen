;; ProjectName SDK binary feature, session-rufh plugin: "Resumable Uploads
;; for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16 (interop
;; version 11). Appends carry Upload-Offset and Upload-Complete, the last one
;; true, and a server's Upload-Limit max-append-size bounds each.
(ns sdk.feature.binary.plugin.session-rufh.rufh
  (:require [clojure.string :as str]
            [sdk.core :as core]))

(def ^:private REVISION "draft-ietf-httpbis-resumable-upload-16")

(def ^:private INTEROP-VERSION "11")

(def ^:private APPEND-TYPE "application/partial-upload")

;; A header's value without the parameters a structured field may carry.
(defn- bare-item [headers nm] (str/trim (first (str/split (core/header headers nm) #";" 2))))

;; Digits only; :unfit where the value does not fit a safe integer.
(defn- integer-of [headers nm] (core/header-integer {nm (bare-item headers nm)} nm))

(defn- offset-of [headers] (integer-of headers "upload-offset"))

(defn- size-of [headers] (integer-of headers "upload-length"))

;; Upload-Complete is a structured boolean; anything else says nothing.
(defn- complete-of [headers]
  (case (bare-item headers "upload-complete")
    "?1" true
    "?0" false
    nil))

;; Upload-Limit is a structured dictionary; only max-append-size bounds an append.
(defn- limit-of [headers]
  (some (fn [item]
          (when-let [[_ n] (re-matches #"\s*max-append-size\s*=\s*(\d+)\s*(?:;.*)?" item)]
            (let [v (bigint n)] (when (and (<= v core/SAFE) (pos? v)) (long v)))))
        (str/split (core/header headers "upload-limit") #",")))

(def plugin
  {:name "session-rufh"
   :dialect "ietf"
   :revision REVISION
   :offset-headers (fn [] {"upload-draft-interop-version" INTEROP-VERSION})
   :append-headers (fn [offset _length last]
                     {"upload-draft-interop-version" INTEROP-VERSION
                      "upload-offset" (str offset)
                      "upload-complete" (if last "?1" "?0")
                      "content-type" APPEND-TYPE})
   :offset-of offset-of
   :size-of size-of
   :limit-of limit-of
   :complete-of complete-of})
