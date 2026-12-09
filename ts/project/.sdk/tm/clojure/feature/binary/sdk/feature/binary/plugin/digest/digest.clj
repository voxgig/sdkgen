;; ProjectName SDK binary feature, digest plugin: SHA-256 and SHA-512, fed
;; chunk by chunk and read once as base64. MD5 is not one.
(ns sdk.feature.binary.plugin.digest.digest)

(def ^:private ALGORITHMS {"sha-256" "SHA-256" "sha-512" "SHA-512"})

(defn hasher [algorithm]
  (let [md (java.security.MessageDigest/getInstance ^String (get ALGORITHMS algorithm))]
    {:update (fn [^bytes chunk] (.update md chunk))
     :final (fn [] (.encodeToString (java.util.Base64/getEncoder) (.digest md)))}))

(def plugin {:name "digest" :hasher hasher})
