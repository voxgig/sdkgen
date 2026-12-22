;; ProjectName SDK test utilities (shared assertion + reporting helpers).
(ns sdk.testutil
  (:require [voxgig.struct :as vs]
            [sdk.core :as core]
            [sdk.client :as client]
            [sdk.config :as config]
            [clojure.string :as str]))

(defn fail! [msg] (throw (ex-info (str msg) {:test-fail true})))

(defn is-true [v msg] (when-not v (fail! (str "expected truthy: " msg))) true)
(defn is-false [v msg] (when v (fail! (str "expected falsey: " msg))) true)
(defn is-nil [v msg] (when (some? v) (fail! (str "expected nil, got " (pr-str v) ": " msg))) true)
(defn is-some [v msg] (when (nil? v) (fail! (str "expected non-nil: " msg))) true)
(defn is-eq [a b msg] (when-not (= a b) (fail! (str "expected " (pr-str b) ", got " (pr-str a) ": " msg))) true)

(defn canon [v]
  (cond
    (vs/ismap v) (into (sorted-map) (map (fn [k] [(str k) (canon (.get ^java.util.Map v k))]) (vs/keysof v)))
    (vs/islist v) (mapv canon (vec v))
    :else v))

(defn deep-eq [a b] (= (canon a) (canon b)))
(defn is-deep [a b msg] (when-not (deep-eq a b) (fail! (str "expected " (pr-str (canon b)) ", got " (pr-str (canon a)) ": " msg))) true)

(defn is-throws [thunk code msg]
  (let [thrown (try (thunk) ::no-throw (catch Throwable e e))]
    (cond
      (= thrown ::no-throw) (fail! (str "expected throw: " msg))
      (nil? code) true
      :else (let [e (core/ex->sdk thrown)]
              (when-not (and e (= (:code e) code)) (fail! (str "expected error code " code ", got " (pr-str (when e (:code e))) ": " msg)))
              true))))

;; Run a single named check; record pass/fail via rec (fn [name ok? msg]).
(defn run-check [rec name thunk]
  (try (thunk) (rec name true nil)
       (catch Throwable e (rec name false (or (.getMessage e) (str e))))))


;; Each option the model sets elsewhere than the generator: from where, to where.
(def ^:private MOVED (filterv :home (vals core/OPTION)))

