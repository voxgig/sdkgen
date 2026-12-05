;; ProjectName SDK binary feature, session-tus plugin: tus 1.0.0, the core
;; protocol. The client sends Tus-Resumable on every request, appends with
;; Upload-Offset, and reads the offset back from the answer. No extension is
;; asked for.
(ns sdk.feature.binary.plugin.session-tus.tus
  (:require [sdk.core :as core]))

(def ^:private TUS-VERSION "1.0.0")

(def ^:private APPEND-TYPE "application/offset+octet-stream")

;; Digits only; :unfit where the value does not fit a safe integer.
(defn- offset-of [headers] (core/header-integer headers "upload-offset"))

(defn- size-of [headers] (core/header-integer headers "upload-length"))

(def plugin
  {:name "session-tus"
   :dialect "tus"
   :revision "tus 1.0.0"
   :offset-headers (fn [] {"tus-resumable" TUS-VERSION})
   :append-headers (fn [offset _length _last]
                     {"tus-resumable" TUS-VERSION
                      "upload-offset" (str offset)
                      "content-type" APPEND-TYPE})
   :offset-of offset-of
   :size-of size-of})
