;; ProjectName SDK test utilities (shared assertion + reporting helpers).
(ns sdk.testutil
  (:require [voxgig.struct :as vs]
            [sdk.core :as core]
            [sdk.client :as client]
            [sdk.config :as config]))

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


;; Whether a client of these options would sign: its scheme is one the hmac
;; feature signs with.
(defn signs?
  ([] (signs? nil))
  ([opts]
   (let [scope (vs/jm)
         _ (doseq [k ["auth" "server" "base"]]
             (when (and (vs/ismap opts) (.containsKey ^java.util.Map opts k))
               (.put ^java.util.Map scope k (.get ^java.util.Map opts k))))
         schemes (let [s (vs/getprop (config/shared-config) "schemes")] (if (vs/islist s) (filterv vs/ismap (vec s)) []))
         name (vs/getpath (core/client-options-map (client/test-sdk nil scope)) "auth.scheme")
         chosen (first (filter #(and (some? name) (= name (vs/getprop % "name"))) schemes))]
     (boolean (and (some? chosen) (= "hmac" (vs/getprop chosen "kind")))))))

;; A test of where the credential goes needs a scheme that places one. Where a
;; client of these options would sign, they are pinned to the first declared
;; scheme placing a key where the primary does; nil where there is none.
(def UNKEYED (str "a client of these options signs, and this SDK declares no scheme "
                  "placing a credential where its primary does"))

(defn- placement [auth]
  (let [in (when (vs/ismap auth) (vs/getprop auth "in"))]
    (if (and (string? in) (seq in)) in "header")))

(defn keyed
  ([] (keyed nil))
  ([opts]
   (let [given (java.util.LinkedHashMap. ^java.util.Map (if (vs/ismap opts) opts (vs/jm)))]
     (if-not (signs? given)
       given
       (let [config (config/shared-config)
             schemes (let [s (vs/getprop config "schemes")] (if (vs/islist s) (filterv vs/ismap (vec s)) []))
             primary (placement (vs/getpath config "options.auth"))
             placing (first (filter #(and (not= "hmac" (vs/getprop % "kind")) (= primary (placement (vs/getprop % "auth"))))
                                    schemes))]
         (when (some? placing)
           (let [auth (java.util.LinkedHashMap. ^java.util.Map (let [a (.get given "auth")]
                                                                 (if (vs/ismap a) a (vs/jm))))]
             (.put auth "scheme" (vs/getprop placing "name"))
             (.put given "auth" auth)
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
