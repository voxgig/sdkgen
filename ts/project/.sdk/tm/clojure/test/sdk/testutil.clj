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
;; A check that returns :skipped has printed why it checked nothing, and is
;; recorded neither way.
(defn run-check [rec name thunk]
  (try (when-not (= :skipped (thunk)) (rec name true nil))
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

(declare bound-ids)

;; Each option by its id, and each active one by each path it was set at. A
;; former path several options list names the one the first set binds, else
;; the first.
(def ^:private INDEX
  (delay
    (let [entries (vec (sort-by :slot (map (fn [[id e]] (assoc e :id id)) core/OPTION)))
          bound (set (bound-ids))
          claims (fn [e] (if (contains? bound (:id e)) 0 1))
          byname (reduce (fn [m e]
                           (reduce (fn [m was] (if (:active (get m was)) m (assoc m was e)))
                                   m (when (:active e) (:was e))))
                         (into {} (map (juxt :id identity) entries))
                         (sort-by (juxt claims :slot) entries))
          names (vec (sort (keys byname)))]
      {:entries entries :byname byname :names names
       ;; The earlier names a message can quote: camel-cased or dotted, never a word.
       :quoted (vec (sort-by (comp - count)
                             (filter #(and (not= % (:id (byname %))) (re-find #"[A-Z.]" %)) names)))
       ;; A feature's option by the key its source reads, where no id or former path names it.
       :bykey (reduce (fn [m e]
                        (let [k (str "feature." (:feature e) "." (:key e))]
                          (if (contains? byname k) m (assoc m k (:id e)))))
                      {} (filter #(and (:active %) (some? (:feature %))) entries))})))

;; Where this SDK sets an option a test names by its id or by a path it was
;; set at, and back. A name no option has, beneath one that has, follows it.
(defn path-of [name]
  (let [{:keys [names byname]} @INDEX
        head (->> names
                  (filter #(or (= name %) (str/starts-with? name (str % "."))))
                  (sort-by (comp - count))
                  first)]
    (if (nil? head) (renamed name TO-PATH) (str (:path (byname head)) (subs name (count head))))))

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

;; A copy of options, changed while a feature list is the map it names.
(defn- changed [opts change]
  (let [^java.util.Map out (copy opts)
        lst (let [f (.get out "feature")] (when (instance? java.util.List f) (vec f)))
        named? (fn [item] (and (instance? java.util.Map item) (string? (.get ^java.util.Map item "name"))))]
    (when lst
      (let [fmap (java.util.LinkedHashMap.)]
        (doseq [item lst :when (named? item)]
          (.put fmap (.get ^java.util.Map item "name")
                (copy (doto (java.util.LinkedHashMap. ^java.util.Map item) (.remove "name")))))
        (.put out "feature" fmap)))
    (change out)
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
    out))

;; Deepest first, each value leaves the maps it emptied and merges into a map
;; already at its new path.
(defn- moved [opts moves]
  (if (or (empty? moves) (not (instance? java.util.Map opts)))
    opts
    (changed opts
             (fn [out]
               (doseq [[from to] moves]
                 (let [[found val] (take! out (str/split from #"\."))]
                   (when found (put! out (str/split to #"\.") val))))))))

(declare as-given filled walk)

;; Options less each retired one they only clear, which this SDK refuses in any form.
(defn- cleared [opts]
  (let [paths (keep #(when (some? (:retired %)) (:path %)) (vals core/OPTION))]
    (if (or (empty? paths) (not (instance? java.util.Map opts)))
      opts
      (changed opts
               (fn [out]
                 (doseq [path paths :when (contains? #{false ""} (walk out path))]
                   (take! out (str/split path #"\."))))))))

;; Options a test writes at the generator's paths, at this SDK's model paths,
;; with each one this SDK requires that the test leaves out.
(defn at-path [opts] (filled (cleared (as-given opts))))

;; The same with nothing added: for a test whose subject is an option left out.
(defn as-given [opts] (moved opts TO-PATH))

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

;; A value's kind as the option table's former forms name it.
(defn- kind-of [v]
  (cond (nil? v) "null"
        (vs/islist v) "list"
        (vs/ismap v) "map"
        (string? v) "string"
        (number? v) "number"
        (boolean? v) "boolean"
        :else "object"))

(defn- numeric [v]
  (try (let [d (Double/parseDouble (str/trim (str v)))]
         (if (and (not (Double/isInfinite d)) (== d (Math/floor d))) (long d) d))
       (catch NumberFormatException _ Double/NaN)))

;; A corpus value in a former form, given to `into` in today's; true where it was one.
;; A map holding keys no option has replaced a scalar: a number sets each leaf; a string
;; sets a list of its comma-separated parts, or a number; nil switches it off.
(defn- former [name value into]
  (let [{:keys [entries names]} @INDEX
        kind (kind-of value)
        known? (fn [sub] (some #(or (= % sub) (str/starts-with? % (str sub "."))) names))
        replaced (or (not= "map" kind)
                     (some #(not (known? (str name "." %))) (map str (keys value))))
        at (hash-set name (path-of name))
        entry (first (filter #(let [r (:earlier %)]
                                (and (contains? at (:at r)) (= kind (:from r)) replaced))
                             entries))]
    (if (nil? entry)
      false
      (do (cond
            (= "option_moved" (:code (:earlier entry))) (into (:id entry) value)
            (= "null" kind) (into (str name ".active") false)
            (not= name (:id entry))
            (doseq [e entries :when (and (:active e) (str/starts-with? (:id e) (str name ".")))]
              (into (:id e) value))
            (vs/islist (:default entry))
            (into (:id entry) (java.util.ArrayList. ^java.util.Collection
                                                    (remove empty? (map str/trim (str/split (str value) #",")))))
            :else (into (:id entry) (numeric value)))
          true))))

;; The options a corpus case writes, where this SDK sets them: by id or former path,
;; in today's form, less any it does not take, a retired one among them. A feature's
;; options in the array form of `feature` stay in its entry.
(defn translated [opts]
  (let [{:keys [names byname bykey]} @INDEX
        out (java.util.LinkedHashMap.)
        beneath? (fn [name] (some #(str/starts-with? % (str name ".")) names))
        visit (fn visit [^java.util.Map node prefix into]
                (doseq [[k value] (vec (seq node))]
                  (let [name (if (= "" prefix) (str k) (str prefix "." k))]
                    (when-not (former name value into)
                      (cond
                        (and (vs/ismap value) (pos? (count value)) (beneath? name)) (visit value name into)
                        (not (false? (:active (byname name)))) (into name value))))))
        at (fn [name] (path-of (or (bykey name) name)))
        opts (if (instance? java.util.Map opts) opts (java.util.LinkedHashMap.))
        feature (let [f (.get ^java.util.Map opts "feature")] (when (vs/islist f) f))]
    (visit (if (nil? feature) opts (doto (java.util.LinkedHashMap. ^java.util.Map opts) (.remove "feature")))
           "" (fn [name value] (place out (at name) value)))
    (when (some? feature)
      (let [block (str (path-of "feature") ".")]
        (place out (path-of "feature")
               (java.util.ArrayList.
                ^java.util.Collection
                (mapv (fn [item]
                        (if-not (and (instance? java.util.Map item) (string? (.get ^java.util.Map item "name")))
                          item
                          (let [fname (.get ^java.util.Map item "name")
                                entry (doto (java.util.LinkedHashMap.) (.put "name" fname))
                                own (str block fname ".")]
                            (visit (doto (java.util.LinkedHashMap. ^java.util.Map item) (.remove "name"))
                                   (str "feature." fname)
                                   (fn [key value]
                                     (let [path (at key)]
                                       (if (str/starts-with? path own)
                                         (place entry (subs path (count own)) value)
                                         (place out path value)))))
                            entry)))
                      feature)))))
    out))

;; A message naming an option by a former name, renamed as this SDK sets it.
(defn renamed-text [text]
  (let [{:keys [quoted byname]} @INDEX]
    (reduce (fn [out name]
              (str/replace out (re-pattern (str "(?<![\\w.$])" (java.util.regex.Pattern/quote name) "(?![\\w$])"))
                           (java.util.regex.Matcher/quoteReplacement (str (:path (byname name))))))
            text quoted)))

(defn- schemes []
  (let [s (vs/getprop (config/shared-config) "schemes")] (if (vs/islist s) (filterv vs/ismap (vec s)) [])))

;; The sets of schemes a client of this SDK may send, in declared order.
(defn- sets []
  (let [s (vs/getprop (config/shared-config) "sets")] (if (vs/islist s) (filterv vs/ismap (vec s)) [])))

(defn- schemes-of [s]
  (let [l (when (vs/ismap s) (vs/getprop s "scheme"))] (if (vs/islist l) (filterv vs/ismap (vec l)) [])))

(def ^:private SLOTS ["key" "token" "user" "id" "pass" "secret"])

;; A scheme's options by slot, the credential's slot first.
(defn slot-ids [scheme]
  (let [slot (when (vs/ismap scheme) (vs/getprop scheme "slot"))
        rank (fn [k] (let [i (.indexOf ^java.util.List SLOTS k)] (if (neg? i) (count SLOTS) i)))]
    (if (vs/ismap slot)
      (mapv #(vs/getprop slot %) (sort-by rank (map str (vs/keysof slot))))
      [])))

;; A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
(defn set-ids [s]
  (vec (distinct (filter string? (mapcat (fn [scheme]
                                           (if (#{"client" "refresh"} (vs/getprop scheme "kind"))
                                             [(vs/getprop (vs/getprop scheme "slot") "token")]
                                             (slot-ids scheme)))
                                         (schemes-of s))))))

;; The options the first set binds, at their ids, a key or user first.
(defn bound-ids []
  (if-let [first-set (first (sets))] (set-ids first-set) (slot-ids (first (schemes)))))

;; Where this SDK sets the options the first set binds.
(defn bound [] (mapv path-of (bound-ids)))

;; Where a test sets the option of a record id.
(defn setting-path [id]
  (let [e (core/OPTION id)] (or (:home e) (:path e) id)))

;; The options that give a scheme, the first set's by default, a credential:
;; its first slot takes `value`, its second `second`.
(defn credential
  ([value] (credential value nil nil))
  ([value second] (credential value second nil))
  ([value second scheme]
   (let [ids (if (some? scheme) (slot-ids scheme) (bound-ids))
         out (vs/jm)]
     (doseq [[i id] (map-indexed vector ids)]
       (let [v (case i 0 value 1 second nil)]
         (when (some? v) (place out (setting-path id) v))))
     out)))

;; The set a client of these options, at the generator's paths, uses. A set
;; is chosen by the values its schemes' slots hold too.
(defn set-of
  ([] (set-of nil))
  ([opts]
   (let [ids (distinct (concat ["auth.active" "auth.scheme" "server.name" "base"]
                               (for [s (sets) scheme (schemes-of s)
                                     :let [slot (vs/getprop scheme "slot")]
                                     :when (vs/ismap slot)
                                     k (vs/keysof slot)
                                     :let [id (vs/getprop slot k)]
                                     :when (string? id)]
                                 id)))
         scope (vs/jm)
         _ (doseq [id ids]
             (let [v (walk opts id)]
               (when (some? v) (place scope id v))))
         held (at-home (core/client-options (client/test-sdk nil (as-given scope))))
         name (walk held "auth.scheme")]
     (first (filter #(and (some? name) (= name (vs/getprop % "name"))) (sets))))))

;; The options the model requires, each with the value a test that leaves it out gives.
(def ^:private ASKED (delay (filterv #(some? (:example %)) (:entries @INDEX))))

;; Whether a value put at a path would replace none.
(defn- vacant? [opts path]
  (loop [node opts [k & more] (str/split path #"\.")]
    (cond
      (not (instance? java.util.Map node)) false
      (not (.containsKey ^java.util.Map node k)) true
      more (recur (.get ^java.util.Map node k) more)
      :else false)))

;; The options of a client that sets none, read once.
(def ^:private STARTED (delay (core/client-options (client/test-sdk nil nil))))

(defn- turned-on? [opts name]
  (let [path (path-of (str "feature." name ".active"))
        own (walk opts path)]
    (true? (if (some? own) own (walk @STARTED path)))))

;; Options at their paths, with the example of each required one a live client
;; lacks but those at `left`: a feature's only where they, or the model, turn
;; the feature on, and for the scheme the set their own credential chooses.
(defn filled [opts & left]
  (if (empty? @ASKED)
    opts
    (changed (or opts (vs/jm))
             (fn [out]
               (when-not (some #(true? (walk out (path-of %))) ["test.active" "feature.test.active"])
                 (doseq [{:keys [id path feature example]} @ASKED]
                   (when (and (not (some #{path} left))
                              (vacant? out path)
                              (or (nil? feature) (turned-on? out feature)))
                     (let [name (when (= "auth.scheme" id) (vs/getprop (set-of (at-home out)) "name"))]
                       (place out path (if (and (string? name) (seq name)) name (copy example)))))))))))

;; The scheme a client of these options uses, where its set holds one.
(defn scheme-of
  ([] (scheme-of nil))
  ([opts]
   (let [listed (schemes-of (set-of opts))]
     (when (= 1 (count listed))
       (let [name (vs/getprop (first listed) "name")]
         (first (filter #(= name (vs/getprop % "name")) (schemes))))))))

;; Whether a client of these options would sign: its set holds a scheme the
;; hmac feature signs with.
(defn signs?
  ([] (signs? nil))
  ([opts] (boolean (some #(= "hmac" (vs/getprop % "kind")) (schemes-of (set-of opts))))))

;; Why a test of where the credential goes skips: no scheme places one alone where
;; the client signs or sends several, or each encodes the key a raw case sends as given.
(def UNKEYED (str "a client of these options signs or sends several credentials, and this SDK declares no scheme "
                  "placing one alone where its primary does"))
(def UNRAW (str "this SDK declares no scheme sending a key as given where its primary "
                "places one"))

;; The kinds of scheme that place a credential, and those that send it as given.
(def PLACING ["apikey" "bearer" "basic"])
(def RAW ["apikey" "bearer"])

(defn where-of [scheme]
  (let [in (vs/getpath scheme "auth.in")]
    (if (and (string? in) (seq in)) in "header")))

;; The name a scheme sends under, which the config omits where it is the default.
(defn sent-as [scheme]
  (let [name (vs/getpath scheme "auth.name")]
    (if (and (string? name) (seq name)) name "Authorization")))

(defn- sent-at [scheme]
  (let [where (where-of scheme)]
    [where (if (= "header" where) (core/lower (sent-as scheme)) (sent-as scheme))]))

(defn scheme-at [where name] (vs/jm "auth" (vs/jm "in" where "name" name)))

;; The schemes of a set that place a credential, where a signer signs.
(defn placers [s] (filterv #(not= "hmac" (vs/getprop % "kind")) (schemes-of s)))

;; Whether a scheme of each of these lists sends its credential under one name.
(defn shares-name? [ours theirs]
  (boolean (some (set (map sent-at theirs)) (map sent-at ours))))

;; A header name in lower case, and with its first letter upper case.
(defn spellings [name]
  (let [lower (core/lower name)]
    [lower (str (.toUpperCase ^String (subs lower 0 1) java.util.Locale/ROOT) (subs lower 1))]))

;; The options that set a value under a scheme's name for every call: a header
;; or a cookie, in each spelling of the header, or a parameter's default.
(defn ways [scheme value]
  (let [name (sent-as scheme)
        spelled (fn [header text] (mapv (fn [own] ["headers" (vs/jm own text)]) (spellings header)))]
    (case (where-of scheme)
      "query" [["params" (vs/jm name value)]]
      "cookie" (spelled "cookie" (str "theme=dark; " name "=" value))
      (spelled name value))))

(defn shown-way [[at value]] (str at " " (vs/stringify value)))

;; What a request carries under a scheme's name where the scheme sends it, every
;; copy joined, so one still holding a refused credential fails; nil for none.
(defn found-at [url headers scheme]
  (let [[where name] (sent-at scheme)
        parted (fn [text sep] (conj (str/split text sep 2) ""))
        decoded (fn [s] (java.net.URLDecoder/decode ^String (str/replace s "+" "%2B") "UTF-8"))
        held (fn [header] (for [[k v] headers :when (= header (core/lower k))] (str v)))
        found (case where
                "query" (for [pair (str/split (second (parted (str url) #"\?")) #"&")
                              :let [[k v] (parted pair #"=")]
                              :when (= name (decoded k))]
                          (decoded v))
                "cookie" (for [piece (str/split (str/join ";" (held "cookie")) #";")
                               :let [[k v] (parted (str/trim piece) #"=")]
                               :when (= name k)]
                           v)
                (held name))]
    (when (seq found) (str/join ", " found))))

;; A test of where the credential goes needs a scheme of one of `kinds`, sent
;; alone. Options are kept where the client's scheme is of those kinds and no
;; other scheme of them holds the values; else they are pinned to the first
;; such scheme placing where the primary does, each value moved by position
;; from the scheme holding it; nil where there is none. Options at the
;; generator's paths.
(defn keyed
  ([] (keyed nil))
  ([opts] (keyed opts PLACING))
  ([opts kinds]
   (let [given (copy (if (vs/ismap opts) opts (vs/jm)))
         chosen-set (set-of given)]
     (if (nil? chosen-set)
       given
       (let [kind? (fn [s] (contains? (set kinds) (vs/getprop s "kind")))
             holds? (fn [ids] (some #(some? (walk given %)) ids))
             chosen (scheme-of given)
             own (if (some? chosen) (slot-ids chosen) (set-ids chosen-set))
             holder (when-not (holds? own)
                      (first (for [s (sets) x (schemes-of s)
                                   :when (and (kind? x) (holds? (slot-ids x)))]
                               x)))]
         (if (and (some? chosen) (kind? chosen) (nil? holder))
           given
           (let [all (schemes)
                 alone (set (keep #(let [l (schemes-of %)] (when (= 1 (count l)) (vs/getprop (first l) "name")))
                                  (sets)))
                 target (first (filter #(and (contains? alone (vs/getprop % "name")) (kind? %)
                                             (= (where-of (first all)) (where-of %)))
                                       all))]
             (when (some? target)
               (let [to (slot-ids target)
                     values (mapv #(take! given (str/split % #"\."))
                                  (if (some? holder) (slot-ids holder) own))]
                 (place given "auth.scheme" (vs/getprop target "name"))
                 (doseq [[i [found v]] (map-indexed vector values)]
                   (when (and found (< i (count to)))
                     (place given (nth to i) v)))
                 given)))))))))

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

;; The client's accessor of the named entity, or nil. One whose name the
;; client holds itself ends in an underscore.
(defn accessor [ename]
  (some #(requiring-resolve (symbol "sdk.api" %)) [(str ename "_") (str ename)]))
