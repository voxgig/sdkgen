;; ProjectName SDK file flow content.
;;
;; The content a file flow's steps move, by the rule apidef writes beside
;; each step's size and seed: k = (seed + 7 * floor(i / 2)) mod n; bytes use
;; n = 256 and byte k; text uses n = 96 and character 32 + k, or a line feed
;; where k = 95. `run-rows` is the rule's own test, against the rows apidef
;; pins in its content fixture.
(ns sdk.filecontent
  (:require [sdk.testutil :as t]
            [voxgig.struct :as vs]
            [clojure.string :as str]))

(defn content [kind size seed]
  (let [n (if (= "text" kind) 96 256)
        ks (map (fn [i] (mod (+ seed (* 7 (quot i 2))) n)) (range size))]
    (if (= "text" kind)
      (apply str (map (fn [k] (if (= 95 k) "\n" (char (+ 32 k)))) ks))
      (byte-array (map unchecked-byte ks)))))

(def ^:private ROWS
  [["bytes" 8 0 "000007070e0e1515"]
   ["bytes" 6 250 "fafa01010808"]
   ["bytes" 1 9 "09"]
   ["bytes" 0 3 ""]
   ["text" 6 0 "\"  ''..\""]
   ["text" 4 94 "\"~~%%\""]
   ["text" 3 95 "\"\\n\\n&\""]])

(defn- hex [^bytes b] (apply str (map #(format "%02x" (bit-and % 0xff)) b)))

(defn run-rows [rec]
  (doseq [[kind size seed expected] ROWS]
    (t/run-check rec (str "filecontent: " kind " " size " " seed)
                 (fn [] (let [got (content kind size seed)]
                          (t/is-eq (if (= "bytes" kind) (hex got) (vs/jsonify got)) expected "the content")))))
  (t/run-check rec "filecontent: a full write holds each pair the rule promises"
               (fn []
                 (let [bytes (str/join " " (re-seq #".." (hex (content "bytes" 512 1))))
                       text (content "text" 192 1)]
                   (doseq [pair ["00 00" "ff ff" "0d 0d" "0a 0a" "22 22" "2d 2d"]]
                     (t/is-true (str/includes? bytes pair) pair))
                   (doseq [pair ["\n\n" "\"\"" "--"]]
                     (t/is-true (str/includes? text pair) (pr-str pair)))))))