(defn- deepest [moves]
  (->> moves
       (map-indexed vector)
       (sort-by (fn [[i [from _]]] [(- (count (str/split from #"\."))) i]))
       (mapv second)))

(def ^:private TO-PATH (deepest (map (juxt :home :path) MOVED)))
(def ^:private TO-HOME (deepest (map (juxt :path :home) MOVED)))

(defn- renamed [path moves]
  (let [move (->> moves
                  (filter (fn [[from _]] (or (= path from) (str/starts-with? path (str from ".")))))
                  (sort-by (comp - count first))
                  first)]
    (if (nil? move) path (str (second move) (subs path (count (first move)))))))

;; Where this SDK's model sets what the generator sets at a path, and back.
(defn path-of [home] (renamed home TO-PATH))
(defn home-of [path] (renamed path TO-HOME))

(defn- copy [v]
  (if (instance? java.util.Map v)
    (let [out (java.util.LinkedHashMap.)]
      (doseq [[k x] v] (.put out k (copy x)))
      out)
    v))

;; Whether the value was there, even as nil, and the value.
(defn- take! [^java.util.Map node keys]
  (loop [chain [node] node node ks (butlast keys)]
    (if (seq ks)
      (let [next (.get ^java.util.Map node (first ks))]
        (if (instance? java.util.Map next) (recur (conj chain next) next (rest ks)) [false nil]))
      (let [k (last keys)]
        (if-not (.containsKey ^java.util.Map node k)
          [false nil]
          (let [val (.remove ^java.util.Map node k)]
            (loop [i (dec (count chain))]
              (when (and (pos? i) (.isEmpty ^java.util.Map (nth chain i)))
                (.remove ^java.util.Map (nth chain (dec i)) (nth keys (dec i)))
                (recur (dec i))))
            [true val]))))))

(defn- put! [^java.util.Map node keys val]
  (let [^java.util.Map node (reduce (fn [^java.util.Map n k]
                                      (let [c (.get n k)]
                                        (if (instance? java.util.Map c)
                                          c
                                          (let [m (java.util.LinkedHashMap.)] (.put n k m) m))))
                                    node (butlast keys))
        k (last keys)
        cur (.get node k)]
    (.put node k (if (and (instance? java.util.Map cur) (instance? java.util.Map val))
                   (doto (java.util.LinkedHashMap. ^java.util.Map val) (.putAll ^java.util.Map cur))
                   val))))

;; Deepest first, each value leaves the maps it emptied and merges into a map
;; already at its new path. A feature list is moved as the map it names.
(defn- moved [opts moves]
  (if (or (empty? moves) (not (instance? java.util.Map opts)))
    opts
    (let [^java.util.Map out (copy opts)
          lst (let [f (.get out "feature")] (when (instance? java.util.List f) (vec f)))
          named? (fn [item] (and (instance? java.util.Map item) (string? (.get ^java.util.Map item "name"))))]
      (when lst
        (let [fmap (java.util.LinkedHashMap.)]
          (doseq [item lst :when (named? item)]
            (.put fmap (.get ^java.util.Map item "name")
                  (copy (doto (java.util.LinkedHashMap. ^java.util.Map item) (.remove "name")))))
          (.put out "feature" fmap)))
      (doseq [[from to] moves]
        (let [[found val] (take! out (str/split from #"\."))]
          (when found (put! out (str/split to #"\.") val))))
      (when lst
        (let [fmap (let [f (.get out "feature")] (if (instance? java.util.Map f) f (vs/jm)))
              names (set (keep #(when (named? %) (.get ^java.util.Map % "name")) lst))
              out-list (java.util.ArrayList.)]
          (doseq [item lst]
            (.add out-list (if (named? item)
                             (doto (java.util.LinkedHashMap.)
                               (.put "name" (.get ^java.util.Map item "name"))
                               (.putAll ^java.util.Map (or (.get ^java.util.Map fmap (.get ^java.util.Map item "name")) (vs/jm))))
                             item)))
          (doseq [[name val] fmap :when (not (contains? names name))]
            (.add out-list (doto (java.util.LinkedHashMap.) (.put "name" name) (.putAll ^java.util.Map val))))
          (.put out "feature" out-list)))
      out)))

;; Options a test writes at the generator's paths, at this SDK's model paths.
(defn at-path [opts] (moved opts TO-PATH))

;; Options this SDK hands back, where the generator sets them.
(defn at-home [opts] (moved opts TO-HOME))

;; A client with features of a test's own, given as `extend`. Where this SDK
;; retires that option, each active one joins the client after construction,
;; at the end of its features, as the constructor would have added it.
(defn extended-client [opts]
  (let [placed (at-path opts)
        ext (when (instance? java.util.Map placed) (.get ^java.util.Map placed "extend"))]
    (if (or (nil? (:retired (core/OPTION "extend"))) (not (instance? java.util.List ext)))
      (client/make-sdk placed)
      (let [sdk (client/make-sdk (doto (java.util.LinkedHashMap. ^java.util.Map placed) (.remove "extend")))
            rootctx (core/client-root-ctx sdk)]
        (doseq [f ext]
          (when (and (instance? clojure.lang.IDeref f) (true? (:active @f)))
            ((core/uget rootctx :feature-add) rootctx f)))
        sdk))))

;; The value at a dotted path, nil where a map on the way is missing.
(defn walk [node path]
  (reduce (fn [n k] (if (instance? java.util.Map n) (.get ^java.util.Map n k) (reduced nil)))
          node (str/split path #"\.")))

;; A value at a dotted path, merged with a map already there.
(defn place [^java.util.Map node path value]
  (put! node (str/split path #"\.") value)
  node)

;; Options holding a value at each of these paths.
(defn holding [paths value]
  (let [out (vs/jm)] (doseq [p paths] (place out p value)) out))

(defn- schemes []
  (let [s (vs/getprop (config/shared-config) "schemes")] (if (vs/islist s) (filterv vs/ismap (vec s)) [])))

(def ^:private SLOTS ["key" "token" "user" "id" "pass" "secret"])

;; A scheme's options by slot, the credential's slot first.
(defn slot-ids [scheme]
  (let [slot (when (vs/ismap scheme) (vs/getprop scheme "slot"))
        rank (fn [k] (let [i (.indexOf ^java.util.List SLOTS k)] (if (neg? i) (count SLOTS) i)))]
    (if (vs/ismap slot)
      (mapv #(vs/getprop slot %) (sort-by rank (map str (vs/keysof slot))))
      [])))

;; The options the first scheme binds, at their ids, a key or user first.
(defn bound-ids [] (slot-ids (first (schemes))))

;; Where this SDK sets the options the first scheme binds.
(defn bound [] (mapv path-of (bound-ids)))

;; The options that give a scheme, the first by default, a credential, at
;; their ids: its first slot takes `value`, its second `second`.
(defn credential
  ([value] (credential value nil nil))
  ([value second] (credential value second nil))
  ([value second scheme]
   (let [ids (if (some? scheme) (slot-ids scheme) (bound-ids))
         out (vs/jm)]
     (doseq [[i id] (map-indexed vector ids)]
       (let [v (case i 0 value 1 second nil)]
         (when (some? v) (place out id v))))
     out)))

;; The scheme a client of these options, at the generator's paths, uses.
(defn scheme-of
  ([] (scheme-of nil))
  ([opts]
   (let [scope (vs/jm)
         _ (doseq [id ["auth.active" "auth.scheme" "server.name" "base"]]
             (let [v (walk opts id)]
               (when (some? v) (place scope id v))))
         held (at-home (core/client-options-map (client/test-sdk nil (at-path scope))))
         name (walk held "auth.scheme")]
     (first (filter #(and (some? name) (= name (vs/getprop % "name"))) (schemes))))))

;; Whether a client of these options would sign: its scheme is one the hmac
;; feature signs with.
(defn signs?
  ([] (signs? nil))
  ([opts]
   (let [chosen (scheme-of opts)]
     (boolean (and (some? chosen) (= "hmac" (vs/getprop chosen "kind")))))))

;; A test of where the credential goes needs a scheme that places one. Where a
;; client of these options would sign, they are pinned to the first declared
;; scheme placing a key where the primary does; nil where there is none.
(def UNKEYED (str "a client of these options signs, and this SDK declares no scheme "
                  "placing a credential where its primary does"))

;; The kinds of scheme that place a credential.
(def PLACING ["apikey" "bearer" "basic"])

(defn- placement [scheme]
  (let [in (vs/getpath scheme "auth.in")]
    (if (and (string? in) (seq in)) in "header")))

;; Options whose client would use a scheme of no kind given are pinned to the
;; first declared scheme of those kinds placing a credential where the primary
;; does, each credential moved to the option of the same slot there; nil where
;; there is none. Options at the generator's paths.
(defn keyed
  ([] (keyed nil))
  ([opts] (keyed opts PLACING))
  ([opts kinds]
   (let [given (copy (if (vs/ismap opts) opts (vs/jm)))
         chosen (scheme-of given)
         kind? (fn [s] (contains? (set kinds) (vs/getprop s "kind")))]
     (if (or (nil? chosen) (kind? chosen))
       given
       (let [all (schemes)
             target (first (filter #(and (kind? %) (= (placement (first all)) (placement %))) all))]
         (when (some? target)
           (let [to (slot-ids target)
                 values (mapv #(take! given (str/split % #"\.")) (slot-ids chosen))]
             (place given "auth.scheme" (vs/getprop target "name"))
             (doseq [[i [found v]] (map-indexed vector values)]
               (when (and found (< i (count to)))
                 (place given (nth to i) v)))
             given)))))))

;; A client that would sign is refused while the signer is off, so where this
;; SDK carries the signer these options switch it on, as a caller would.
(defn signed
  ([] (signed nil))
  ([opts]
   (let [given (java.util.LinkedHashMap. ^java.util.Map (if (vs/ismap opts) opts (vs/jm)))
         carried (vs/getprop (config/shared-config) "feature")]
     (if-not (and (vs/ismap carried) (some? (vs/getprop carried "hmac")) (signs? given))
       given
       (let [feature (java.util.LinkedHashMap. ^java.util.Map (let [f (.get given "feature")]
                                                                (if (vs/ismap f) f (vs/jm))))
             hmac (java.util.LinkedHashMap. ^java.util.Map (let [h (.get feature "hmac")]
                                                             (if (vs/ismap h) h (vs/jm))))]
         (.put hmac "active" true)
         (.put feature "hmac" hmac)
         (.put given "feature" feature)
         given)))))
