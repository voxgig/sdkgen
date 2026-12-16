;; ProjectName SDK binary handle: an entity's named bytes.
;;
;; Each call is one run of the entity's own operation on the slot's point. In
;; core only whole, in-memory bodies move; with the binary feature active,
;; every call is the feature's, given the call {:entity :slot :op :select
;; :direction :ops}. A slot is the action whose points move its bytes (""
;; for the entity's own) and the operations that read and write them:
;; {"action" "read" "write"}. `ops` maps an operation name to the entity
;; namespace's function. Options are a map, keyword or string keys.
(ns sdk.codec.handle
  (:refer-clojure :exclude [bytes])
  (:require [voxgig.struct :as vs]
            [sdk.core :as core]))

(defn handle
  ([entity slots ops] (handle entity slots ops nil))
  ([entity slots ops slot]
   (let [slot (if (nil? slot) "" (str slot))]
     {:entity entity :slot slot :def (get slots slot) :ops ops})))

(defn- entname [h] ((:get-name (:entity h))))

(defn- error [h code msg]
  (core/sdk-throw (core/ctx-error (:_entctx (:entity h)) code msg)))

(defn- inactive [h what]
  (error h "binary_feature_inactive"
         (str "The binary slot \"" (:slot h) "\" of entity \"" (entname h) "\" cannot " what
              " without the binary feature; in core it answers bytes() and put().")))

(defn- direction [h way]
  (let [d (:def h)]
    (cond
      (nil? d) (error h "binary_slot_unknown" (str "Entity \"" (entname h) "\" has no binary slot \"" (:slot h) "\"."))
      (nil? (get d way)) (error h "binary_slot_direction"
                                (str "The binary slot \"" (:slot h) "\" of entity \"" (entname h) "\" cannot be "
                                     (if (= "read" way) "read" "written") "."))
      :else d)))

;; Options as a map with string keys.
(defn options [opts]
  (if (instance? java.util.Map opts)
    (into {} (map (fn [^java.util.Map$Entry e]
                    (let [k (.getKey e) v (.getValue e)]
                      [(if (keyword? k) (name k) (str k)) (if (and (map? v) (not (record? v))) (options v) v)]))
                  (.entrySet ^java.util.Map opts)))
    {}))

(defn- call [h way]
  (let [d (direction h way)]
    {:entity (:entity h) :slot (:slot h) :op (get d way) :ops (:ops h) :direction way
     :select (if (= "" (get d "action")) (vs/jm) (vs/jm "$action" (get d "action")))}))

;; One run of the entity's operation: the caller's control, with the
;; transfer beside its own keys.
(defn run [c arg ctrl transfer]
  (let [out (vs/jm)]
    (when (instance? java.util.Map ctrl)
      (doseq [^java.util.Map$Entry e (.entrySet ^java.util.Map ctrl)]
        (.put ^java.util.Map out (let [k (.getKey e)] (if (keyword? k) (name k) k)) (.getValue e))))
    (.put ^java.util.Map out "transfer" transfer)
    ((get (:ops c) (:op c)) (:entity c) arg out)))

(defn- feature [h]
  (let [client (:_client (:entity h))]
    (when client (core/client-track client :_binary))))

(defn- feature! [h what]
  (or (feature h) (inactive h what)))

(defn- method [f k] (get @f k))

;; The whole body, or one range of it, within the buffer limit.
(defn bytes
  ([h] (bytes h nil nil))
  ([h opts] (bytes h opts nil))
  ([h opts ctrl]
   (let [c (call h "read") opts (options opts)]
     (if-let [f (feature h)]
       ((method f "bytes") c opts ctrl)
       (do
         (when (some? (get opts "range")) (inactive h "read a range"))
         (let [transfer (vs/jm "slot" (:slot h) "direction" "read")]
           (run c (:select c) ctrl transfer)
           (or (vs/getprop transfer "bytes") (byte-array 0))))))))

;; Sends a source as the slot's body; resolves to the entity.
(defn put
  ([h source] (put h source nil nil))
  ([h source opts] (put h source opts nil))
  ([h source opts ctrl]
   (let [c (call h "write")]
     (if-let [f (feature h)]
       ((method f "put") c source (options opts) ctrl)
       (let [arg (vs/clone (:select c))]
         (.put ^java.util.Map arg "$body" source)
         (run c arg ctrl (vs/jm "slot" (:slot h) "direction" "write"))
         (:entity h))))))

;; The body as it arrives, at constant memory: a seq of byte arrays.
(defn stream
  ([h] (stream h nil nil))
  ([h opts] (stream h opts nil))
  ([h opts ctrl] ((method (feature! h "stream") "stream") (call h "read") (options opts) ctrl)))

(defn open
  ([h] (open h nil nil))
  ([h opts] (open h opts nil))
  ([h opts ctrl] ((method (feature! h "open") "stream") (call h "read") (options opts) ctrl)))

;; The body given to a function per chunk, or written to an OutputStream;
;; resolves to the entity.
(defn pipe
  ([h sink] (pipe h sink nil nil))
  ([h sink opts] (pipe h sink opts nil))
  ([h sink opts ctrl] ((method (feature! h "pipe") "pipe") (call h "read") sink (options opts) ctrl)))

;; The body written to the caller's path; resolves to the entity.
(defn save
  ([h path] (save h path nil nil))
  ([h path opts] (save h path opts nil))
  ([h path opts ctrl] ((method (feature! h "save") "save") (call h "read") path (options opts) ctrl)))

;; Under the server's name, once made safe; resolves to the entity.
(defn save-into
  ([h dir] (save-into h dir nil nil))
  ([h dir opts] (save-into h dir opts nil))
  ([h dir opts ctrl] ((method (feature! h "save-into") "save-into") (call h "read") dir (options opts) ctrl)))

;; What the server said of the last completed transfer of this slot.
(defn info [h]
  (when (nil? (:def h)) (direction h "read"))
  (when-let [f (feature h)] ((method f "info") (:entity h) (:slot h))))

;; The resume token of this slot's last download kept partial, if any.
(defn token [h]
  (when (nil? (:def h)) (direction h "read"))
  (when-let [f (feature h)] ((method f "token") (:entity h) (:slot h))))
