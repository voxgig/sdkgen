;; ProjectName SDK feature behaviour tests.
;;
;; Drives each shipped feature through an offline miniature of the operation
;; pipeline (same hook order + short-circuit rules as the generated entity
;; ops) against a configurable mock transport. Timing uses an injectable
;; virtual clock, so the suite is deterministic.
(ns sdk.test.feature
  (:require [sdk.client :as client]
            [sdk.core :as core]
            [sdk.features :as features]
            [sdk.config :as config]
            [sdk.testutil :as t]
            [voxgig.struct :as vs]
            [clojure.string :as str]))

(defn- mget [m k] (when (instance? java.util.Map m) (.get ^java.util.Map m k)))

(defn feature-present? [name]
  (let [f (vs/getprop (config/shared-config) "feature")]
    (and (vs/ismap f) (some? (vs/getprop f name)))))

(defn- present? [name]
  (or (feature-present? name)
      (binding [*out* *err*]
        (println (str "skip: feature not present in this SDK: " name))
        false)))

(defn fspec [name & kvs] {"name" name "options" (if (seq kvs) (apply vs/jm kvs) (vs/jm))})

(defn default-method [opname]
  (cond (= opname "create") "POST" (or (= opname "update") (= opname "patch")) "PATCH" (= opname "remove") "DELETE" :else "GET"))

(defn make-response [status data headers]
  (let [h (vs/jm)]
    (when (vs/ismap headers) (doseq [item (or (vs/items headers) [])]
                               (.put ^java.util.Map h (core/lower (str (vs/getprop item 0))) (vs/getprop item 1))))
    (vs/jm "status" status "statusText" (if (< status 400) "OK" "ERR") "body" "not-used"
           "json" (fn [] data) "headers" h)))

;; make-response as the SDK's own transport answers: the text it read, and the
;; values it parsed from it.
(defn make-texted
  ([text] (make-texted text nil))
  ([text headers]
   (doto ^java.util.Map (make-response 200 nil headers)
     (.put "json" (core/text-json text (core/json-parse text))) (.put "body" text) (.put "unreadable" false))))

(defn default-server []
  (fn [_fctx _url fetchdef]
    (let [method (core/upper (str (or (vs/getprop fetchdef "method") "GET")))]
      (if (= method "GET")
        [(make-response 200 (vs/jm "ok" true "method" method) nil) nil]
        [(make-response 200 (vs/jm "ok" true "method" method "echo" (vs/getprop fetchdef "body")) nil) nil]))))

(defn recording-server [reply]
  (let [calls (atom [])
        server (fn [_fctx url fetchdef]
                 (swap! calls conj (vs/jm "url" url "fetchdef" fetchdef))
                 (if reply (reply (count @calls) fetchdef)
                     [(make-response 200 (vs/jm "ok" true "n" (count @calls)) nil) nil]))]
    [server calls]))

;; Virtual clock.
(defn make-clock [] (atom 0))
(defn clock-now [c] (fn [] @c))
(defn clock-sleeper [c] (fn [ms] (swap! c + (or ms 0))))
(defn clock-advance [c ms] (swap! c + ms))

;; A clock standing at 0 for the calling thread and at `later` for any other.
(defn worker-clock [later]
  (let [caller (Thread/currentThread)]
    (fn [] (if (identical? (Thread/currentThread) caller) 0 later))))

(defn fake-entity [name] {:get-name (fn [] name)})

(defn- merge-headers [base extra]
  (let [out (if (vs/ismap base) (vs/clone base) (vs/jm))]
    (when (vs/ismap extra) (doseq [item (or (vs/items extra) [])]
                             (.put ^java.util.Map out (vs/getprop item 0) (vs/getprop item 1))))
    out))

(defn- build-url [spec]
  (let [q (or (core/oget spec :query) (vs/jm))
        ks (sort (filter (fn [k] (some? (vs/getprop q k))) (or (vs/keysof q) [])))
        qs (str/join "&" (map (fn [k] (str (vs/escurl (str k)) "=" (vs/escurl (str (vs/getprop q k))))) ks))]
    (str (core/oget spec :base) (core/oget spec :path) (if (empty? qs) "" (str "?" qs)))))

(defn- populate-result [ctx fetched fetch-err]
  (let [result (core/make-result (vs/jm))]
    (core/oset! ctx :result result)
    (cond
      fetch-err (core/oset! result :err fetch-err)
      (nil? fetched) (core/oset! result :err (core/ctx-error ctx "op_no_response" "response: undefined"))
      :else
      (let [response (core/oget ctx :response)
            headers (vs/jm)]
        (core/oset! result :status (core/oget response :status))
        (core/oset! result :status-text (core/oget response :status-text))
        (when (vs/ismap (core/oget response :headers))
          (doseq [item (or (vs/items (core/oget response :headers)) [])]
            (.put ^java.util.Map headers (core/lower (str (vs/getprop item 0))) (vs/getprop item 1))))
        (core/oset! result :headers headers)
        (when (core/oget response :json) (core/oset! result :body ((core/oget response :json))))
        (core/oset! result :resdata (core/oget result :body))
        (when (>= (core/oget result :status) 400)
          (core/oset! result :err (core/ctx-error ctx "request_status"
                                                  (str "request: " (core/oget result :status) ": " (core/oget result :status-text)))))
        (when (nil? (core/oget result :err)) (core/oset! result :ok true))))))

;; `options`, when given, are client options from make-options, and
;; `cleancfg` the clean registry it fills beside them.
(defn make-harness [feature-specs & {:keys [server base headers options cleancfg] :or {base "http://api.test"}}]
  (let [headers (or headers (vs/jm))
        utility (core/make-utility)
        _ (core/oset! utility :fetcher (or server (default-server)))
        fpath (:path (core/OPTION "feature"))
        opts (if (vs/ismap options)
               (doto ^java.util.Map options (vs/setpath fpath (vs/jm)))
               (t/at-path (vs/jm "base" base "headers" headers "feature" (vs/jm))))
        client {:features (atom []) :mode (atom "test") :store (atom {})
                :options (atom opts)}
        rootctx (core/make-context (vs/jm "client" client "utility" utility "options" (deref (:options client))
                                          "cleancfg" cleancfg) nil)]
    (doseq [fs feature-specs]
      (let [name (get fs "name")]
        (when (feature-present? name)
          (let [f (features/make-feature name)
                fopts (let [o (vs/jm "active" true)]
                        (doseq [item (or (vs/items (or (get fs "options") (vs/jm))) [])]
                          (.put ^java.util.Map o (vs/getprop item 0) (vs/getprop item 1)))
                        o)]
            (.put ^java.util.Map (vs/getpath (deref (:options client)) fpath) name fopts)
            ((get (deref f) "init") rootctx fopts)
            (swap! (:features client) conj f)))))
    {:client client :utility utility :rootctx rootctx :base base :headers headers :booted (atom false)}))

(defn h-ready [h] (when-not @(:booted h) (reset! (:booted h) true) (core/feature-hook (:rootctx h) "PostConstruct")))
(defn h-track [h k] (core/client-track (:client h) k))
(defn h-feature [h name] (first (filter (fn [f] (= (core/feature-get-name f) name)) @(:features (:client h)))))

(defn h-op [h & {:keys [opname entity method path point query headers body ctrl reqmatch reqdata]
                 :or {opname "load" entity "widget"}}]
  (let [utility (:utility h) rootctx (:rootctx h)
        method (or method (default-method opname))
        ctx (core/make-context (vs/jm "opname" opname "entity" (fake-entity entity) "ctrl" (or ctrl (vs/jm))
                                      "reqmatch" reqmatch "reqdata" reqdata) rootctx)]
    (when point (core/oset! ctx :point point))
    (core/feature-hook ctx "PostConstructEntity")
    (try
      (core/feature-hook ctx "PrePoint")
      (when (core/sdk-error? (core/out-get ctx "point")) (core/sdk-throw (core/out-get ctx "point")))
      (core/feature-hook ctx "PreSpec")
      (let [spec (core/make-spec (vs/jm "method" method "base" (:base h) "path" (or path (str "/" entity))
                                        "params" (vs/jm) "headers" (merge-headers (:headers h) headers)
                                        "query" (or query (vs/jm)) "body" body "step" "start"))]
        (core/oset! ctx :spec spec)
        (core/feature-hook ctx "PreRequest")
        (let [url (build-url spec)]
          (core/oset! spec :url url)
          ;; The body serialised, as make-fetch-def serialises a structured body.
          (let [fetchdef (vs/jm "url" url "method" (core/oget spec :method)
                                "headers" (core/oget spec :headers)
                                "body" (let [b (core/oget spec :body)] (if (vs/isnode b) (vs/jsonify b (vs/jm "indent" 0)) b)))
                _ (when-let [signal (core/oget (core/oget ctx :ctrl) :signal)]
                    (.put ^java.util.Map fetchdef "signal" signal))
                _ (core/out-set! ctx "fetchdef" fetchdef)
                [fetched fetch-err] ((core/uget ctx :fetcher) ctx url fetchdef)]
            (core/oset! ctx :response (when (vs/ismap fetched) (core/make-response fetched)))
            (core/feature-hook ctx "PreResponse")
            (populate-result ctx fetched fetch-err)
            (core/feature-hook ctx "PreResult")
            (core/feature-hook ctx "PreDone")
            (let [result (core/oget ctx :result)]
              (if (and result (core/oget result :ok))
                {"ok" true "data" (core/oget result :resdata) "result" result "ctx" ctx}
                (core/sdk-throw (or (and result (core/oget result :err))
                                    (core/ctx-error ctx "op_failed" "operation failed"))))))))
      (catch clojure.lang.ExceptionInfo e
        (let [err (core/ex->sdk e)]
          (core/oset! (core/oget ctx :ctrl) :err err)
          (core/feature-hook ctx "PreUnexpected")
          {"ok" false "error" err "result" (core/oget ctx :result) "ctx" ctx})))))

(defn- node [v]
  (cond (map? v) (apply vs/jm (mapcat (fn [[k x]] [k (node x)]) v))
        (vector? v) (apply vs/jt (map node v))
        :else v))

;; What the config says of a list's paging, the answer the list gets, the
;; requests it sends and the record it leaves. One with `answers` gets them in
;; turn, and its record is that of the last one.
(def ^:private paging-cases
  [{"name" "a cursor at another path" "page" {"cursor" "body.meta.after"}
    "res" {"cursor" "c1" "meta" {"after" "c2"}}
    "urls" ["/w" "/w?cursor=c2"] "paging" {"cursor" "c2" "hasMore" true}}
   {"name" "no cursor at its path" "page" {"cursor" "body.meta.after"}
    "res" {"cursor" "c1" "meta" {"after" ""}}
    "urls" ["/w"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "a cursor in the body" "fields" ["about" "cursor" "limit"]
    "options" {"limit" 5} "body" {"about" "x"} "res" {"next_cursor" "c2"}
    "urls" ["/w" "/w"] "paging" {"cursor" "c2" "hasMore" true}
    "bodies" [{"about" "x" "limit" 5} {"about" "x" "cursor" "c2" "limit" 5}]}
   {"name" "a page number in the body" "fields" ["page"] "res" {"next_page" 2}
    "urls" ["/w" "/w"] "paging" {"nextPage" 2 "hasMore" true}
    "bodies" [{"page" 1} {"page" 2}]}
   {"name" "a more flag that wins over a cursor"
    "page" {"cursor" "body.page.end" "more" "body.page.more"}
    "res" {"has_more" true "page" {"end" "c9" "more" false}}
    "urls" ["/w"] "paging" {"cursor" "c9" "hasMore" false}}
   {"name" "a total" "page" {"total" "body.meta.count"}
    "res" {"meta" {"count" 240}}
    "urls" ["/w"] "paging" {"totalCount" 240 "hasMore" false}}
   {"name" "a total the header states" "page" {"total" "body.meta.count"}
    "headers" {"x-total-count" "5"} "res" {"meta" {"count" 240}}
    "urls" ["/w"] "paging" {"totalCount" 5 "hasMore" false}}
   {"name" "a relative next link at another path" "page" {"next" "body.links.next"}
    "options" {"next" "url"} "res" {"links" {"next" "?after=2"}}
    "urls" ["/w" "/w?after=2"] "paging" {"next" "/w?after=2" "hasMore" true}}
   {"name" "a route that takes a cursor" "query" ["cursor"]
    "res" {} "urls" ["/w"] "paging" {"hasMore" false}}
   {"name" "a route that takes a cursor and a page number" "query" ["cursor" "page"]
    "res" {} "urls" ["/w?page=1"] "paging" {"hasMore" false}}
   {"name" "a blank cursor"
    "answers" [{"res" {"next_cursor" "c2"}} {"res" {"next_cursor" " "}}]
    "urls" ["/w" "/w?cursor=c2"]
    "paging" {"cursor" nil "hasMore" false "unreachable" nil}}
   {"name" "a blank header"
    "answers" [{"res" {} "headers" {"x-next-page" "2"}}
      {"res" {} "headers" {"x-next-page" "" "x-total-count" ""}}]
    "urls" ["/w" "/w?page=2"]
    "paging" {"nextPage" nil "totalCount" nil "hasMore" false}}
   {"name" "a cursor of 0" "query" ["cursor"]
    "answers" [{"res" {"next_cursor" 7}} {"res" {"next_cursor" 0}}]
    "urls" ["/w" "/w?cursor=7"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "a next page of 0"
    "answers" [{"res" {} "headers" {"x-next-page" "2"}}
      {"res" {} "headers" {"x-next-page" "0"}}]
    "urls" ["/w" "/w?page=2"] "paging" {"nextPage" nil "hasMore" false}}
   {"name" "a next page of false"
    "answers" [{"res" {"next_page" 2}} {"res" {"next_page" false}}]
    "urls" ["/w" "/w?page=2"] "paging" {"nextPage" nil "hasMore" false}}
   {"name" "more pages by their number" "query" ["page"]
    "answers" [{"res" {"has_more" true}} {"res" {"has_more" true}}
      {"res" {"has_more" false}}]
    "urls" ["/w?page=1" "/w?page=2" "/w?page=3"]
    "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "more pages by their number in the body" "fields" ["page"]
    "answers" [{"res" {"has_more" true}} {"res" {"has_more" false}}]
    "urls" ["/w" "/w"] "paging" {"nextPage" nil "hasMore" false}
    "bodies" [{"page" 1} {"page" 2}]}
   {"name" "more pages and nothing to ask with"
    "answers" [{"res" {"has_more" true}}]
    "urls" ["/w"]
    "paging" {"nextPage" nil "hasMore" false "unreachable" true}}
   {"name" "a link to the page just asked for" "query" ["page"] "options" {"limit" 5}
    "answers" [{"res" {"next" "/w?page=1"}}]
    "urls" ["/w?limit=5&page=1"]
    "paging" {"next" "/w?page=1" "hasMore" false "unreachable" true}}
   {"name" "the page number just asked for" "query" ["page"]
    "answers" [{"res" {"next_page" 2}} {"res" {"next_page" 2}}]
    "urls" ["/w?page=1" "/w?page=2"]
    "paging" {"nextPage" 2 "hasMore" false "unreachable" true}}
   {"name" "a cursor that comes back"
    "answers" [{"res" {"next_cursor" "c2"}} {"res" {"next_cursor" "c2"}}]
    "urls" ["/w" "/w?cursor=c2"]
    "paging" {"cursor" "c2" "hasMore" false "unreachable" true}}
   {"name" "a scroll until a page is empty" "query" ["cursor"]
    "page" {"cursor" "headers.x-cursor"}
    "answers" [{"res" [1] "headers" {"x-cursor" "s1"}}
      {"res" [2] "headers" {"x-cursor" "s1"}}
      {"res" [] "headers" {"x-cursor" "s1"}}]
    "urls" ["/w" "/w?cursor=s1" "/w?cursor=s1"]
    "paging" {"cursor" nil "hasMore" false "unreachable" nil}}
   {"name" "an empty page with a new cursor" "query" ["cursor"]
    "page" {"cursor" "headers.x-cursor"}
    "answers" [{"res" [] "headers" {"x-cursor" "c2"}} {"res" [1] "headers" {}}]
    "urls" ["/w" "/w?cursor=c2"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "a link beside the cursor just asked for" "query" ["cursor"]
    "answers" [{"res" {"next_cursor" "c2"}}
      {"res" {"cursor" "c2" "next" "/w?cursor=c3"}} {"res" {"cursor" "c3"}}]
    "urls" ["/w" "/w?cursor=c2" "/w?cursor=c3"]
    "paging" {"cursor" nil "hasMore" false}}
   {"name" "a page number beside a cursor the route does not declare" "query" ["page"]
    "answers" [{"res" {"next_cursor" "c2" "next_page" 2}} {"res" {}}]
    "urls" ["/w?page=1" "/w?page=2"] "paging" {"hasMore" false}}
   {"name" "a cursor beside an empty next cursor"
    "answers" [{"res" {"cursor" "c1" "next_cursor" nil}}]
    "urls" ["/w"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "a link to another origin"
    "answers" [{"res" {"next" "https://other.test/w?page=2"}}]
    "urls" ["/w"]
    "paging" {"next" nil "foreign" "https://other.test/w?page=2"
      "hasMore" false "unreachable" true}}
   {"name" "a URL for the next page"
    "answers" [{"res" {"next_page" "http://api.test/w?page=2"}} {"res" {"next_page" nil}}]
    "urls" ["/w" "/w?page=2"] "paging" {"next" nil "nextPage" nil "hasMore" false}}
   {"name" "a path for the next page"
    "answers" [{"res" {"nextPage" "/w?after=2"}} {"res" {"nextPage" ""}}]
    "urls" ["/w" "/w?after=2"] "paging" {"next" nil "nextPage" nil "hasMore" false}}
   {"name" "a page number where a next is a link" "options" {"next" "url"}
    "answers" [{"res" {"next_page" "2"}} {"res" {}}]
    "urls" ["/w" "/w?page=2"] "paging" {"next" nil "hasMore" false}}
   {"name" "a next that is a page number" "query" ["page"]
    "answers" [{"res" {"next" 2}} {"res" {"next" "3"}} {"res" {"next" nil}}]
    "urls" ["/w?page=1" "/w?page=2" "/w?page=3"]
    "paging" {"cursor" nil "nextPage" nil "hasMore" false}}
   {"name" "a page number at another path" "page" {"next" "body.meta.next"} "query" ["page"]
    "answers" [{"res" {"meta" {"next" 2}}} {"res" {"meta" {"next" nil}}}]
    "urls" ["/w?page=1" "/w?page=2"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "a number on a route that takes a cursor" "query" ["cursor" "page"]
    "answers" [{"res" {"next" 2}} {"res" {"next" nil}}]
    "urls" ["/w?page=1" "/w?cursor=2"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "a number the option reads as a cursor" "options" {"next" "cursor"} "query" ["page"]
    "answers" [{"res" {"next" 2}} {"res" {"next" nil}}]
    "urls" ["/w?page=1" "/w?cursor=2"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "a link inside a next"
    "answers" [{"res" {"next" {"href" "?after=2"}}} {"res" {"next" {"url" "/w?after=3"}}}
      {"res" {"next" {"page" 4}}}]
    "urls" ["/w" "/w?after=2" "/w?after=3"]
    "paging" {"next" nil "cursor" nil "hasMore" false}}
   {"name" "a link inside an object at another path" "page" {"next" "body._links.next"}
    "answers" [{"res" {"_links" {"next" {"href" "?page=2"}}}} {"res" {"_links" {}}}]
    "urls" ["/w" "/w?page=2"] "paging" {"next" nil "cursor" nil "hasMore" false}}
   {"name" "a next that is a flag" "query" ["page"]
    "answers" [{"res" {"next" true}} {"res" {"next" false}}]
    "urls" ["/w?page=1" "/w?page=2"] "paging" {"cursor" nil "nextPage" nil "hasMore" false}}
   {"name" "a flag where the cursor belongs" "page" {"cursor" "body.meta.after"}
    "answers" [{"res" {"meta" {"after" true}}}]
    "urls" ["/w"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "an object where a cursor goes in the query" "query" ["cursor"]
    "answers" [{"res" {"next_cursor" {"id" 5}}}]
    "urls" ["/w"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "an object where a cursor goes in the body" "fields" ["about" "cursor"]
    "body" {"about" "x"}
    "answers" [{"res" {"next_cursor" {"id" 5}}} {"res" {"next_cursor" [6]}}
      {"res" {"next_cursor" {}}}]
    "urls" ["/w" "/w" "/w"] "paging" {"cursor" nil "hasMore" false}
    "bodies" [{"about" "x"} {"about" "x" "cursor" {"id" 5}} {"about" "x" "cursor" [6]}]}
   {"name" "a page count" "query" ["page"]
    "answers" [{"res" {"totalPages" 3}} {"res" {"totalPages" 3}} {"res" {"totalPages" 3}}]
    "urls" ["/w?page=1" "/w?page=2" "/w?page=3"]
    "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "a page count at another path" "page" {"pages" "body.meta.of"} "fields" ["page"]
    "answers" [{"res" {"total_pages" 1 "meta" {"of" "3"}}} {"res" {"total_pages" 9 "meta" {}}}]
    "urls" ["/w" "/w"] "paging" {"nextPage" nil "hasMore" false}
    "bodies" [{"page" 1} {"page" 2}]}
   {"name" "a page size and a total" "page" {"total" "body.total"} "query" ["page"]
    "options" {"startPage" 5} "answers" [{"res" {"pages" [3] "limit" 2 "total" 4}}
      {"res" {"pages" [3] "limit" 2 "total" 4}}]
    "urls" ["/w?page=5" "/w?page=6"] "paging" {"totalCount" 4 "nextPage" nil "hasMore" false}}
   {"name" "a page size at another path" "page" {"size" "body.meta.size"} "query" ["page"]
    "answers" [{"res" {"meta" {"size" 2}} "headers" {"x-total-count" "3"}}
      {"res" {"meta" {"size" 2}} "headers" {"x-total-count" "3"}}]
    "urls" ["/w?page=1" "/w?page=2"] "paging" {"totalCount" 3 "nextPage" nil "hasMore" false}}
   {"name" "a page size that only the request states" "options" {"limit" 2} "query" ["page"]
    "answers" [{"res" {"size" 2} "headers" {"x-total-count" "3"}}]
    "urls" ["/w?limit=2&page=1"] "paging" {"totalCount" 3 "nextPage" nil "hasMore" false}}
   {"name" "a page size of 0" "query" ["page"]
    "answers" [{"res" {"pageSize" 0} "headers" {"x-total-count" "3"}}]
    "urls" ["/w?page=1"] "paging" {"totalCount" 3 "nextPage" nil "hasMore" false}}
   {"name" "an empty page before the last" "page" {"pages" "headers.x-pages"} "query" ["page"]
    "answers" [{"res" [1] "headers" {"x-pages" "3"}} {"res" [] "headers" {"x-pages" "3"}}]
    "urls" ["/w?page=1" "/w?page=2"]
    "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "a next link whose URL holds a comma" "query" ["page"]
    "answers" [{"res" {"id" 3} "headers" {"link" "</w,x?page=2>; rel=next"}} {"res" {"id" 3}}]
    "urls" ["/w?page=1" "/w,x?page=2"] "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "a next page given as an object" "query" ["page"]
    "answers" [{"res" {"next_page" {"offset" "b" "path" "/w?offset=b" "uri" "http://api.test/w?offset=b"}}}
      {"res" {"nextPage" {"href" "/w?offset=c"}}} {"res" {"next_page" nil}}]
    "urls" ["/w?page=1" "/w?offset=b" "/w?offset=c"] "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "a next object that holds a uri, and one without a link" "query" ["page"]
    "answers" [{"res" {"next" {"uri" "/w?after=2"}}} {"res" {"next_page" {"offset" "c"}}}]
    "urls" ["/w?page=1" "/w?after=2"] "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "a page count beside a link that is not next" "query" ["page"]
    "answers" [{"res" {"last_page" 3} "headers" {"link" "</w?page=1>; rel=prev"}}]
    "urls" ["/w?page=1"] "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "a page count beside an empty header" "query" ["page"]
    "answers" [{"res" {"pageCount" 3} "headers" {"x-next-page" ""}}]
    "urls" ["/w?page=1"] "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "a page count beside a next of null" "query" ["page"]
    "answers" [{"res" {"totalPages" 3 "next" nil}}]
    "urls" ["/w?page=1"] "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "a page count beside a flag the model names" "page" {"more" "body.meta.more"}
    "query" ["page"] "answers" [{"res" {"totalPages" 3}}]
    "urls" ["/w?page=1"] "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "a page count on a route that takes no page"
    "answers" [{"res" {"totalPages" 3}}]
    "urls" ["/w"] "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "a page count from page 0" "page" {"pages" "headers.x-pages"} "query" ["page"]
    "options" {"startPage" 0} "answers" [{"res" [1 2] "headers" {"x-pages" "3"}}
      {"res" [3 4] "headers" {"x-pages" "3"}} {"res" [5] "headers" {"x-pages" "3"}}]
    "urls" ["/w?page=0" "/w?page=1" "/w?page=2"]
    "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "the next page by its header from page 0" "query" ["page"] "options" {"startPage" 0}
    "answers" [{"res" [1 2] "headers" {"x-next-page" "1"}}
      {"res" [3 4] "headers" {"x-next-page" "2"}} {"res" [5] "headers" {"x-next-page" ""}}]
    "urls" ["/w?page=0" "/w?page=1" "/w?page=2"] "paging" {"nextPage" nil "hasMore" false}}
   {"name" "a cursor under the name the model records" "query" ["marker"]
    "page" {"cursor" "body.next_marker" "param" {"cursor" "marker"}}
    "answers" [{"res" {"next_marker" "m2"}} {"res" {"next_marker" ""}}]
    "urls" ["/w" "/w?marker=m2"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "a page number and a size under the names the model records" "options" {"limit" 2}
    "query" ["pageNumber" "perPage"] "page" {"param" {"page" "pageNumber" "limit" "perPage"} "start" 0}
    "answers" [{"res" {"totalPages" 2}} {"res" {"totalPages" 2}}]
    "urls" ["/w?pageNumber=0&perPage=2" "/w?pageNumber=1&perPage=2"]
    "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "a name an option sets over the one the model records" "query" ["after" "marker"]
    "options" {"cursorParam" "after"} "page" {"cursor" "body.next_marker" "param" {"cursor" "marker"}}
    "answers" [{"res" {"next_marker" "m2"}} {"res" {"next_marker" nil}}]
    "urls" ["/w" "/w?after=m2"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "a first page an option sets over the one the model records" "query" ["page"]
    "options" {"startPage" 1} "page" {"start" 0} "answers" [{"res" {"totalPages" 1}}]
    "urls" ["/w?page=1"] "paging" {"nextPage" nil "hasMore" false "unreachable" nil}}
   {"name" "a place whose name holds a dot" "page" {"next" "body.@odata.nextLink"}
    "answers" [{"res" {"@odata.nextLink" "http://api.test/w?skip=2"}} {"res" {}}]
    "urls" ["/w" "/w?skip=2"] "paging" {"next" nil "hasMore" false}}
   {"name" "a place inside another whose name holds a dot" "page" {"cursor" "body.meta.next.id"}
    "query" ["cursor"] "answers" [{"res" {"meta" {"next.id" "c2"}}} {"res" {"meta" {}}}]
    "urls" ["/w" "/w?cursor=c2"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "a first page an option sets on a route that declares no page" "options" {"startPage" 1}
    "answers" [{"res" {"next_page" 2}} {"res" {}}]
    "urls" ["/w?page=1" "/w?page=2"] "paging" {"nextPage" nil "hasMore" false}}
   {"name" "a first page an option sets on a route that takes a cursor" "options" {"startPage" 1}
    "query" ["cursor"] "answers" [{"res" {}}] "urls" ["/w"] "paging" {"cursor" nil "hasMore" false}}
   {"name" "GraphQL cursors" "vars" ["after"] "body" {"query" "q"}
    "answers" [{"res" {"data" {"w" {"pageInfo" {"endCursor" "c2" "hasNextPage" true}}}}}
      {"res" {"data" {"w" {"pageInfo" {"endCursor" "c3" "hasNextPage" false}}}}}]
    "urls" ["/w" "/w"] "paging" {"cursor" "c3" "hasMore" false "unreachable" nil}
    "bodies" [{"query" "q" "variables" {}} {"query" "q" "variables" {"after" "c2"}}]}
   {"name" "a null GraphQL cursor" "vars" ["after"] "body" {"query" "q"}
    "answers" [{"res" {"data" {"w" {"pageInfo" {"endCursor" nil}}}}}]
    "urls" ["/w"] "paging" {"cursor" nil "hasMore" false "unreachable" nil}}
   {"name" "a GraphQL cursor without its variable" "vars" [] "body" {"query" "q"}
    "answers" [{"res" {"data" {"w" {"pageInfo" {"endCursor" "c2" "hasNextPage" true}}}}}]
    "urls" ["/w"] "paging" {"cursor" "c2" "hasMore" false "unreachable" true}}])

(defn- graphql-point [names]
  (node {"kind" "graphql" "method" "POST"
         "graphql" {"vars" (mapv (fn [n] {"name" n}) names)
                    "page" {"connpath" "data.w" "cursor" "pageInfo.endCursor" "more" "pageInfo.hasNextPage"}}}))

;; A point as the generated config writes it.
(defn- http-point [c]
  (let [quoted #(if (string? %) (str "`" % "`") %)
        page (into {} (map (fn [[part held]] [part (quoted held)]) (get c "page")))
        point {"kind" "http" "method" "GET"
               "args" {"query" (mapv (fn [n] {"name" n "orig" n "kind" "query"}) (get c "query"))}
               "transform" (cond-> {"res" "`body.items`"} (seq page) (assoc "page" page))}
        fields (get c "fields")]
    (node (if fields (assoc point "method" "POST" "fields" fields) point))))

(defn- paging-point [c]
  (if-let [names (get c "vars")] (graphql-point names) (http-point c)))

;; A route that declares the number of a page.
(defn- numbered [] (http-point {"query" ["page"]}))

;; The documented hasMore loop, one request per page.
(defn- paging-walk [reply & opts]
  (let [[server calls] (recording-server (fn [n _fd] [(reply n) nil]))
        h (make-harness [(apply fspec "paging" opts)] :server server)
        paging (vs/jm)
        ctrl (vs/jm "paging" paging)
        ask #(h-op h :opname "list" :path "/w" :point (numbered) :ctrl ctrl)]
    (ask)
    (while (and (= true (mget paging "hasMore")) (< (count @calls) 4)) (ask))
    [(mapv #(str (vs/getprop % "url")) @calls) paging]))

;; What a feature that lists its records on the client keeps of them: the
;; records made, those kept, and its options. The default keeps a thousand.
(def ^:private max-cases [[3 2 ["max" 2]] [3 0 ["max" 0]] [1001 1000 []]])

;; What the oldest record the feature still has says under a key.
(defn- oldest [records k] (mget (first records) k))

(defn- shown [data] (vs/jsonify data (vs/jm "indent" 0)))

;; Changes an answer where a later one would show it: at its top and below it.
(defn- change! [data]
  (.put ^java.util.Map (nth (mget data "list") 1) "deep" "changed")
  (.put ^java.util.Map data "id" "changed"))

(defn- quoted [size] (str "\"" (apply str (repeat (- size 2) "x")) "\""))

(defn- rstatus [res] (core/oget (get res "result") :status))
(defn- rcode [res] (:code (get res "error")))

;; The proxy a call to http://api.test is given under these proxy options.
(defn- routed-through [& options]
  (let [[server calls] (recording-server nil)]
    (h-op (make-harness [(apply fspec "proxy" options)] :server server))
    (mget (vs/getprop (nth @calls 0) "fetchdef") "proxy")))

(defn proxy-env-probe []
  (mapv #(routed-through "fromEnv" true "url" "" "noProxy" %) [(vs/jt) (vs/jt "other.test")]))

;; A JVM cannot set its own environment, so the probe runs in a child JVM.
(defn- proxy-env-child []
  (let [pb (ProcessBuilder. ^java.util.List
            [(.orElse (.command (.info (java.lang.ProcessHandle/current))) "java")
             (str "-Xmx" (quot (.maxMemory (Runtime/getRuntime)) 1048576) "m")
             "-XX:+UseSerialGC" "-XX:TieredStopAtLevel=1"
             "-cp" (System/getProperty "java.class.path") "clojure.main" "-e"
             "(require 'sdk.test.feature) (pr (sdk.test.feature/proxy-env-probe)) (flush) (System/exit 0)"])
        _ (.putAll (.environment pb) {"HTTPS_PROXY" "http://env-proxy:8080" "NO_PROXY" "api.test"})
        _ (.redirectError pb java.lang.ProcessBuilder$Redirect/INHERIT)
        proc (.start pb)
        text (slurp (.getInputStream proc))]
    (t/is-eq (.waitFor proc) 0 text)
    text))

(defn- cancelling []
  (let [finish (+ (System/currentTimeMillis) 50)]
    (vs/jm "signal" (fn [] (>= (System/currentTimeMillis) finish)))))

(defn- aborted-soon [res started]
  (t/is-eq (get res "ok") false "not ok")
  (t/is-eq (rcode res) "request_aborted" "request_aborted")
  (t/is-true (< (- (System/currentTimeMillis) started) 5000) "ended at the cancel"))

;; An answer whose reader counts the times it is let go.
(defn- held [status released]
  (doto ^java.util.Map (make-response status (vs/jm "ok" true) nil)
    (.put "stream" (proxy [java.io.ByteArrayInputStream] [(.getBytes "held" "UTF-8")]
                     (close [] (swap! released inc))))))

;; Waits up to a second for an answer let go on another thread, then a little
;; longer, so a second let-go would be seen too.
(defn- settle [done?]
  (loop [n 0] (when (and (not (done?)) (< n 100)) (Thread/sleep 10) (recur (inc n))))
  (Thread/sleep 50))

;; ---------------------------------------------------------------------------
;; The suite.
;; ---------------------------------------------------------------------------


;; ---- file transfers: retry, metrics, audit, validate, the byte store ----------

;; A body read once: each call to the result makes a new one, counted.
(defn- counted-stream [opened]
  (fn [] (swap! opened inc) (java.io.ByteArrayInputStream. (.getBytes "stream" "UTF-8"))))

(defn- retry-run [method fresh reopen? statuses & [headers]]
  (let [[server calls] (recording-server
                        (fn [n fd]
                          (let [b (vs/getprop fd "body")]
                            (when (instance? java.io.InputStream b) (.readAllBytes ^java.io.InputStream b)))
                          [(make-response (nth statuses (dec n) 200) (vs/jm "n" n) nil) nil]))
        h (make-harness [(fspec "retry" "retries" 3 "minDelay" 0 "maxDelay" 0 "jitter" false)] :server server)
        body (fresh)
        fd (vs/jm "method" method "headers" (or headers (vs/jm)) "body" body)]
    (when (instance? java.io.InputStream body) (.put ^java.util.Map fd "duplex" "half"))
    (when reopen? (.put ^java.util.Map fd "reopen" fresh))
    [((core/uget (:rootctx h) :fetcher) (:rootctx h) "http://api.test/x" fd) (count @calls)]))

(def ^:dynamic *reqdata* ["title" "t"])

;; The validate feature's PreSpec, given what the lift left: a spec where
;; `audio` is a string, as the model types a binary field.
(defn- validate-lifted [sources & kvs]
  (let [seen (atom 0)
        h (make-harness [(apply fspec "validate" "onInvalid"
                                (fn [rec] (when (str/includes? (pr-str rec) "SECRETAUDIO") (swap! seen inc)))
                                kvs)])
        f (h-feature h "validate")
        tick (char 96)]
    (swap! f assoc :spec (vs/jm "episode" (vs/jm "op" (vs/jm "create" (vs/jm (str tick "$OPEN" tick) true
                                                                          "title" (str tick "$STRING" tick)
                                                                          "audio" (str tick "$STRING" tick))))))
    (let [ctx (core/make-context (vs/jm "opname" "create" "entity" (fake-entity "episode") "ctrl" (vs/jm)
                                        "reqdata" (apply vs/jm *reqdata*) "reqmatch" (vs/jm)) (:rootctx h))]
      (core/oset! ctx :sources sources)
      ((get @f "PreSpec") ctx)
      [(core/out-get ctx "spec") @seen])))

(declare concat-bytes)

(defn- store-harness []
  (let [h (make-harness [(fspec "test"
                                "entity" (vs/jm "doc" (vs/jm "d1" (vs/jm "title" "t")))
                                "binary" (vs/jm "doc" (vs/jm "d1" (vs/jm "file" (vs/jm "data" "0123456789" "type" "text/plain")))))])]
    [h (h-feature h "test")]))

;; One request to the mock transport, as an operation on a slot point sends it.
(defn- slot-call [h way headers & {:keys [body id slot explain parts]
                                   :or {id "d1" slot "file" parts (vs/jt "doc" "{id}" "file")}}]
  (let [[opname side] (if (= "read" way) ["load" "response"] ["update" "body"])
        point (vs/jm "parts" parts "select" (vs/jm "$action" slot)
                     side (vs/jm "kind" "raw" "binary" true))
        ctx (core/make-context (vs/jm "opname" opname "entity" (fake-entity "doc")
                                      "reqmatch" (vs/jm "id" id) "reqdata" (vs/jm "id" id)
                                      "ctrl" (if explain (vs/jm "explain" explain) (vs/jm))) (:rootctx h))
        hs (vs/jm)]
    (core/oset! ctx :op (atom {:name opname :entity "doc" :alias nil}))
    (core/oset! ctx :point point)
    (doseq [[k v] headers] (.put ^java.util.Map hs k v))
    (let [[res _] ((core/uget ctx :fetcher) ctx "http://api.test/doc/d1/file"
                   (vs/jm "method" (if (= "read" way) "GET" "PUT") "headers" hs "body" body))
          chunks (vs/getprop res "stream")]
      [(vs/getprop res "status") (vs/getprop res "headers")
       (when chunks (String. ^bytes (apply concat-bytes chunks) "ISO-8859-1"))])))

(defn- concat-bytes [& chunks]
  (let [out (java.io.ByteArrayOutputStream.)] (doseq [^bytes c chunks] (.write out c)) (.toByteArray out)))

(defn- etag-of [^String data]
  (let [sum (.digest (java.security.MessageDigest/getInstance "SHA-256") (.getBytes data "ISO-8859-1"))]
    (str "\"" (apply str (map #(format "%02x" (bit-and % 0xff)) (take 16 sum))) "\"")))

(defn- sha256-b64 [^String data]
  (.encodeToString (java.util.Base64/getEncoder)
                   (.digest (java.security.MessageDigest/getInstance "SHA-256") (.getBytes data "ISO-8859-1"))))

(defn- origin-ctx [h point]
  (doto (core/make-context (vs/jm "opname" "load") (:rootctx h)) (core/oset! :point point)))

;; As a transport that followed a redirect reports the answer: with the URL it
;; came from.
(defn- landed [url cost]
  (doto (make-response 200 (vs/jm "ok" true) (vs/jm "x-cost" (str cost)))
    (cond-> url (vs/setprop "url" url))))

(def ^:private FILES {"servers" [{"url" "https://files.api.test/v1"}]})

(defn- origin-checks [check]
  (check "paging-a-link-to-a-server-the-operation-declares-is-followed-there" "paging"
         (fn []
           (let [link "https://files.api.test/v1/widget?after=b3"
                 linked (fn [n _] [(make-response 200 (vs/jt n) (when (= 1 n) (vs/jm "link" (str "<" link ">; rel=\"next\"")))) nil])
                 [server calls] (recording-server linked)
                 h (make-harness [(fspec "paging")] :server server)
                 paging (vs/jm)
                 step #(h-op % :opname "list" :path "/widget" :ctrl (vs/jm "paging" %2) :point %3)]
             (step h paging (node FILES))
             (t/is-nil (mget paging "foreign") "a declared server's link was not followed")
             (t/is-eq (mget paging "hasMore") true "more")
             (step h paging (node FILES))
             (t/is-eq (mapv #(vs/getprop % "url") @calls) ["http://api.test/widget" link] "each request")
             (t/is-eq (mget paging "hasMore") false "the end")
             (let [[server _] (recording-server linked)
                   alone (vs/jm)]
               (step (make-harness [(fspec "paging")] :server server) alone nil)
               (t/is-eq (mget alone "foreign") link "no server declared")
               (t/is-eq (mget alone "hasMore") false "no server declared: more")))))

  (check "paging-a-path-in-a-link-from-a-declared-server-it-followed-stays-on-that-server" "paging"
         (fn []
           (let [links ["https://files.api.test/v1/widget?after=b3" "/v1/widget?after=c4"]
                 [server calls] (recording-server
                                 (fn [n _] [(make-response 200 (vs/jt n) (when-let [l (get links (dec n))]
                                                                           (vs/jm "link" (str "<" l ">; rel=\"next\"")))) nil]))
                 h (make-harness [(fspec "paging")] :server server)
                 paging (vs/jm)
                 step #(h-op h :opname "list" :path "/widget" :ctrl (vs/jm "paging" paging) :point (node FILES))]
             (step) (step)
             (t/is-eq (mget paging "next") "https://files.api.test/v1/widget?after=c4" "the second link")
             (step)
             (t/is-eq (mapv #(vs/getprop % "url") @calls)
                      ["http://api.test/widget" "https://files.api.test/v1/widget?after=b3"
                       "https://files.api.test/v1/widget?after=c4"] "each request")
             (t/is-eq (mget paging "hasMore") false "the end"))))

  (check "origin-cost-ratelimit-and-cache-leave-a-bare-request-out-of-what-they-count" "cost"
         (fn []
           (when (and (present? "ratelimit") (present? "cache"))
             (let [sent (atom [])
                   c (make-clock)
                   h (make-harness [(fspec "cost" "header" "x-cost")
                                    (fspec "ratelimit" "rate" 1 "burst" 3 "now" (clock-now c) "sleep" (clock-sleeper c))
                                    (fspec "cache" "ttl" 10000)]
                                   :server (fn [_ url fetchdef]
                                             (swap! sent conj (str (if (core/bare? fetchdef) "bare " "api ") url))
                                             [(landed nil 5) nil]))
                   file "http://files.elsewhere.test/file"
                   throttled #(or (mget (h-track h "_ratelimit") "throttled") 0)
                   tally #(or (mget (h-track h "_cache") %) 0)
                   cost #(h-track h "_cost")]
               (dotimes [_ 4]
                 (let [[res err] (core/bare-request (origin-ctx h nil) file (vs/jm "method" "GET"))]
                   (t/is-nil err "error")
                   (t/is-eq (vs/getprop res "status") 200 "status")))
               (t/is-eq @sent (vec (repeat 4 (str "bare " file))) "bare requests")
               (t/is-eq (mget (mget (cost) "total") "attempts") 0 "attempts")
               (t/is-nil (mget (cost) "last") "last")
               (t/is-eq [(throttled) (tally "hit") (tally "miss")] [0 0 0] "throttled, hits and misses")
               (dotimes [_ 4]
                 ((core/oget (:utility h) :fetcher) (origin-ctx h nil) "http://api.test/ok" (vs/jm "method" "GET" "headers" (vs/jm))))
               (t/is-eq (subvec @sent 4) ["api http://api.test/ok"] "the API's requests")
               (t/is-eq (mget (mget (cost) "total") "attempts") 1 "attempts")
               (t/is-eq (mget (mget (cost) "last") "source") "header" "source")
               (t/is-eq [(tally "hit") (tally "miss")] [3 1] "hits and misses")))))

  (check "origin-ratelimit-paces-the-api's-requests-alone" "ratelimit"
         (fn []
           (let [c (make-clock)
                 h (make-harness [(fspec "ratelimit" "rate" 1 "burst" 3 "now" (clock-now c) "sleep" (clock-sleeper c))]
                                 :server (fn [_ _ _] [(landed nil 0) nil]))
                 throttled #(or (mget (h-track h "_ratelimit") "throttled") 0)]
             (dotimes [_ 4]
               (core/bare-request (origin-ctx h nil) "http://files.elsewhere.test/file" (vs/jm "method" "GET")))
             (t/is-eq (throttled) 0 "bare requests")
             (dotimes [_ 4]
               ((core/oget (:utility h) :fetcher) (origin-ctx h nil) "http://api.test/ok" (vs/jm "method" "GET" "headers" (vs/jm))))
             (t/is-eq (throttled) 1 "the API's"))))

  (check "origin-every-feature-that-wraps-the-transport-passes-a-bare-request-on-untouched" nil
         (fn []
           (doseq [spec [(fspec "cache") (fspec "cost" "header" "x-cost") (fspec "netsim")
                         (fspec "proxy" "url" "http://proxy.example.test:3128") (fspec "ratelimit" "rate" 100)
                         (fspec "retry") (fspec "timeout" "ms" 5000)]
                   :let [name (get spec "name")]
                   :when (present? name)]
             (let [sent (atom [])
                   h (make-harness [spec] :server (fn [_ _ fetchdef] (swap! sent conj fetchdef)
                                                    [(make-response 403 (vs/jm) nil) nil]))
                   [res err] (core/bare-request (origin-ctx h nil) "http://files.elsewhere.test/denied"
                                                (vs/jm "method" "GET" "headers" (vs/jm "content-type" "application/octet-stream"
                                                                                       "range" "bytes=0-9")))]
               (t/is-nil err name)
               (t/is-eq (vs/getprop res "status") 403 name)
               (t/is-eq (count @sent) 1 (str name ": requests"))
               (t/is-eq (into {} (vs/getprop (first @sent) "headers"))
                        {"content-type" "application/octet-stream" "range" "bytes=0-9"} name)
               (t/is-true (core/bare? (first @sent)) name)))))

  (check "origin-cost-reads-a-price-only-from-an-answer-on-the-api's-origins" "cost"
         (fn []
           (doseq [[url point source] [["http://api.test/landed" FILES "header"]
                                       ["https://files.api.test/landed" FILES "header"]
                                       ["https://elsewhere.test/landed" FILES "unit"]
                                       ["https://files.api.test/landed" {} "unit"]]]
             (let [h (make-harness [(fspec "cost" "header" "x-cost" "unit" 1)] :server (fn [_ _ _] [(landed url 5) nil]))]
               ((core/oget (:utility h) :fetcher) (origin-ctx h (node point)) "http://api.test/up"
                (vs/jm "method" "GET" "headers" (vs/jm)))
               (t/is-eq (mget (mget (h-track h "_cost") "last") "source") source (str url " " point))))))

  (check "origin-cost-reads-a-price-from-an-answer-that-names-no-origin" "cost"
         (fn []
           (doseq [base ["" "http://api.test"]]
             (let [h (make-harness [(fspec "cost" "header" "x-cost" "unit" 1)] :base base
                                   :server (fn [_ _ _] [(landed nil 5) nil]))]
               ((core/oget (:utility h) :fetcher) (origin-ctx h nil) "/widget/w1" (vs/jm "method" "GET" "headers" (vs/jm)))
               (t/is-eq (mget (mget (h-track h "_cost") "last") "source") "header" (str "base " base))))))

  (check "origin-behind-the-cache-cost-still-reads-no-price-from-an-answer-another-origin-gave" "cost"
         (fn []
           (when (present? "cache")
             (let [h (make-harness [(fspec "cache" "ttl" 10000) (fspec "cost" "header" "x-cost" "unit" 1)]
                                   :server (fn [_ _ _] [(landed "https://elsewhere.test/landed" 5) nil]))]
               (doseq [round ["stored" "replayed"]]
                 (let [[res _] ((core/oget (:utility h) :fetcher) (origin-ctx h nil) "http://api.test/up-other"
                                (vs/jm "method" "GET" "headers" (vs/jm)))]
                   (t/is-eq (vs/getprop res "status") 200 round)
                   (t/is-eq (vs/getprop res "url") "https://elsewhere.test/landed" round)
                   (t/is-eq (mget (mget (h-track h "_cost") "last") "source") "unit" round)))
               (t/is-eq (mget (h-track h "_cache") "hit") 1 "hits"))))))

(defn- file-transfer-checks [check]
  (check "retry-sends-a-stream-again-only-from-its-reopen" "retry"
         (fn []
           (let [opened (atom 0)
                 [[res err] n] (retry-run "PUT" (counted-stream opened) true [503 503 200])]
             (t/is-nil err "no error")
             (t/is-eq (vs/getprop res "status") 200 "200")
             (t/is-eq n 3 "three calls")
             (t/is-eq @opened 3 "each a different stream"))
           (let [[[res err] n] (retry-run "PUT" (counted-stream (atom 0)) false [503])]
             (t/is-nil res "no response")
             (t/is-eq n 1 "one call")
             (t/is-eq (:code err) "binary_source_spent" "spent")
             (t/is-true (and (str/includes? (:msg err) "status 503") (str/includes? (:msg err) "cannot be sent again")) (:msg err))
             (t/is-eq (vs/getprop (:cause (meta err)) "status") 503 "cause")
             (t/is-false (str/includes? (pr-str err) "cause") "the cause is out of the printed error"))
           (let [[[res _] n] (retry-run "POST" (counted-stream (atom 0)) true [503])]
             (t/is-eq [n (vs/getprop res "status")] [1 503] "POST is not repeated"))
           (let [[[res _] n] (retry-run "POST" (counted-stream (atom 0)) true [503 200] (vs/jm "Idempotency-Key" "k1"))]
             (t/is-eq [n (vs/getprop res "status")] [2 200] "a keyed POST is"))
           (let [[[res _] n] (retry-run "POST" (fn [] (.getBytes "bytes" "UTF-8")) false [503 503 200])]
             (t/is-eq [n (vs/getprop res "status")] [3 200] "bytes keep today's retry"))))

  (check "retry-never-asks-again-for-a-download-that-fails-inside-its-body" "retry"
         (fn []
           (let [[server calls] (recording-server
                                 (fn [_n _fd]
                                   (let [res (make-response 200 nil nil)]
                                     (.put ^java.util.Map res "stream"
                                           (proxy [java.io.InputStream] []
                                             (read ([] (throw (java.io.IOException. "half")))
                                               ([b] (throw (java.io.IOException. "half")))
                                               ([b o l] (throw (java.io.IOException. "half"))))))
                                     [res nil])))
                 h (make-harness [(fspec "retry" "minDelay" 0 "jitter" false)] :server server)
                 [res err] ((core/uget (:rootctx h) :fetcher) (:rootctx h) "http://api.test/x"
                            (vs/jm "method" "GET" "headers" (vs/jm) "transfer" (vs/jm "direction" "read")))]
             (t/is-nil err "no error")
             (t/is-eq (count @calls) 1 "one call")
             (t/is-true (try (.read ^java.io.InputStream (vs/getprop res "stream")) false (catch java.io.IOException _ true))
                        "reading the body fails"))))

  (check "timeout-leaves-a-file-transfer-to-its-limits" "timeout"
         (fn []
           (let [server (fn [_ _ _] (Thread/sleep 120) [(make-response 200 (vs/jm "ok" true) nil) nil])
                 h (make-harness [(fspec "timeout" "ms" 50)] :server server)
                 fetch (core/uget (:rootctx h) :fetcher)
                 [res _] (fetch (:rootctx h) "http://api.test/x"
                                (vs/jm "method" "GET" "headers" (vs/jm) "transfer" (vs/jm "slot" "file" "direction" "read")))
                 [_ err] (fetch (:rootctx h) "http://api.test/x" (vs/jm "method" "GET" "headers" (vs/jm)))]
             (t/is-eq (vs/getprop res "status") 200 "the transfer is not held to the deadline")
             (t/is-eq (:code err) "timeout" "the record request is")
             (t/is-nil (:timeout err) "with the feature's own error"))))

  (check "metrics-and-audit-count-the-bytes-a-transfer-moved" "metrics"
         (fn []
           (when (present? "audit")
             (let [h (make-harness [(fspec "metrics") (fspec "audit")])
                   audio (fn [] (vs/jm "$action" "audio"))
                   tr (fn [& kv] (vs/jm "transfer" (apply vs/jm kv)))]
               (h-op h :entity "episode" :reqmatch (audio) :ctrl (tr "slot" "audio" "direction" "read" "count" 5))
               (h-op h :entity "episode" :reqmatch (audio) :ctrl (tr "slot" "audio" "direction" "read" "bytes" (.getBytes "XYZ" "UTF-8")))
               (h-op h :entity "episode" :opname "update" :reqdata (audio) :body "WXYZ"
                     :ctrl (tr "slot" "audio" "direction" "write"))
               (h-op h :entity "episode" :opname "list")
               (let [m (h-track h "_metrics")
                     ops (mget m "ops")]
                 (t/is-deep (vs/getpath m "total.bytes") (vs/jm "read" 8 "written" 4) "total")
                 (t/is-deep (vs/getprop (mget ops "episode.load:audio") "bytes") (vs/jm "read" 8 "written" 0) "load:audio")
                 (t/is-nil (vs/getprop (mget ops "episode.list") "bytes") "list keeps its shape")
                 (let [recs (vec (mget (h-track h "_audit") "records"))]
                   (t/is-eq (mapv (fn [r] [(mget r "op") (mget r "slot") (mget r "bytes")]) recs)
                            [["load" "audio" 5] ["load" "audio" 3] ["update" "audio" 4] ["list" nil nil]] "audit")
                   (t/is-false (.containsKey ^java.util.Map (last recs) "slot") "a plain record has no slot")
                   (t/is-false (str/includes? (str (vs/jsonify m) (vs/jsonify (mget (h-track h "_audit") "records"))) "XYZ")
                               "nothing holds the bytes")))))))

  (check "validate-checks-a-lifted-binary-field-as-file-content" "validate"
         (fn []
           (let [src (sdk.binary/bytes (.getBytes "SECRETAUDIO" "UTF-8"))]
             (t/is-eq (validate-lifted {"audio" src}) [nil 0] "a source")
             (t/is-eq (validate-lifted {"audio" src} "strict" true) [nil 0] "strict")
             (t/is-eq (validate-lifted {"audio" [src (.getBytes "SECRETAUDIO" "UTF-8") "text"]}) [nil 0] "a list")
             (let [[err leaked] (validate-lifted {"audio" 7})]
               (t/is-eq (:code err) "validate_failed" "code")
               (t/is-true (str/includes? (:msg err) "audio to be file content") (:msg err))
               (t/is-eq leaked 0 "onInvalid never receives the content"))
             (let [[err _] (validate-lifted {})]
               (t/is-eq (:code err) "validate_failed" "required")
               (t/is-true (str/includes? (:msg err) "audio") (:msg err))))))

  (check "validate-holds-an-action-to-what-its-own-route-takes" "validate"
         (fn []
           (let [h (make-harness [(fspec "validate")])
                 f (h-feature h "validate")]
             (swap! f assoc :spec
                    (vs/jm "episode"
                           (vs/jm "op" (vs/jm "create" (vs/jm "`$OPEN`" true "title" "`$STRING`"))
                                  "action" (vs/jm "create" (vs/jm "publish" (vs/jm "title" "`$ANY`"
                                                                                   "shelf" "`$STRING`"))))))
             (doseq [[action given lacks] [["publish" "shelf" nil] ["publish" "title" "shelf"]
                                           [nil "shelf" "title"] ["copy" "title" nil]]]
               (let [ctx (core/make-context (vs/jm "opname" "create" "entity" (fake-entity "episode")
                                                   "ctrl" (vs/jm) "reqdata" (vs/jm given "a")) (:rootctx h))]
                 (core/oset! ctx :point (if action (vs/jm "select" (vs/jm "$action" action)) (vs/jm)))
                 ((get @f "PreSpec") ctx)
                 (let [err (core/out-get ctx "spec")]
                   (t/is-eq (nil? err) (nil? lacks) (str action " given " given))
                   (when lacks (t/is-true (str/includes? (str (:msg err)) (str "field " lacks)) "names it"))))))))

  (check "validate-tells-its-callback-of-a-wrong-file-once-and-masked" "validate"
         (fn []
           (doseq [mode ["throw" "report"]
                   [title n] [["t" 1] [5 2]]]
             (let [told (atom [])
                   [err _] (binding [*reqdata* ["title" title "password" "hunter22"]]
                             (validate-lifted {"audio" 7} "mode" mode
                                              "onInvalid" (fn [rec] (swap! told conj rec))))
                   rec (first @told)]
               (t/is-eq (nil? err) (= "report" mode) mode)
               (t/is-eq (count @told) 1 mode)
               (t/is-eq (count (mget rec "errs")) n mode)
               (t/is-true (str/includes? (str (first (mget rec "errs"))) "audio to be file content") mode)
               (t/is-eq (mget (mget rec "data") "password") "[redacted]" mode)))))

  (check "the-lift-refuses-a-source-in-a-field-not-declared-binary" nil
         (fn []
           (let [ctx (core/make-context (vs/jm "opname" "create" "ctrl" (vs/jm)
                                               "reqdata" (vs/jm "title" (sdk.binary/bytes (.getBytes "x" "UTF-8")) "audio" "a")
                                               "reqmatch" (vs/jm)) nil)]
             (core/oset! ctx :point (vs/jm "body" (vs/jm "kind" "multipart" "fields"
                                                         (vs/jt (vs/jm "name" "audio" "binary" true) (vs/jm "name" "title")))))
             (let [[code msg] (sdk.binary/lift-sources! ctx)]
               (t/is-eq code "binary_source_refused" "code")
               (t/is-true (str/includes? msg "title") msg)))))

  (check "test-mock-keeps-a-slot's-bytes-apart-and-answers-ranges-and-conditions" "test"
         (fn []
           (let [[h f] (store-harness)
                 etag (etag-of "0123456789")
                 get-slot (fn [hs] (slot-call h "read" hs))
                 put-slot (fn [hs body] (slot-call h "write" hs :body body))]
             (let [[status hs body] (get-slot {})]
               (t/is-eq [status body] [200 "0123456789"] "GET")
               (t/is-eq (vs/getprop hs "content-length") "10" "length")
               (t/is-eq (vs/getprop hs "accept-ranges") "bytes" "ranges")
               (t/is-eq [(vs/getprop hs "etag") (count etag)] [etag 34] "etag")
               (t/is-eq (vs/getprop hs "repr-digest") (str "sha-256=:" (sha256-b64 "0123456789") ":") "digest"))
             (doseq [[r body cr] [["bytes=2-4" "234" "bytes 2-4/10"] ["bytes=7-" "789" "bytes 7-9/10"]
                                  ["bytes=-3" "789" "bytes 7-9/10"] ["bytes=8-20" "89" "bytes 8-9/10"]
                                  ["bytes=-20" "0123456789" "bytes 0-9/10"]]]
               (let [[status hs got] (get-slot {"range" r})]
                 (t/is-eq [status got (vs/getprop hs "content-range") (vs/getprop hs "content-length")]
                          [206 body cr (str (count body))] r)))
             (doseq [r ["bytes=10-" "bytes=-0"]]
               (let [[status hs got] (get-slot {"range" r})]
                 (t/is-eq [status got (vs/getprop hs "content-range")] [416 nil "bytes */10"] r)))
             (doseq [r ["bytes=4-2" "bytes=0-1,4-5"]]
               (let [[status _ got] (get-slot {"range" r})] (t/is-eq [status got] [200 "0123456789"] r)))
             (doseq [inm [etag (str "\"other\", W/" etag)]]
               (let [[status hs got] (get-slot {"if-none-match" inm})]
                 (t/is-eq [status (vec (vs/keysof hs)) got] [304 ["etag"] nil] inm)))
             (t/is-eq (first (get-slot {"if-none-match" "\"other\""})) 200 "inm other")
             (t/is-eq (first (get-slot {"if-match" "\"other\""})) 412 "im other")
             (t/is-eq (first (get-slot {"if-match" etag})) 200 "im etag")
             (t/is-eq (first (get-slot {"if-match" (str "W/" etag)})) 412 "strong comparison")
             (t/is-eq (nth (get-slot {"range" "bytes=0-0" "if-range" "\"other\""}) 2) "0123456789" "if-range other")
             (t/is-eq (first (get-slot {"range" "bytes=0-0" "if-range" etag})) 206 "if-range etag")
             (t/is-eq (first (put-slot {"if-match" "\"other\""} "x")) 412 "PUT im")
             (t/is-eq (first (put-slot {"if-none-match" "*"} "x")) 412 "PUT inm *")
             (t/is-eq (first (put-slot {"repr-digest" "sha-256=:AAAA:"} "x")) 400 "PUT digest")
             (let [png (byte-array [0 -1 1])
                   [status hs _] (put-slot {"content-type" "image/png" "if-match" etag} png)]
               (t/is-eq status 200 "PUT")
               (t/is-eq (vs/getprop hs "etag") (etag-of (String. png "ISO-8859-1")) "new etag")
               (let [[status hs got] (get-slot {})]
                 (t/is-eq [status got (vs/getprop hs "content-type")] [200 (String. png "ISO-8859-1") "image/png"] "read back")))
             (t/is-eq (first (put-slot {"repr-digest" (str "sha-256=:" (sha256-b64 "abc") ":")}
                                       (java.io.ByteArrayInputStream. (.getBytes "abc" "UTF-8")))) 200 "PUT a stream")
             (t/is-eq (nth (get-slot {}) 2) "abc" "the stream read back")
             (let [[status _ got] (slot-call h "read" {} :slot "never")] (t/is-eq [status got] [404 nil] "never written"))
             (t/is-eq (first (slot-call h "read" {"if-match" "*"} :slot "never")) 404 "never written, if-match *")
             (t/is-eq (first (slot-call h "write" {} :id "d2" :body "x")) 404 "missing record")
             (let [explain (vs/jm)]
               (slot-call h "read" {} :explain explain)
               (t/is-eq (sort (vs/keysof (vs/getpath explain "test.slot"))) ["etag" "size" "type"] "explain")
               (t/is-eq (sort (vs/keysof (vs/getpath ((get @f "slots")) "doc.d1.file"))) ["etag" "size" "type"] "slots")
               (t/is-false (str/includes? (str (vs/jsonify ((get @f "slots"))) (vs/jsonify explain)) "abc") "no content"))
             ;; A route with no parameter keeps the explain record it finds,
             ;; whose map the caller may be reading.
             (let [earlier (vs/jm "query" "q") explain (vs/jm "test" earlier)]
               (slot-call h "read" {} :explain explain :parts (vs/jt "doc" "file"))
               (t/is-eq [(vec (vs/keysof earlier)) (vec (sort (vs/keysof (vs/getprop explain "test"))))]
                        [["query"] ["query" "slot"]] "the earlier record")))))
  nil)

(defn run [rec]
  (letfn [(check [name skip-feat thunk]
            (t/run-check rec name
                         (fn [] (if (and skip-feat (not (present? skip-feat)))
                                  true (thunk)))))]

    (check "feature-test-present" nil (fn [] (t/is-true (feature-present? "test") "test feature present")))

    ;; ---- netsim ----
    (check "netsim-keeps-the-last-max-records" "netsim"
           (fn [] (doseq [[records kept options] max-cases]
                    (let [h (make-harness [(apply fspec "netsim" "errorTimes" 1 "failTimes" 2 options)])]
                      (dotimes [_ records] (h-op h))
                      (let [track (h-track h "_netsim") applied (mget track "applied")]
                        (t/is-eq [(mget track "calls") (count applied)] [records kept] "calls and records")
                        (t/is-eq (oldest applied "failStatus") (when (pos? kept) 503) "the oldest record"))))))
    (check "netsim-fixed-latency-then-delegate" "netsim"
           (fn [] (let [c (make-clock)
                        h (make-harness [(fspec "netsim" "latency" 250 "sleep" (clock-sleeper c))])
                        res (h-op h :ctrl (vs/jm "explain" (vs/jm)))]
                    (t/is-eq (get res "ok") true "ok")
                    (t/is-eq @c 250 "latency")
                    (t/is-eq (mget (h-track h "_netsim") "calls") 1 "calls"))))
    (check "netsim-ranged-latency-in-range" "netsim"
           (fn [] (let [c (make-clock)
                        h (make-harness [(fspec "netsim" "latency" (vs/jm "min" 100 "max" 300) "seed" 7 "sleep" (clock-sleeper c))])]
                    (h-op h) (t/is-true (and (>= @c 100) (< @c 300)) "in range"))))
    (check "netsim-equal-min-max-exact" "netsim"
           (fn [] (let [c (make-clock)
                        h (make-harness [(fspec "netsim" "latency" (vs/jm "min" 50 "max" 50) "sleep" (clock-sleeper c))])]
                    (h-op h) (t/is-eq @c 50 "exact"))))
    (check "netsim-fail-times-retryable-status" "netsim"
           (fn [] (let [h (make-harness [(fspec "netsim" "failTimes" 2 "failStatus" 503)])]
                    (t/is-eq (rstatus (h-op h)) 503 "first")
                    (t/is-eq (rstatus (h-op h)) 503 "second")
                    (t/is-eq (get (h-op h) "ok") true "third"))))
    (check "netsim-fail-every-nth" "netsim"
           (fn [] (let [h (make-harness [(fspec "netsim" "failEvery" 2)])]
                    (t/is-eq (get (h-op h) "ok") true "1")
                    (t/is-eq (get (h-op h) "ok") false "2")
                    (t/is-eq (get (h-op h) "ok") true "3"))))
    (check "netsim-fail-rate-seed-deterministic" "netsim"
           (fn [] (let [h (make-harness [(fspec "netsim" "failRate" 1 "seed" 5)])]
                    (t/is-eq (get (h-op h) "ok") false "fail"))))
    (check "netsim-error-times-conn-error" "netsim"
           (fn [] (let [h (make-harness [(fspec "netsim" "errorTimes" 1)])]
                    (t/is-eq (rcode (h-op h)) "netsim_conn" "conn"))))
    (check "netsim-offline" "netsim"
           (fn [] (let [h (make-harness [(fspec "netsim" "offline" true)])]
                    (t/is-eq (rcode (h-op h)) "netsim_offline" "offline"))))
    (check "netsim-rate-limit-429-retry-after" "netsim"
           (fn [] (let [h (make-harness [(fspec "netsim" "rateLimitTimes" 1 "retryAfter" 3)])
                        res (h-op h)]
                    (t/is-eq (rstatus res) 429 "429")
                    (t/is-eq (mget (core/oget (get res "result") :headers) "retry-after") "3" "retry-after"))))
    (check "netsim-inactive-does-not-wrap" "netsim"
           (fn [] (let [h (make-harness [(fspec "netsim" "active" false)])]
                    (t/is-eq (get (h-op h) "ok") true "ok")
                    (t/is-nil (h-track h "_netsim") "no track"))))

    ;; ---- retry ----
    (check "retry-keeps-the-last-max-records" "retry"
           (fn [] (doseq [[records kept options] max-cases]
                    (let [c (make-clock)
                          [server _] (recording-server
                                      (fn [n _fd] [(make-response (if (<= n records) 503 200) (vs/jm) nil) nil]))
                          h (make-harness [(apply fspec "retry" "retries" records "minDelay" 1 "factor" 1
                                                  "jitter" false "sleep" (clock-sleeper c) options)] :server server)]
                      (t/is-eq (get (h-op h) "ok") true "ok")
                      (let [track (h-track h "_retry") retries (mget track "retries")]
                        (t/is-eq [(mget track "attempts") (count retries)] [records kept] "attempts and records")
                        (t/is-eq (oldest retries "attempt") (when (pos? kept) 2) "the oldest record"))))))
    (check "retry-retries-then-succeeds" "retry"
           (fn [] (when (present? "netsim")
                    (let [c (make-clock)
                          h (make-harness [(fspec "netsim" "failTimes" 2 "failStatus" 503)
                                           (fspec "retry" "retries" 3 "minDelay" 10 "jitter" false "sleep" (clock-sleeper c))])]
                      (t/is-eq (get (h-op h) "ok") true "ok")
                      (t/is-eq (mget (h-track h "_retry") "attempts") 2 "attempts")))))
    (check "retry-gives-up-after-budget" "retry"
           (fn [] (when (present? "netsim")
                    (let [c (make-clock)
                          h (make-harness [(fspec "netsim" "failTimes" 9 "failStatus" 500)
                                           (fspec "retry" "retries" 2 "minDelay" 1 "jitter" false "sleep" (clock-sleeper c))])]
                      (t/is-eq (rstatus (h-op h)) 500 "500")))))
    (check "retry-no-retry-non-retryable" "retry"
           (fn [] (let [[server calls] (recording-server (fn [_n _fd] [(make-response 404 nil nil) nil]))
                        h (make-harness [(fspec "retry" "retries" 3 "minDelay" 0 "jitter" false)] :server server)]
                    (h-op h) (t/is-eq (count @calls) 1 "one call"))))
    (check "retry-retries-transport-error" "retry"
           (fn [] (let [c (make-clock)
                        [server calls] (recording-server (fn [n _fd] (if (< n 3) [nil (core/make-error-obj "boom" "boom")]
                                                                          [(make-response 200 (vs/jm "ok" true) nil) nil])))
                        h (make-harness [(fspec "retry" "retries" 2 "minDelay" 1 "jitter" false "sleep" (clock-sleeper c))] :server server)
                        res (h-op h)]
                    (t/is-eq (get res "ok") true "ok")
                    (t/is-eq (count @calls) 3 "3 calls"))))
    (check "retry-exhausted-transport-error" "retry"
           (fn [] (let [c (make-clock)
                        [server calls] (recording-server (fn [_n _fd] [nil (core/make-error-obj "boom" "boom")]))
                        h (make-harness [(fspec "retry" "retries" 2 "minDelay" 1 "jitter" false "sleep" (clock-sleeper c))] :server server)
                        res (h-op h)]
                    (t/is-eq (get res "ok") false "not ok")
                    (t/is-eq (count @calls) 3 "3 calls"))))
    (check "retry-does-not-repeat-a-refusal-of-the-sdks-own-but-a-failure" "retry"
           (fn [] (let [once [1 0 0] thrice [3 2 3]]
                    (doseq [[code want] {"fetch_getonly_block" once "fetch_tls" once "hmac_secret" once "request_aborted" once
                                         "timeout" thrice "netsim_conn" thrice "" thrice}]
                      (let [c (make-clock)
                            [server calls] (recording-server (fn [_n _fd] [nil (core/make-error-obj code "no answer")]))
                            h (make-harness [(fspec "retry" "retries" 2 "minDelay" 1 "jitter" false "sleep" (clock-sleeper c))] :server server)
                            res (h-op h)
                            track (h-track h "_retry")]
                        (t/is-eq (get res "ok") false code)
                        (t/is-eq [(count @calls) (count (when track (mget track "retries"))) (long @c)] want code))))))
    (check "retry-refuses-a-fingerprint-that-is-none-once" "retry"
           (fn [] (let [c (make-clock)
                        ctx (core/client-root-ctx
                             (client/make-sdk
                              (t/at-path (vs/jm "base" "https://127.0.0.1:1" "auth" (vs/jm "active" false)
                                                "tls" (vs/jm "fingerprint" "none")
                                                "feature" (vs/jm "retry" (vs/jm "active" true "sleep" (clock-sleeper c)))))))
                        [_ e] ((core/uget ctx :fetcher) ctx "https://127.0.0.1:1/w" (vs/jm "method" "GET" "headers" (vs/jm)))]
                    (t/is-eq [(:code e) (long @c)] ["fetch_tls" 0] "refused once"))))
    (check "retry-honours-retry-after" "retry"
           (fn [] (when (present? "netsim")
                    (let [c (make-clock)
                          h (make-harness [(fspec "netsim" "rateLimitTimes" 1 "retryAfter" 2)
                                           (fspec "retry" "retries" 2 "minDelay" 10 "maxDelay" 60000 "jitter" false "sleep" (clock-sleeper c))])]
                      (t/is-eq (get (h-op h) "ok") true "ok")
                      (t/is-eq @c 2000 "waited 2000")))))
    (check "retry-inactive-does-not-wrap" "retry"
           (fn [] (let [[server calls] (recording-server (fn [_n _fd] [(make-response 503 nil nil) nil]))
                        h (make-harness [(fspec "retry" "active" false)] :server server)]
                    (h-op h) (t/is-eq (count @calls) 1 "one call"))))
    (check "retry-lets-go-once-an-answer-it-tries-again-after" "retry"
           (fn [] (let [released [(atom 0) (atom 0) (atom 0)]
                        [server _] (recording-server (fn [n _fd] [(held ([503 503 200] (dec n)) (released (dec n))) nil]))
                        h (make-harness [(fspec "retry" "retries" 3 "minDelay" 0 "maxDelay" 0 "jitter" false)] :server server)
                        [res _] ((core/uget (:rootctx h) :fetcher) (:rootctx h) "http://api.test/x" (vs/jm "method" "GET" "headers" (vs/jm)))]
                    (t/is-eq (vs/getprop res "status") 200 "the last answer is handed on")
                    (t/is-eq (mapv deref released) [1 1 0] "the answers were let go"))))
    (check "retry-lets-go-once-an-answer-a-spent-stream-is-not-sent-again-for" "retry"
           (fn [] (let [released (atom 0)
                        h (make-harness [(fspec "retry" "retries" 3 "minDelay" 0 "maxDelay" 0 "jitter" false)]
                                        :server (fn [_ _ _] [(held 503 released) nil]))
                        fd (vs/jm "method" "PUT" "headers" (vs/jm) "duplex" "half"
                                  "body" (java.io.ByteArrayInputStream. (.getBytes "stream" "UTF-8")))
                        [_ err] ((core/uget (:rootctx h) :fetcher) (:rootctx h) "http://api.test/x" fd)]
                    (t/is-eq (:code err) "binary_source_spent" "spent")
                    (t/is-eq @released 1 "the answer was let go"))))
    (check "retry-lets-go-once-an-answer-in-hand-when-the-wait-is-aborted" "retry"
           (fn [] (let [released (atom 0)
                        aborted (atom false)
                        h (make-harness [(fspec "retry" "retries" 3 "minDelay" 10 "maxDelay" 10 "jitter" false
                                                "sleep" (fn [_] (reset! aborted true)))]
                                        :server (fn [_ _ _] [(held 503 released) nil]))
                        fd (vs/jm "method" "GET" "headers" (vs/jm) "signal" (fn [] @aborted))
                        [_ err] ((core/uget (:rootctx h) :fetcher) (:rootctx h) "http://api.test/x" fd)]
                    (t/is-eq (:code err) "request_aborted" "aborted")
                    (t/is-eq @released 1 "the answer was let go"))))

    ;; ---- cancel ----
    ;; A signal answering true soon after the call starts ends each wait at
    ;; once, and the call fails as request_aborted.
    (check "cancel-ends-the-retry-backoff" "retry"
           (fn [] (let [[server calls] (recording-server (fn [_n _fd] [(make-response 503 nil nil) nil]))
                        h (make-harness [(fspec "retry" "retries" 3 "minDelay" 20000 "maxDelay" 20000 "jitter" false)]
                                        :server server)
                        started (System/currentTimeMillis)
                        res (h-op h :ctrl (cancelling))]
                    (aborted-soon res started)
                    (t/is-eq (count @calls) 1 "one call"))))
    (check "cancel-ends-the-netsim-latency" "netsim"
           (fn [] (let [h (make-harness [(fspec "netsim" "latency" 20000)])
                        started (System/currentTimeMillis)]
                    (aborted-soon (h-op h :ctrl (cancelling)) started))))
    (check "cancel-ends-the-ratelimit-wait" "ratelimit"
           (fn [] (let [h (make-harness [(fspec "ratelimit" "rate" 0.05 "burst" 1)])]
                    (t/is-eq (get (h-op h) "ok") true "first")
                    (let [started (System/currentTimeMillis)]
                      (aborted-soon (h-op h :ctrl (cancelling)) started)))))

    ;; ---- timeout ----
    (check "timeout-expires-slow-request" "timeout"
           (fn [] (let [c (make-clock)
                        sleeper (clock-sleeper c)
                        server (fn [_fctx _u _fd] (sleeper 80) [(make-response 200 (vs/jm "ok" true) nil) nil])
                        h (make-harness [(fspec "timeout" "ms" 10 "now" (clock-now c))] :server server)
                        res (h-op h)]
                    (t/is-eq (rcode res) "timeout" "timeout")
                    (t/is-eq (mget (h-track h "_timeout") "count") 1 "count"))))
    (check "timeout-fast-passes" "timeout"
           (fn [] (let [c (make-clock)
                        h (make-harness [(fspec "timeout" "ms" 1000 "now" (clock-now c))])]
                    (t/is-eq (get (h-op h) "ok") true "ok"))))
    ;; The deadline runs from the request's start, not from the wait: the
    ;; clock stands at the start for the caller and 300 ms later for the worker.
    (check "timeout-late-response-however-late-the-caller-looks" "timeout"
           (fn [] (let [h (make-harness [(fspec "timeout" "ms" 20 "now" (worker-clock 300))])
                        res (h-op h)]
                    (t/is-eq (rcode res) "timeout" "timeout")
                    (t/is-eq (mget (h-track h "_timeout") "count") 1 "count"))))
    ;; A transport failure after the deadline is a timeout too, not the failure.
    (check "timeout-late-failure-times-out" "timeout"
           (fn [] (let [failing (fn [fctx _url _fetchdef]
                                  (core/sdk-throw (core/ctx-error fctx "socket_closed" "socket closed")))
                        h (make-harness [(fspec "timeout" "ms" 20 "now" (worker-clock 300))] :server failing)
                        res (h-op h)]
                    (t/is-eq (rcode res) "timeout" "timeout")
                    (t/is-eq (mget (h-track h "_timeout") "count") 1 "count"))))
    (check "timeout-ms-zero-disables" "timeout"
           (fn [] (let [h (make-harness [(fspec "timeout" "ms" 0)])]
                    (t/is-eq (get (h-op h) "ok") true "ok"))))
    (check "timeout-interrupts-hanging" "timeout"
           (fn [] (let [server (fn [_fctx _u _fd] (Thread/sleep 50) [(make-response 200 (vs/jm "ok" true) nil) nil])
                        h (make-harness [(fspec "timeout" "ms" 10)] :server server)]
                    (t/is-eq (rcode (h-op h)) "timeout" "timeout"))))
    ;; The attempt the deadline gave up on is priced with no answer to read.
    (check "timeout-cost-names-the-source-of-an-answered-attempt" "timeout"
           (fn [] (when (and (present? "cost") (present? "retry"))
                    (let [sent (atom 0)
                          release (promise)
                          server (fn [_fctx _u _fd]
                                   (when (= 1 (swap! sent inc)) @release)
                                   [(make-response 200 (vs/jm "ok" true) (vs/jm "x-cost" "2")) nil])
                          h (make-harness [(fspec "cost" "header" "x-cost" "perUnit" 1 "unit" 5)
                                           (fspec "timeout" "ms" 250)
                                           (fspec "retry" "retries" 1 "minDelay" 0)] :server server)
                          res (h-op h)
                          record (mget (h-track h "_cost") "last")]
                      (deliver release true)
                      (t/is-eq (get res "ok") true "the second attempt answers")
                      (t/is-eq [(mget record "source") (double (mget record "amount")) (mget record "attempts")]
                               ["header" 7.0 2] "last")))))
    (check "timeout-leaves-an-explain-map-no-transport-wrote" "timeout"
           (fn [] (let [h (make-harness [(fspec "timeout" "ms" 1000)])
                        explain (java.util.Collections/unmodifiableMap (vs/jm "mark" 1))]
                    (t/is-eq (get (h-op h :ctrl (vs/jm "explain" explain)) "ok") true "ok"))))
    ;; A program ends with the last of its threads that is no daemon.
    (check "timeout-an-attempt-keeps-no-program-alive" "timeout"
           (fn [] (let [daemon (atom nil)
                        server (fn [_fctx _u _fd]
                                 (reset! daemon (.isDaemon (Thread/currentThread)))
                                 [(make-response 200 (vs/jm "ok" true) nil) nil])
                        h (make-harness [(fspec "timeout" "ms" 1000)] :server server)]
                    (t/is-eq (get (h-op h) "ok") true "ok")
                    (t/is-eq @daemon true "a daemon ran the attempt"))))
    (check "timeout-inactive-does-not-wrap" "timeout"
           (fn [] (let [h (make-harness [(fspec "timeout" "active" false)])]
                    (t/is-eq (get (h-op h) "ok") true "ok"))))
    ;; The future is cancelled, which interrupts it; a transport that answers
    ;; all the same answers after the call has given up.
    (check "timeout-lets-go-once-an-answer-that-comes-too-late" "timeout"
           (fn [] (let [late (atom 0)
                        slow (atom 0)
                        clocked (make-harness [(fspec "timeout" "ms" 20 "now" (worker-clock 300))]
                                              :server (fn [_ _ _] [(held 200 late) nil]))
                        deadline (make-harness [(fspec "timeout" "ms" 20)]
                                               :server (fn [_ _ _]
                                                         (let [until (+ (System/currentTimeMillis) 150)]
                                                           (while (< (System/currentTimeMillis) until)
                                                             (try (Thread/sleep 10) (catch InterruptedException _ nil))))
                                                         [(held 200 slow) nil]))]
                    (t/is-eq (rcode (h-op clocked)) "timeout" "late by the clock")
                    (t/is-eq (rcode (h-op deadline)) "timeout" "after the deadline")
                    (settle #(and (pos? @late) (pos? @slow)))
                    (t/is-eq {"late by the clock" @late "after the deadline" @slow}
                             {"late by the clock" 1 "after the deadline" 1} "the answers were let go"))))

    ;; ---- ratelimit ----
    (check "ratelimit-throttles-after-burst" "ratelimit"
           (fn [] (let [c (make-clock)
                        h (make-harness [(fspec "ratelimit" "rate" 1 "burst" 2 "now" (clock-now c) "sleep" (clock-sleeper c))])]
                    (h-op h) (h-op h) (h-op h)
                    (t/is-eq (mget (h-track h "_ratelimit") "throttled") 1 "throttled")
                    (t/is-true (> @c 0) "time advanced"))))
    (check "ratelimit-burst-defaults-and-refills" "ratelimit"
           (fn [] (let [c (make-clock)
                        h (make-harness [(fspec "ratelimit" "rate" 2 "now" (clock-now c) "sleep" (clock-sleeper c))])]
                    (h-op h) (h-op h) (clock-advance c 1000) (h-op h)
                    (let [track (h-track h "_ratelimit")]
                      (t/is-eq (if track (mget track "throttled") 0) 0 "no throttle")))))
    (check "ratelimit-inactive-does-not-wrap" "ratelimit"
           (fn [] (let [h (make-harness [(fspec "ratelimit" "active" false)])]
                    (t/is-eq (get (h-op h) "ok") true "ok")
                    (t/is-nil (h-track h "_ratelimit") "no track"))))

    ;; ---- cache ----
    (check "cache-serves-repeated-read" "cache"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "cache" "ttl" 10000)] :server server)
                        a (h-op h :path "/w/1") b (h-op h :path "/w/1")]
                    (t/is-eq (count @calls) 1 "one call")
                    (t/is-deep (get a "data") (get b "data") "same data")
                    (t/is-eq (mget (h-track h "_cache") "hit") 1 "hit"))))
    (check "cache-does-not-cache-non-get" "cache"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "cache")] :server server)]
                    (h-op h :opname "create" :path "/w") (h-op h :opname "create" :path "/w")
                    (t/is-eq (count @calls) 2 "two calls"))))
    (check "cache-does-not-cache-non-2xx" "cache"
           (fn [] (let [[server calls] (recording-server (fn [_n _fd] [(make-response 500 nil nil) nil]))
                        h (make-harness [(fspec "cache")] :server server)]
                    (h-op h :path "/w") (h-op h :path "/w")
                    (t/is-eq (count @calls) 2 "two calls")
                    (t/is-eq (mget (h-track h "_cache") "bypass") 2 "bypass"))))
    (check "cache-passes-a-body-that-declares-another-type-than-json-by-unread" "cache"
           (fn [] (let [sent (atom [])
                        [server calls] (recording-server
                                        (fn [_n _fd]
                                          (let [res (make-response 200 nil (vs/jm "content-type" "audio/wav"))]
                                            (swap! sent conj res)
                                            [res nil])))
                        h (make-harness [(fspec "cache")] :server server)
                        a (h-op h :path "/w/1/audio") b (h-op h :path "/w/1/audio")
                        ;; The harness rebuilds the response; its json fn is carried as given.
                        handed (fn [r i] (identical? (:json @(core/oget (get r "ctx") :response))
                                                     (vs/getprop (nth @sent i nil) "json")))]
                    (t/is-eq (count @calls) 2 "the body was stored")
                    (t/is-true (handed a 0) "the cache handed on a copy it had read")
                    (t/is-true (handed b 1) "the second read was handed on as returned")
                    (t/is-eq (mget (h-track h "_cache") "bypass") 2 "bypass"))))
    (check "cache-asks-each-time-for-the-answer-of-a-point-that-hands-out-a-link-to-a-file" "cache"
           (fn [] (let [[server calls] (recording-server
                                        (fn [n _fd]
                                          [(make-texted (str "{\"url\":\"https://files.example.test/e1?sig=" n "\"}")) nil]))
                        h (make-harness [(fspec "cache" "ttl" 10000)] :server server)
                        linked (vs/jm "links" (vs/jt (vs/jm "url" "url" "slot" "audio" "dir" "read")))]
                    (doseq [n [1 2]]
                      (t/is-deep (get (h-op h :path "/episode/e1/audio-link" :point linked) "data")
                                 (vs/jm "url" (str "https://files.example.test/e1?sig=" n)) (str "answer " n)))
                    (t/is-eq (:size @(h-feature h "cache")) 0 "a link was stored")
                    (t/is-eq (mget (h-track h "_cache") "bypass") 2 "bypass")
                    ;; Another point's answer is stored as before.
                    (dotimes [_ 2] (h-op h :path "/episode/e1/audio-link" :point (vs/jm)))
                    (t/is-eq (count @calls) 3 "the answers of another point"))))
    ;; The answer a replay stands in for, its body unread, is let go once; one
    ;; read by its json or its text, or passed by unread for another type, is not.
    (check "cache-lets-go-once-an-answer-the-replay-stands-in-for-its-body-unread" "cache"
           (fn [] (let [shape (fn [as]
                                (let [released (atom 0)
                                      [server _] (recording-server
                                                  (fn [_n _fd]
                                                    (let [res (held 200 released)]
                                                      (when-not (#{:json :null} as) (.remove ^java.util.Map res "json"))
                                                      (case as
                                                        :json nil
                                                        :null (.put ^java.util.Map res "body" nil)
                                                        :text (.put ^java.util.Map res "body" "{}")
                                                        (.remove ^java.util.Map res "body"))
                                                      (when (= :wav as)
                                                        (.put ^java.util.Map res "headers" (vs/jm "content-type" "audio/wav")))
                                                      [res nil])))
                                      h (make-harness [(fspec "cache" "ttl" 10000)] :server server)]
                                  (h-op h :path "/w/1")
                                  @released))]
                    (t/is-eq {"no reader" (shape :none) "a null body" (shape :null) "read by its json" (shape :json)
                              "read by its text" (shape :text) "another type than JSON" (shape :wav)}
                             {"no reader" 1 "a null body" 1 "read by its json" 0 "read by its text" 0
                              "another type than JSON" 0}
                             "the answers were let go"))))
    (check "cache-refetches-after-ttl" "cache"
           (fn [] (let [c (make-clock)
                        [server calls] (recording-server nil)
                        h (make-harness [(fspec "cache" "ttl" 1000 "now" (clock-now c))] :server server)]
                    (h-op h :path "/w") (clock-advance c 1500) (h-op h :path "/w")
                    (t/is-eq (count @calls) 2 "two calls"))))
    (check "cache-evicts-oldest-past-max" "cache"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "cache" "ttl" 10000 "max" 1)] :server server)]
                    (h-op h :path "/a") (h-op h :path "/b") (h-op h :path "/a")
                    (t/is-eq (count @calls) 3 "three calls"))))
    (check "cache-inactive-does-not-wrap" "cache"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "cache" "active" false)] :server server)]
                    (h-op h :path "/x") (h-op h :path "/x")
                    (t/is-eq (count @calls) 2 "two calls"))))
    (check "cache-evicts-in-the-order-stored" "cache"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "cache" "ttl" 10000 "max" 20)] :server server)]
                    (dotimes [n 21] (h-op h :path (str "/" n)))
                    (doseq [n (range 1 21)] (h-op h :path (str "/" n)))
                    (t/is-eq (count @calls) 21 "each but the oldest stayed"))))
    (check "cache-each-answer-has-a-body-of-its-own" "cache"
           (fn [] (let [text (str "{\"id\":\"w1\",\"list\":[1,{\"deep\":true}],\"whole\":3,\"part\":1.5,"
                                  "\"none\":null,\"empty\":[],\"bare\":{}}")
                        [server calls] (recording-server (fn [_n _fd] [(make-texted text) nil]))
                        h (make-harness [(fspec "cache" "ttl" 10000)] :server server)
                        miss (h-op h :path "/w/1") hit (h-op h :path "/w/1")]
                    (doseq [answer [miss hit]]
                      (t/is-eq (shown (get answer "data")) text "the values of the text")
                      (change! (get answer "data"))
                      (t/is-eq (shown (get (h-op h :path "/w/1") "data")) text
                               "a change to one answer reached a later one"))
                    (t/is-eq (count @calls) 1 "one call")
                    (t/is-eq (core/oget (core/oget (get hit "ctx") :response) :body) text "the hit's text")
                    ;; An entry counts the values it holds beside its text.
                    (t/is-eq (:size @(h-feature h "cache")) (count text) "the text alone"))))
    (check "cache-a-byte-order-mark-stays-in-the-text-alone" "cache"
           (fn [] (let [text "\uFEFF{\"id\":\"w1\"}"
                        reply (fn [_n _fd] [(doto ^java.util.Map (make-texted "{\"id\":\"w1\"}")
                                              (.put "body" text)) nil])
                        [server calls] (recording-server reply)
                        h (make-harness [(fspec "cache" "ttl" 10000)] :server server)]
                    (dotimes [_ 2]
                      (let [answer (h-op h :path "/w/1")]
                        (t/is-eq (shown (get answer "data")) "{\"id\":\"w1\"}" "the values past the mark")
                        (t/is-eq (core/oget (core/oget (get answer "ctx") :response) :body) text "the text")))
                    (t/is-eq (count @calls) 1 "one call")
                    (t/is-eq (:size @(h-feature h "cache")) (count text) "the marked text alone"))))
    ;; Read from its text, the double would be a long.
    (check "cache-values-come-back-as-the-transport-gave-them" "cache"
           (fn [] (doseq [text ["not-used" "{\"id\":\"w1\",\"moons\":3,\"list\":[1,{\"deep\":true}]}"]]
                    (let [seed (vs/jm "id" "w1" "moons" 3.0 "list" (vs/jt 1 (vs/jm "deep" true)))
                          want (shown seed)
                          [server calls] (recording-server
                                          (fn [_n _fd]
                                            [(doto ^java.util.Map (make-response 200 seed nil) (.put "body" text)) nil]))
                          h (make-harness [(fspec "cache" "ttl" 10000)] :server server)]
                      (dotimes [_ 2]
                        (let [seen (get (h-op h :path "/w/1") "data")]
                          (t/is-eq (shown seen) want "the values given")
                          (t/is-eq (class (mget seen "moons")) Double "a double stays one")
                          (change! seen)
                          (t/is-eq (shown seed) want "a change reached the transport's own value")))
                      (.put ^java.util.Map seed "id" "theirs")
                      (t/is-eq (shown (get (h-op h :path "/w/1") "data")) want "a later change of the seed was seen")
                      (t/is-eq (count @calls) 1 "one call")))))
    ;; It is equal to what its text gives, and not the same: a caller may assoc on it.
    (check "cache-hands-on-a-persistent-body-as-it-is" "cache"
           (fn [] (let [seed {"id" "w1"}
                        [server calls] (recording-server
                                        (fn [_n _fd]
                                          [(doto ^java.util.Map (make-response 200 seed nil) (.put "body" "{\"id\":\"w1\"}"))
                                           nil]))
                        h (make-harness [(fspec "cache" "ttl" 10000)] :server server)]
                    (dotimes [_ 2]
                      (t/is-true (identical? seed (get (h-op h :path "/w/1") "data")) "the transport's own map"))
                    (t/is-eq (count @calls) 1 "one call"))))
    (check "cache-keeps-what-a-wrapper-beneath-it-changed" "cache"
           (fn [] (doseq [[how wrap] {"in place" (fn [res] (.put ^java.util.Map ((mget res "json")) "name" "ours"))
                                      "its own json" (fn [res]
                                                       (.put ^java.util.Map res "json"
                                                             (fn [] (vs/jm "id" "w1" "name" "ours"))))
                                      "in place, once read" (fn [res]
                                                              (let [given (mget res "json")]
                                                                (.put ^java.util.Map res "json"
                                                                      (fn [] (doto ^java.util.Map (given) (.put "name" "ours"))))))}]
                    (let [[server calls] (recording-server
                                          (fn [_n _fd]
                                            (let [res (make-texted "{\"id\":\"w1\",\"name\":\"theirs\"}")]
                                              (wrap res)
                                              [res nil])))
                          h (make-harness [(fspec "cache" "ttl" 10000)] :server server)]
                      (dotimes [_ 2]
                        (t/is-eq (shown (get (h-op h :path "/w/1") "data")) "{\"id\":\"w1\",\"name\":\"ours\"}" how))
                      (t/is-eq (count @calls) 1 how)))))
    ;; The text is no JSON, so that a reading of it shows.
    (check "cache-a-miss-takes-the-value-the-transport-read-and-reads-no-text" "cache"
           (fn [] (let [value (vs/jm "id" "w1")
                        server (fn [_ _ _] [(doto ^java.util.Map (make-response 200 nil nil)
                                              (.put "body" "unread") (.put "json" (core/text-json "unread" value))) nil])
                        h (make-harness [(fspec "cache" "ttl" 10000)] :server server)]
                    (t/is-true (identical? value (get (h-op h :path "/w/1") "data")) "the value was copied")
                    (t/is-eq (:size @(h-feature h "cache")) 6 "the text alone"))))
    (check "cache-hands-on-unread-what-it-will-not-store" "cache"
           (fn [] (doseq [[what res reads] [["a text over the bound" (make-texted (quoted 101)) 0]
                                            ["no lifetime" (make-texted "\"x\"" (vs/jm "cache-control" "no-store")) 0]
                                            ;; How long values are shows only once they are read.
                                            ["values over the bound" (make-response 200 (quoted 101) nil) 1]]]
                    (let [want ((mget res "json"))
                          seen (atom 0)
                          _ (.put ^java.util.Map res "json" (fn [] (swap! seen inc) want))
                          h (make-harness [(fspec "cache" "ttl" 10000 "size" (vs/jm "max" 100))] :server (fn [_ _ _] [res nil]))
                          root (:rootctx h)
                          [out err] ((core/uget root :fetcher) root "http://api.test/w/1" (vs/jm "method" "GET"))]
                      (t/is-nil err what)
                      (t/is-eq @seen reads what)
                      (t/is-eq ((vs/getprop out "json")) want what)
                      (t/is-eq (mget (h-track h "_cache") "bypass") 1 what)
                      (t/is-eq (:size @(h-feature h "cache")) 0 what)))))
    (check "cache-a-max-of-zero-or-below-stores-nothing" "cache"
           (fn [] (doseq [bound [0 -1]]
                    (let [[server _] (recording-server (fn [n _fd] [(make-texted (str "\"" n "\"")) nil]))
                          h (make-harness [(fspec "cache" "max" bound)] :server server)]
                      (doseq [read ["1" "2"]]
                        (t/is-eq (get (h-op h) "data") read (str "max " bound)))
                      (t/is-eq (mapv #(mget (h-track h "_cache") %) ["hit" "miss" "bypass"]) [0 0 2] (str "max " bound))
                      (t/is-eq (:size @(h-feature h "cache")) 0 (str "max " bound))))))
    (check "cache-bounds-the-text-of-the-store" "cache"
           (fn [] (let [sizes {"/a" 40 "/b" 40 "/c" 40 "/large" 90 "/over" 101}
                        [server calls] (recording-server
                                        (fn [_n fd]
                                          [(make-texted (quoted (sizes (str/replace (vs/getprop fd "url") "http://api.test" ""))))
                                           nil]))
                        h (make-harness [(fspec "cache" "ttl" 10000 "size" (vs/jm "max" 100))] :server server)]
                    (doseq [[path wanted total] [["/a" 1 40] ["/b" 2 80]
                                                 ;; The oldest goes, and the two newest stay.
                                                 ["/c" 3 80] ["/b" 3 80] ["/c" 3 80]
                                                 ;; Longer than the bound by itself: handed on whole, and nothing goes.
                                                 ["/over" 4 80] ["/b" 4 80]
                                                 ["/large" 5 90] ["/large" 5 90] ["/b" 6 40]]]
                      (t/is-eq (count (get (h-op h :path path) "data")) (- (sizes path) 2) path)
                      (t/is-eq [(count @calls) (:size @(h-feature h "cache"))] [wanted total] path))
                    (t/is-eq (mget (h-track h "_cache") "bypass") 1 "bypass"))))
    (check "cache-an-entry-gives-its-text-back" "cache"
           (fn [] (let [c (make-clock)
                        [server _] (recording-server
                                    (fn [n _fd]
                                      [(if (= 9 n) (make-response 500 nil nil) (make-texted (str "\"" n "\""))) nil]))
                        h (make-harness [(fspec "cache" "ttl" 10000 "max" 2 "now" (clock-now c))] :server server)]
                    (doseq [[opname path wait total] [["load" "/a" 0 3]
                                                      ["load" "/a" 20000 3] ; replaces the expired one
                                                      ["load" "/b" 0 6]
                                                      ["load" "/c" 0 6] ; evicts /a
                                                      ["update" "/b" 0 3]
                                                      ["update" "/c" 0 0]
                                                      ["load" "/d" 0 3]
                                                      ["load" "/e" 20000 6]
                                                      ["load" "/d" 0 3]]] ; expired, and the read then failed
                      (clock-advance c wait)
                      (h-op h :opname opname :path path)
                      (t/is-eq (:size @(h-feature h "cache")) total (str opname " " path))))))
    (check "cache-keys-on-request-headers" "cache"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "cache" "ttl" 10000)] :server server)]
                    (h-op h :path "/w/1" :headers (vs/jm "x-tenant" "tenant-a"))
                    (h-op h :path "/w/1" :headers (vs/jm "X-Tenant" "tenant-b"))
                    (t/is-eq (count @calls) 2 "a second tenant was not served the first tenant's entry")
                    (h-op h :path "/w/1" :headers (vs/jm "x-tenant" "tenant-b"))
                    (t/is-eq (count @calls) 2 "the same headers share an entry"))))
    ;; Each writer, under names of its own as well, and a header of the caller's.
    (doseq [[writer names own] [["clienttrack" (vs/jm) "X-Client-Id"]
                                ["clienttrack" (vs/jm "request" "X-Call") "X-Request-Id"]
                                ["telemetry" (vs/jm) "X-Mine"]
                                ["telemetry" (vs/jm "trace" "X-A" "span" "X-B" "parent" "X-C") "traceparent"]]]
      (check (str "cache-leaves-out-a-header-" writer "-writes-anew-not-" own) "cache"
             (fn [] (or (not (present? writer))
                        (let [[server calls] (recording-server nil)
                              h (make-harness [(fspec "cache" "ttl" 10000) (fspec writer "headers" names)] :server server)
                              sent (mapv (fn [mine]
                                           (h-op h :path "/w/1" :headers (if mine (vs/jm own mine) (vs/jm)))
                                           (count @calls))
                                         [nil nil "a" "b" "b"])]
                          (t/is-eq sent [1 1 2 3 3] "requests sent"))))))
    (check "cache-idempotency-keys-keep-two-equal-writes-apart" "cache"
           (fn [] (or (not (present? "idempotency"))
                      (let [[server calls] (recording-server nil)
                            h (make-harness [(fspec "cache" "methods" (vs/jt "GET" "POST")) (fspec "idempotency")]
                                            :server server)]
                        (dotimes [_ 2] (h-op h :opname "create" :path "/w"))
                        (t/is-eq (count @calls) 2 "the second write was sent")))))
    (check "cache-a-write-drops-its-collection" "cache"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "cache" "ttl" 10000)] :server server)
                        paths ["/w/1" "/w" "/w/1/part" "/other/1" "/w/2"]]
                    (doseq [p paths] (h-op h :path p))
                    (h-op h :opname "update" :method "PUT" :path "/w/1")
                    (doseq [p paths] (h-op h :path p))
                    (t/is-eq (count @calls) 9 "the collection refetched")
                    (t/is-eq (mget (h-track h "_cache") "hit") 2 "the other entity stayed cached"))))
    (check "cache-control-prevents-storing" "cache"
           (fn [] (doseq [control ["no-store" "private" "No-Cache" "max-age=60, private"]]
                    (let [[server calls] (recording-server
                                          (fn [_n _fd] [(make-response 200 (vs/jm "ok" true) (vs/jm "Cache-Control" control)) nil]))
                          h (make-harness [(fspec "cache" "ttl" 10000)] :server server)]
                      (h-op h :path "/w") (h-op h :path "/w")
                      (t/is-eq (count @calls) 2 (str control " was not stored"))))))
    (check "cache-max-age-caps-the-ttl" "cache"
           (fn [] (let [c (make-clock)
                        [server calls] (recording-server
                                        (fn [_n _fd] [(make-response 200 (vs/jm "ok" true) (vs/jm "cache-control" "max-age=1")) nil]))
                        h (make-harness [(fspec "cache" "ttl" 10000 "now" (clock-now c))] :server server)]
                    (h-op h :path "/w") (clock-advance c 500) (h-op h :path "/w")
                    (t/is-eq (count @calls) 1 "a hit inside max-age")
                    (clock-advance c 600) (h-op h :path "/w")
                    (t/is-eq (count @calls) 2 "max-age expired before the ttl"))))

    ;; ---- idempotency ----
    (check "idempotency-adds-key-mutating" "idempotency"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "idempotency")] :server server)]
                    (h-op h :opname "create" :path "/w")
                    (t/is-some (mget (vs/getprop (nth @calls 0) "fetchdef") "headers") "headers")
                    (t/is-some (mget (vs/getprop (vs/getprop (nth @calls 0) "fetchdef") "headers") "Idempotency-Key") "key")
                    (t/is-eq (mget (h-track h "_idempotency") "issued") 1 "issued"))))
    (check "idempotency-by-http-method" "idempotency"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "idempotency")] :server server)]
                    (h-op h :opname "act" :method "PUT" :path "/w")
                    (t/is-some (mget (vs/getprop (vs/getprop (nth @calls 0) "fetchdef") "headers") "Idempotency-Key") "key"))))
    (check "idempotency-leaves-reads" "idempotency"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "idempotency")] :server server)]
                    (h-op h :path "/w/1")
                    (t/is-nil (mget (vs/getprop (vs/getprop (nth @calls 0) "fetchdef") "headers") "Idempotency-Key") "no key"))))
    (check "idempotency-preserves-caller-key" "idempotency"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "idempotency" "header" "X-Idem")] :server server)]
                    (h-op h :opname "create" :path "/w" :headers (vs/jm "X-Idem" "caller-1"))
                    (t/is-eq (mget (vs/getprop (vs/getprop (nth @calls 0) "fetchdef") "headers") "X-Idem") "caller-1" "caller key"))))
    (check "idempotency-injected-keygen" "idempotency"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "idempotency" "keygen" (fn [] "K1"))] :server server)]
                    (h-op h :opname "create" :path "/w")
                    (t/is-eq (mget (vs/getprop (vs/getprop (nth @calls 0) "fetchdef") "headers") "Idempotency-Key") "K1" "K1"))))
    (check "idempotency-empty-header-reads-as-the-default" "idempotency"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "idempotency" "header" "")] :server server)]
                    (h-op h :opname "create" :path "/w")
                    (let [headers (vs/getprop (vs/getprop (nth @calls 0) "fetchdef") "headers")]
                      (t/is-some (mget headers "Idempotency-Key") "key")
                      (t/is-false (.containsKey ^java.util.Map headers "") "a header with no name"))
                    (t/is-true (core/transfer-idempotent?
                                (:rootctx h) (vs/jm "method" "POST" "headers" (vs/jm "Idempotency-Key" "k1")))
                               "the transfer reads the key the feature sends"))))

    ;; ---- rbac (short-circuit) ----
    (check "rbac-denies-before-network" "rbac"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "rbac" "rules" (vs/jm "widget.remove" "admin") "permissions" (vs/jt))] :server server)
                        res (h-op h :opname "remove" :path "/w/1")]
                    (t/is-eq (rcode res) "rbac_denied" "denied")
                    (t/is-eq (count @calls) 0 "no network")
                    (t/is-eq (mget (h-track h "_rbac") "denied") 1 "denied count"))))
    (check "rbac-allows-held-permission" "rbac"
           (fn [] (let [h (make-harness [(fspec "rbac" "rules" (vs/jm "widget.remove" "admin") "permissions" (vs/jt "admin"))])]
                    (t/is-eq (get (h-op h :opname "remove" :path "/w/1") "ok") true "ok")
                    (t/is-eq (mget (h-track h "_rbac") "allowed") 1 "allowed"))))
    (check "rbac-rule-by-op-and-wildcard" "rbac"
           (fn [] (let [h (make-harness [(fspec "rbac" "rules" (vs/jm "load" "read") "permissions" (vs/jt "*"))])]
                    (t/is-eq (get (h-op h) "ok") true "ok"))))
    (check "rbac-no-rule-default-and-deny" "rbac"
           (fn [] (let [allow (make-harness [(fspec "rbac" "permissions" (vs/jt))])]
                    (t/is-eq (get (h-op allow) "ok") true "allow")
                    (let [deny (make-harness [(fspec "rbac" "deny" true "permissions" (vs/jt))])]
                      (t/is-eq (rcode (h-op deny)) "rbac_denied" "deny")))))

    ;; ---- action keys ----
    ;; A custom action is `$action` in the request argument, and its keys name
    ;; it: `<entity>.<op>:<action>`, most specific first.
    (let [audio #(vs/jm "$action" "audio" "id" "e1")
          record #(vs/jm "id" "e1")
          episode (fn [h req] (h-op h :entity "episode" :reqmatch req))]
      (check "action-keys rbac: the record is granted and the action refused" "rbac"
             (fn [] (let [[server calls] (recording-server nil)
                          h (make-harness [(fspec "rbac" "rules" (vs/jm "episode.load" "read" "episode.load:audio" "audio")
                                                  "permissions" (vs/jt "read"))] :server server)]
                      (t/is-eq (get (episode h (record)) "ok") true "record ok")
                      (let [res (episode h (audio))]
                        (t/is-eq (rcode res) "rbac_denied" "action denied")
                        (t/is-true (str/includes? (str (:msg (get res "error"))) "operation \"load:audio\"") "message"))
                      (t/is-eq (count @calls) 1 "one call")
                      (t/is-eq (mget (mget (h-track h "_rbac") "last") "action") "audio" "last action"))))
      (check "action-keys rbac: the action is granted and the record refused" "rbac"
             (fn [] (let [h (make-harness [(fspec "rbac" "rules" (vs/jm "episode.load" "read" "episode.load:audio" "audio")
                                                  "permissions" (vs/jt "audio"))])]
                      (t/is-eq (rcode (episode h (record))) "rbac_denied" "record denied")
                      (t/is-eq (get (episode h (audio)) "ok") true "action ok"))))
      (check "action-keys rbac: with no action rule an action falls back to its operation" "rbac"
             (fn [] (let [h (make-harness [(fspec "rbac" "rules" (vs/jm "episode.load" "read") "permissions" (vs/jt))])]
                      (t/is-eq (rcode (episode h (audio))) "rbac_denied" "fallback"))))
      (check "action-keys metrics: an action is counted apart from its operation" "metrics"
             (fn [] (let [h (make-harness [(fspec "metrics")])]
                      (episode h (record)) (episode h (audio)) (episode h (audio))
                      (let [m (h-track h "_metrics")]
                        (t/is-eq (mget (mget m "total") "count") 3 "total")
                        (t/is-eq (mget (mget (mget m "ops") "episode.load") "count") 1 "plain")
                        (t/is-eq (mget (mget (mget m "ops") "episode.load:audio") "count") 2 "action")))))
      (check "action-keys audit: a record names its action, and a plain one has none" "audit"
             (fn [] (let [h (make-harness [(fspec "audit")])]
                      (episode h (record)) (episode h (audio))
                      (let [recs (mget (h-track h "_audit") "records")]
                        (t/is-true (not (.containsKey ^java.util.Map (vs/getelem recs 0) "action")) "plain has no action")
                        (t/is-eq (mget (vs/getelem recs 0) "op") "load" "plain op")
                        (t/is-eq (mget (vs/getelem recs 1) "action") "audio" "action")
                        (t/is-eq (mget (vs/getelem recs 1) "op") "load" "action op")))))
      (check "action-keys cost: an action is priced and attributed apart from its operation" "cost"
             (fn [] (let [sunk (atom [])
                          h (make-harness [(fspec "cost" "rates" (vs/jm "episode.load" 1 "episode.load:audio" 5)
                                                  "sink" (fn [r] (swap! sunk conj r)))])]
                      (episode h (record)) (episode h (audio))
                      (let [cost (h-track h "_cost")
                            ops (mget cost "ops")]
                        (t/is-eq (mget (mget cost "total") "amount") 6 "total")
                        (t/is-eq (mget (mget ops "episode.load") "calls") 1 "plain calls")
                        (t/is-eq (mget (mget ops "episode.load") "amount") 1 "plain amount")
                        (t/is-eq (mget (mget ops "episode.load:audio") "calls") 1 "action calls")
                        (t/is-eq (mget (mget ops "episode.load:audio") "amount") 5 "action amount")
                        (t/is-true (not (.containsKey ^java.util.Map (nth @sunk 0) "action")) "plain sink")
                        (t/is-eq (mget (nth @sunk 1) "action") "audio" "action sink")
                        (t/is-eq (mget (mget cost "last") "action") "audio" "last")))))

      ;; An action holding a registered secret is cleaned wherever a consumer
      ;; reads it; a rule still matches the raw action.
      (let [secret "ACTSECRET77"
            secret-action #(vs/jm "$action" secret "id" "e1")
            secret-options (fn [active & [keys]]
                             (let [ctx (core/make-context (vs/jm "utility" (core/make-utility)) nil)
                                   cleanopts (vs/jm "active" active)]
                               (when keys (.put ^java.util.Map cleanopts "keys" keys))
                               (.put cleanopts "values" (vs/jt secret))
                               (core/oset! ctx :options (t/at-path (vs/jm "clean" cleanopts)))
                               (core/oset! ctx :config (vs/jm "options" (vs/jm)))
                               {:options (core/u-make-options ctx) :cleancfg (core/oget ctx :cleancfg)}))
            secret-harness (fn [specs active]
                             (let [so (secret-options active)]
                               (make-harness specs :options (:options so) :cleancfg (:cleancfg so))))
            holds-secret? (fn [ops] (boolean (some #(str/includes? (str %) secret) (vs/keysof ops))))]
        (check "action-keys rbac: an action holding a secret is cleaned in the record" "rbac"
               (fn [] (let [so (secret-options true)
                            h (make-harness [(fspec "rbac" "rules" (vs/jm (str "episode.load:" secret) "audio")
                                                    "permissions" (vs/jt "audio"))]
                                            :options (:options so) :cleancfg (:cleancfg so))]
                        (t/is-eq (get (episode h (secret-action)) "ok") true "raw rule decides")
                        (let [last (mget (h-track h "_rbac") "last")]
                          (t/is-eq (mget last "action") (mget (:cleancfg so) "mask") "masked")
                          (t/is-eq (mget last "required") "audio" "required"))
                        (t/is-eq (mget (h-track h "_rbac") "allowed") 1 "allowed")
                        (let [plain (secret-harness [(fspec "rbac" "rules" (vs/jm "episode.load:audio" "audio")
                                                          "permissions" (vs/jt "audio"))] false)]
                          (t/is-eq (get (episode plain (audio)) "ok") true "plain ok")
                          (t/is-eq (mget (mget (h-track plain "_rbac") "last") "action") "audio" "plain action")))))
        (check "action-keys metrics: an action holding a secret is cleaned in the bucket name" "metrics"
               (fn [] (let [h (secret-harness [(fspec "metrics")] true)]
                        (episode h (secret-action)) (episode h (audio))
                        (let [ops (mget (h-track h "_metrics") "ops")]
                          (t/is-false (holds-secret? ops) "no secret key")
                          (t/is-eq (mget (mget ops "episode.load:audio") "count") 1 "plain name"))
                        (let [off (secret-harness [(fspec "metrics")] false)]
                          (episode off (secret-action))
                          (t/is-true (holds-secret? (mget (h-track off "_metrics") "ops")) "clean off")))))
        (check "action-keys: an action under a sensitive key name is masked in the record and bucket names" "rbac"
               (fn [] (when (and (present? "metrics") (present? "cost"))
                        (let [so (secret-options true (vs/jt "action"))
                              mask (mget (:cleancfg so) "mask")
                              h (make-harness [(fspec "rbac" "rules" (vs/jm "episode.load:audio" "audio")
                                                      "permissions" (vs/jt "audio"))
                                               (fspec "metrics")
                                               (fspec "cost" "rates" (vs/jm "episode.load:audio" 5))]
                                              :options (:options so) :cleancfg (:cleancfg so))]
                          (t/is-eq (get (episode h (audio)) "ok") true "raw rule decides")
                          (t/is-eq (mget (mget (h-track h "_rbac") "last") "action") mask "rbac masked")
                          (t/is-eq (vec (vs/keysof (mget (h-track h "_metrics") "ops"))) [(str "episode.load:" mask)] "metrics name")
                          (t/is-eq (vec (vs/keysof (mget (h-track h "_cost") "ops"))) [(str "episode.load:" mask)] "cost name")))))
        (check "action-keys cost: an action holding a secret is cleaned in the bucket name" "cost"
               (fn [] (let [h (secret-harness [(fspec "cost" "rates" (vs/jm (str "episode.load:" secret) 7 "episode.load:audio" 5))]
                                            true)]
                        (episode h (secret-action)) (episode h (audio))
                        (let [cost (h-track h "_cost")
                              ops (mget cost "ops")]
                          (t/is-false (holds-secret? ops) "no secret key")
                          (t/is-eq (mget (mget cost "total") "amount") 12 "raw rate decides")
                          (t/is-eq (mget (mget ops "episode.load:audio") "amount") 5 "plain name")))))))

    ;; ---- metrics ----
    (check "metrics-counts-ok-err" "metrics"
           (fn [] (when (present? "netsim")
                    (let [h (make-harness [(fspec "netsim" "failTimes" 1 "failStatus" 500) (fspec "metrics")])]
                      (h-op h) (h-op h) (h-op h :opname "list")
                      (let [m (h-track h "_metrics")]
                        (t/is-eq (mget (mget m "total") "count") 3 "count")
                        (t/is-eq (mget (mget m "total") "ok") 2 "ok")
                        (t/is-eq (mget (mget m "total") "err") 1 "err")
                        (t/is-eq (mget (mget (mget m "ops") "widget.load") "count") 2 "load count"))))))
    (check "metrics-injected-clock" "metrics"
           (fn [] (let [t (atom 0)
                        h (make-harness [(fspec "metrics" "now" (fn [] (swap! t + 10)))])]
                    (h-op h)
                    (let [m (h-track h "_metrics")]
                      (t/is-eq (mget (mget m "total") "count") 1 "count")
                      (t/is-eq (mget (mget m "total") "totalMs") 10 "totalMs")
                      (t/is-eq (mget (mget m "total") "maxMs") 10 "maxMs")))))

    ;; ---- sensitive names ----
    ;; clean masks a value by the name of its field, and an operation or an
    ;; actor is no field: a name holding a sensitive word reaches the sink in full.
    (check "sensitive names metrics: the sink gets the counters of each such operation" "metrics"
           (fn [] (let [seen (atom [])
                        h (make-harness [(fspec "metrics" "sink" (fn [m] (swap! seen conj m)))])]
                    (h-op h :entity "api_key_scope" :opname "list")
                    (h-op h :entity "token")
                    (t/is-eq (count @seen) 2 "one sink call per operation")
                    (let [last-seen (nth @seen 1)
                          ops (mget last-seen "ops")]
                      (t/is-eq (mget (mget ops "api_key_scope.list") "count") 1 "api_key_scope.list")
                      (t/is-eq (mget (mget ops "token.load") "count") 1 "token.load")
                      (t/is-eq (mget (mget last-seen "total") "count") 2 "total")))))
    (check "sensitive names cost: the sink gets each such actor and operation" "cost"
           (fn [] (let [sunk (atom [])
                        h (make-harness [(fspec "cost" "unit" 1 "sink" (fn [r] (swap! sunk conj r)))])]
                    (h-op h :entity "api_key_scope" :opname "list" :ctrl (vs/jm "actor" "token-bot"))
                    (t/is-eq (mget (nth @sunk 0) "entity") "api_key_scope" "sink entity")
                    (t/is-eq (mget (nth @sunk 0) "actor") "token-bot" "sink actor")
                    (let [cost (h-track h "_cost")]
                      (t/is-eq (mget (mget (mget cost "ops") "api_key_scope.list") "calls") 1 "op calls")
                      (t/is-eq (mget (mget (mget cost "ops") "api_key_scope.list") "amount") 1 "op amount")
                      (t/is-eq (mget (mget (mget cost "actors") "token-bot") "calls") 1 "actor calls")
                      (t/is-eq (mget (mget (mget cost "actors") "token-bot") "amount") 1 "actor amount")))))

    ;; ---- telemetry ----
    (check "telemetry-keeps-the-last-max-spans" "telemetry"
           (fn [] (doseq [[records kept options] max-cases]
                    (let [exported (atom 0)
                          h (make-harness [(apply fspec "telemetry" "exporter" (fn [_] (swap! exported inc)) options)])]
                      (dotimes [n records] (h-op h :entity (str "w" (inc n))))
                      (let [track (h-track h "_telemetry") spans (mget track "spans")]
                        (t/is-eq [@exported (count spans) (mget track "active")] [records kept 0] "exported, kept and open")
                        (t/is-eq (oldest spans "name") (when (pos? kept) "w2.load") "the oldest span"))))))
    (check "telemetry-spans-and-headers" "telemetry"
           (fn [] (let [[server calls] (recording-server nil)
                        spans (atom [])
                        h (make-harness [(fspec "telemetry" "exporter" (fn [s] (swap! spans conj s)))] :server server)
                        res (h-op h)]
                    (t/is-eq (get res "ok") true "ok")
                    (let [tel (h-track h "_telemetry")]
                      (t/is-eq (vs/size (mget tel "spans")) 1 "1 span")
                      (t/is-eq (count @spans) 1 "1 exported")
                      (let [sent (mget (vs/getprop (nth @calls 0) "fetchdef") "headers")]
                        (t/is-eq (mget sent "X-Trace-Id") (mget (vs/getelem (mget tel "spans") 0) "traceId") "trace id")
                        (t/is-true (boolean (re-matches #"00-.+-.+-01" (str (mget sent "traceparent")))) "traceparent"))))))
    (check "telemetry-failed-span" "telemetry"
           (fn [] (when (present? "netsim")
                    (let [h (make-harness [(fspec "netsim" "failTimes" 1 "failStatus" 500) (fspec "telemetry")])]
                      (h-op h)
                      (let [tel (h-track h "_telemetry")]
                        (t/is-eq (mget (vs/getelem (mget tel "spans") 0) "ok") false "failed")
                        (t/is-eq (mget tel "active") 0 "active 0"))))))
    (check "telemetry-injected-idgen-clock" "telemetry"
           (fn [] (let [h (make-harness [(fspec "telemetry" "idgen" (fn [k] (str k "-X")) "now" (fn [] 5))])]
                    (h-op h)
                    (let [span (vs/getelem (mget (h-track h "_telemetry") "spans") 0)]
                      (t/is-eq (mget span "traceId") "trace-X" "traceId")
                      (t/is-eq (mget span "durationMs") 0 "duration 0")))))

    ;; ---- debug ----
    (check "debug-a-max-of-zero-or-below-keeps-nothing" "debug"
           (fn [] (doseq [bound [0 -1]]
                    (let [seen (atom 0)
                          h (make-harness [(fspec "debug" "max" bound "onEntry" (fn [_e] (swap! seen inc)))])]
                      (h-op h)
                      (h-op h :opname "list")
                      (t/is-eq [(vs/size (mget (h-track h "_debug") "entries")) @seen] [0 2] (str "max " bound))))))
    (check "debug-redacted-trace-on-entry-max" "debug"
           (fn [] (let [seen (atom [])
                        h (make-harness [(fspec "debug" "max" 1 "onEntry" (fn [e] (swap! seen conj e)))])]
                    (h-op h :headers (vs/jm "authorization" "Bearer secret"))
                    (h-op h :opname "list")
                    (let [entries (mget (h-track h "_debug") "entries")]
                      (t/is-eq (vs/size entries) 1 "capped")
                      (t/is-eq (count @seen) 2 "2 seen")
                      ;; Masked by the core clean rule (clean.keys), not a
                      ;; feature list of its own.
                      (t/is-eq (mget (mget (nth @seen 0) "headers") "authorization") "[redacted]" "redacted")))))
    (check "debug-captures-failures" "debug"
           (fn [] (when (present? "netsim")
                    (let [h (make-harness [(fspec "netsim" "failTimes" 1 "failStatus" 500) (fspec "debug")])]
                      (h-op h)
                      (let [entry (vs/getelem (mget (h-track h "_debug") "entries") 0)]
                        (t/is-eq (mget entry "ok") false "not ok")
                        (t/is-eq (mget entry "status") 500 "500"))))))
    (check "debug-injected-clock-custom-redact" "debug"
           (fn [] (let [h (make-harness [(fspec "debug" "now" (fn [] 7) "redact" (vs/jt "x-secret"))])]
                    (h-op h :headers (vs/jm "x-secret" "hide" "x-ok" "show"))
                    (let [entry (vs/getelem (mget (h-track h "_debug") "entries") 0)]
                      (t/is-eq (mget (mget entry "headers") "x-secret") "[redacted]" "redacted")
                      (t/is-eq (mget (mget entry "headers") "x-ok") "show" "shown")))))
    (check "debug-trace-context-spec-fetchdef" "debug"
           (fn [] (let [off (make-harness [(fspec "debug")])]
                    (h-op off)
                    (t/is-eq (mget (vs/getelem (mget (h-track off "_debug") "entries") 0) "trace") nil
                             "trace off by default"))
             (let [h (make-harness [(fspec "debug" "trace" true)])]
               (h-op h :opname "create" :reqdata (vs/jm "name" "w1") :query (vs/jm "q" "x")
                     :body (vs/jm "name" "w1")
                     :headers (vs/jm "authorization" "Bearer secret" "x-plain" "kept"))
               (let [trace (mget (vs/getelem (mget (h-track h "_debug") "entries") 0) "trace")
                     context (mget trace "context") spec (mget trace "spec") fetchdef (mget trace "fetchdef")]
                 (t/is-eq (mget context "op") "create" "context op")
                 (t/is-eq (vec (mget context "reqdata")) ["name"] "reqdata key names")
                 (t/is-eq (mget spec "method") "POST" "spec method")
                 (t/is-eq (mget (mget spec "query") "q") "x" "spec query")
                 (t/is-eq (mget (mget spec "body") "name") "w1" "spec body")
                 (t/is-eq (mget (mget spec "headers") "authorization") "[redacted]" "spec headers redacted")
                 (t/is-eq (mget fetchdef "method") "POST" "fetchdef method")
                 (t/is-eq (boolean (re-find #"q=x" (str (mget fetchdef "url")))) true "fetchdef url")
                 (t/is-eq (mget (mget fetchdef "headers") "x-plain") "kept" "fetchdef headers")))))
    (check "debug-trace-body-size-never-a-sensitive-field" "debug"
           (fn [] (let [field "CANARY-PW-j4k8m2n6p0"
                        seen (atom [])
                        [server calls] (recording-server nil)
                        h (make-harness [(fspec "debug" "trace" true "onEntry" (fn [e] (swap! seen conj e)))]
                                        :server server)
                        data (vs/jm "name" "w1" "password" field)]
                    (h-op h :opname "create" :reqdata data :body data)
                    (let [sent (mget (mget (first @calls) "fetchdef") "body")
                          entries (mget (h-track h "_debug") "entries")
                          fetchdef (mget (mget (vs/getelem entries 0) "trace") "fetchdef")]
                      (t/is-true (and (string? sent) (str/includes? sent field)) "the transport was handed the field")
                      (doseq [out [entries @seen]]
                        (let [text (pr-str out)]
                          (t/is-true (str/includes? text "fetchdef") "the trace was rendered")
                          (t/is-true (not (str/includes? text field)) "a field under a sensitive name never leaves")))
                      (t/is-eq (mget fetchdef "bodySize") (count sent) "the size of the body sent")
                      (t/is-eq (mget fetchdef "body") nil "no body in the fetch definition")))))

    ;; ---- audit ----
    (check "audit-a-max-of-zero-or-below-keeps-nothing" "audit"
           (fn [] (doseq [bound [0 -1]]
                    (let [sunk (atom 0)
                          h (make-harness [(fspec "audit" "max" bound "sink" (fn [_r] (swap! sunk inc)))])]
                      (h-op h)
                      (h-op h :opname "list")
                      (t/is-eq [(vs/size (mget (h-track h "_audit") "records")) @sunk] [0 2] (str "max " bound))))))
    (check "audit-one-record-per-op" "audit"
           (fn [] (when (present? "netsim")
                    (let [sink (atom [])
                          h (make-harness [(fspec "netsim" "failTimes" 1 "failStatus" 500)
                                           (fspec "audit" "actor" "svc" "sink" (fn [r] (swap! sink conj r)) "max" 5)])]
                      (h-op h :opname "remove" :path "/w/1")
                      (h-op h :ctrl (vs/jm "actor" "per-call"))
                      (let [recs (mget (h-track h "_audit") "records")]
                        (t/is-eq (vs/size recs) 2 "2 recs")
                        (t/is-eq (mget (vs/getelem recs 0) "outcome") "error" "error")
                        (t/is-eq (mget (vs/getelem recs 0) "actor") "svc" "svc")
                        (t/is-eq (mget (vs/getelem recs 1) "actor") "per-call" "per-call")
                        (t/is-eq (mget (vs/getelem recs 1) "outcome") "ok" "ok")
                        (t/is-eq (count @sink) 2 "sink 2"))))))
    (check "audit-default-actor-clock" "audit"
           (fn [] (let [h (make-harness [(fspec "audit" "now" (fn [] 42))])]
                    (h-op h)
                    (let [rec (vs/getelem (mget (h-track h "_audit") "records") 0)]
                      (t/is-eq (mget rec "actor") "anonymous" "anon")
                      (t/is-eq (mget rec "ts") 42 "ts")))))
    (check "audit-bounds-records" "audit"
           (fn [] (let [h (make-harness [(fspec "audit" "max" 2)])]
                    (h-op h) (h-op h) (h-op h)
                    (let [recs (mget (h-track h "_audit") "records")]
                      (t/is-eq (vs/size recs) 2 "2")
                      (t/is-eq (mget (vs/getelem recs 0) "seq") 2 "seq 2")
                      (t/is-eq (mget (vs/getelem recs 1) "seq") 3 "seq 3")))))
    ;; Half the calls fail, so each reaches PreDone and then PreUnexpected.
    (check "audit-keeps-nothing-of-a-finished-call" "audit"
           (fn [] (when (present? "netsim")
                    (let [h (make-harness [(fspec "netsim" "failEvery" 2 "failStatus" 500) (fspec "audit")])
                          calls (mapv (fn [i] (get (h-op h :path (str "/w/" i)) "ctx")) (range 20))
                          called (set calls)
                          held (reduce + (map (fn [v] (cond (map? v) (count (filter called (keys v)))
                                                            (coll? v) (count (filter called v))
                                                            :else 0))
                                              (vals @(h-feature h "audit"))))]
                      (t/is-eq (vs/size (mget (h-track h "_audit") "records")) 20 "one record per call")
                      (t/is-eq held 0 (str "the feature still holds " held " of 20 finished calls"))
                      (t/is-true (every? #(true? (core/out-get % "audit_seen")) calls) "each call's context carries the mark")))))

    ;; ---- one call, one id ----
    (check "telemetry-debug-audit-one-call-context-id" "telemetry"
           (fn [] (when (and (feature-present? "debug") (feature-present? "audit"))
                    (let [h (make-harness [(fspec "telemetry") (fspec "debug") (fspec "audit")])
                          ids (fn [recs] (mapv (fn [rec] (mget rec "correlationId")) recs))]
                      (h-op h)
                      (h-op h :opname "list")
                      (let [calls (ids (mget (h-track h "_audit") "records"))]
                        (t/is-eq (count calls) 2 "one audit record per call")
                        (t/is-true (every? (fn [id] (and (string? id) (not= "" id))) calls) (pr-str calls))
                        (t/is-true (not= (nth calls 0) (nth calls 1)) "a different id per call")
                        (t/is-eq (ids (mget (h-track h "_telemetry") "spans")) calls "span ids")
                        (t/is-eq (ids (mget (h-track h "_debug") "entries")) calls "debug entry ids"))))))

    ;; ---- clienttrack ----
    (check "clienttrack-stable-id-unique-req" "clienttrack"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "clienttrack" "clientName" "Acme" "clientVersion" "2.0.0")] :server server)]
                    (h-ready h) (h-op h) (h-op h)
                    (let [h0 (mget (vs/getprop (nth @calls 0) "fetchdef") "headers")
                          h1 (mget (vs/getprop (nth @calls 1) "fetchdef") "headers")]
                      (t/is-eq (mget h0 "User-Agent") "Acme/2.0.0" "UA")
                      (t/is-eq (mget h0 "X-Client-Id") (mget h1 "X-Client-Id") "same client id")
                      (t/is-true (not= (mget h0 "X-Request-Id") (mget h1 "X-Request-Id")) "diff req id")
                      (t/is-eq (mget (h-track h "_clienttrack") "requests") 2 "2 requests")))))
    (check "clienttrack-does-not-clobber-ua" "clienttrack"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "clienttrack")] :server server)]
                    (h-ready h)
                    (h-op h :headers (vs/jm "User-Agent" "mine"))
                    (t/is-eq (mget (vs/getprop (vs/getprop (nth @calls 0) "fetchdef") "headers") "User-Agent") "mine" "kept"))))
    (check "clienttrack-injected-idgen-session" "clienttrack"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "clienttrack" "sessionId" "S1" "idgen" (fn [k] (str k "-1")))] :server server)]
                    (h-ready h) (h-op h)
                    (let [hh (mget (vs/getprop (nth @calls 0) "fetchdef") "headers")]
                      (t/is-eq (mget hh "X-Client-Id") "S1" "session")
                      (t/is-eq (mget hh "X-Request-Id") "request-1" "req id")))))
    (check "clienttrack-lazy-session" "clienttrack"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "clienttrack")] :server server)]
                    (h-op h)
                    (t/is-some (mget (vs/getprop (vs/getprop (nth @calls 0) "fetchdef") "headers") "X-Client-Id") "lazy session"))))

    ;; ---- paging ----
    (doseq [c paging-cases]
      (check (str "paging-follows-what-the-config-says: " (get c "name")) "paging"
             (fn [] (let [answers (get c "answers" [c])
                          pages (count answers)
                          [server calls] (recording-server
                                          (fn [n _fd]
                                            (let [answer (nth answers (dec (min n pages)))]
                                              [(make-response 200 (node (get answer "res")) (node (get answer "headers"))) nil])))
                          h (make-harness [{"name" "paging" "options" (node (get c "options" {}))}] :server server)
                          paging (vs/jm)]
                      (doseq [[n path] (map-indexed vector (get c "urls"))]
                        (let [point (paging-point c)]
                          (h-op h :opname "list" :method (mget point "method") :path "/w" :point point
                                :body (node (get c "body")) :ctrl (vs/jm "paging" paging)))
                        (t/is-eq (str (vs/getprop (nth @calls n) "url")) (str "http://api.test" path) "url")
                        (when-let [body (get-in c ["bodies" n])]
                          (t/is-deep (core/json-parse (mget (vs/getprop (nth @calls n) "fetchdef") "body")) (node body) "body"))
                        (when (< (inc n) pages) (t/is-eq (mget paging "hasMore") true "another page"))
                        (when (= (inc n) pages)
                          (doseq [[k want] (get c "paging")] (t/is-eq (mget paging k) want k))))))))
    (check "paging-stamps-and-reads-headers" "paging"
           (fn [] (let [[server calls] (recording-server
                                        (fn [_n _fd] [(make-response 200 (vs/jm "items" (vs/jt 1 2))
                                                                     (vs/jm "x-next-page" "2" "x-total-count" "5" "link" "</w?page=2>; rel=\"next\"")) nil]))
                        h (make-harness [(fspec "paging" "limit" 2)] :server server)
                        res (h-op h :opname "list" :path "/w" :point (numbered))]
                    (t/is-true (boolean (re-find #"[?&]page=1(&|$)" (str (vs/getprop (nth @calls 0) "url")))) "page=1")
                    (t/is-true (boolean (re-find #"[?&]limit=2(&|$)" (str (vs/getprop (nth @calls 0) "url")))) "limit=2")
                    (let [paging (core/oget (get res "result") :paging)]
                      (t/is-eq (mget paging "nextPage") 2 "nextPage")
                      (t/is-eq (mget paging "totalCount") 5 "totalCount")
                      (t/is-eq (mget paging "next") "/w?page=2" "next")
                      (t/is-eq (mget paging "hasMore") true "hasMore")))))
    (check "paging-body-cursor-and-explicit" "paging"
           (fn [] (let [[server calls] (recording-server
                                        (fn [_n _fd] [(make-response 200 (vs/jm "nextCursor" "abc" "hasMore" true) nil) nil]))
                        h (make-harness [(fspec "paging")] :server server)
                        res (h-op h :opname "list" :path "/w" :ctrl (vs/jm "paging" (vs/jm "cursor" "xyz")))]
                    (t/is-true (boolean (re-find #"[?&]cursor=xyz(&|$)" (str (vs/getprop (nth @calls 0) "url")))) "cursor=xyz")
                    (t/is-eq (mget (core/oget (get res "result") :paging) "cursor") "abc" "cursor abc")
                    (t/is-eq (mget (core/oget (get res "result") :paging) "hasMore") true "hasMore"))))
    (check "paging-body-next-is-sent-as-the-cursor" "paging"
           (fn [] (let [[urls paging] (paging-walk (fn [n] (make-response 200 (vs/jm "next" (get ["c3" "c6"] (dec n))) nil)))]
                    (t/is-deep urls ["http://api.test/w?page=1" "http://api.test/w?cursor=c3"
                                     "http://api.test/w?cursor=c6"] "requests")
                    (t/is-eq (mget paging "hasMore") false "hasMore"))))
    (check "paging-body-next-url-is-the-next-request" "paging"
           (fn [] (let [[urls paging] (paging-walk
                                       (fn [n] (make-response 200 (vs/jm "next" (get ["http://api.test/v2/w?cursor=c%2F3&limit=3"
                                                                                       "/v2/w?cursor=c6"] (dec n))) nil)))]
                    (t/is-deep urls ["http://api.test/w?page=1" "http://api.test/v2/w?cursor=c%2F3&limit=3"
                                     "http://api.test/v2/w?cursor=c6"] "requests")
                    (t/is-eq (mget paging "hasMore") false "hasMore"))))
    (check "paging-link-next-url-is-the-next-request" "paging"
           (fn [] (let [links ["<http://api.test/w?after=b3>; rel=\"next\"" "</w?after=b6>; rel=\"next\""]
                        [urls paging] (paging-walk
                                       (fn [n] (make-response 200 (vs/jt)
                                                              (when-let [l (get links (dec n))] (vs/jm "link" l)))))]
                    (t/is-deep urls ["http://api.test/w?page=1" "http://api.test/w?after=b3"
                                     "http://api.test/w?after=b6"] "requests")
                    (t/is-eq (mget paging "hasMore") false "hasMore"))))
    (check "paging-query-only-link-keeps-the-path" "paging"
           (fn [] (let [links ["</v1/items?page=2>; rel=\"next\"" "<?page=3>; rel=\"next\""]
                        [urls _] (paging-walk
                                  (fn [n] (make-response 200 (vs/jt)
                                                         (when-let [l (get links (dec n))] (vs/jm "link" l)))))]
                    (t/is-deep urls ["http://api.test/w?page=1" "http://api.test/v1/items?page=2"
                                     "http://api.test/v1/items?page=3"] "requests"))))
    (check "paging-path-relative-link-resolves-against-the-request" "paging"
           (fn [] (let [links ["</v1/items?page=2>; rel=\"next\"" "<more?page=3>; rel=\"next\""]
                        [urls _] (paging-walk
                                  (fn [n] (make-response 200 (vs/jt)
                                                         (when-let [l (get links (dec n))] (vs/jm "link" l)))))]
                    (t/is-deep urls ["http://api.test/w?page=1" "http://api.test/v1/items?page=2"
                                     "http://api.test/v1/more?page=3"] "requests"))))
    (check "paging-foreign-link-ends-the-walk" "paging"
           (fn [] (let [[urls paging] (paging-walk
                                       (fn [_n] (make-response 200 (vs/jt)
                                                              (vs/jm "link" "<https://elsewhere.test/w?after=b3>; rel=\"next\""))))]
                    (t/is-deep urls ["http://api.test/w?page=1"] "one request")
                    (t/is-eq (mget paging "hasMore") false "hasMore")
                    (t/is-eq (mget paging "foreign") "https://elsewhere.test/w?after=b3" "foreign"))))
    (check "paging-cursor-mode-sends-a-slash-cursor" "paging"
           (fn [] (let [[urls paging] (paging-walk
                                       (fn [n] (make-response 200 (vs/jm "next" (get ["/c3"] (dec n))) nil))
                                       "next" "cursor")]
                    (t/is-deep urls ["http://api.test/w?page=1" "http://api.test/w?cursor=%2Fc3"] "requests")
                    (t/is-eq (mget paging "hasMore") false "hasMore"))))
    (check "paging-non-list-not-paged" "paging"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "paging")] :server server)
                        res (h-op h :path "/w/1" :point (numbered))]
                    (t/is-false (boolean (re-find #"[?&]page=" (str (vs/getprop (nth @calls 0) "url")))) "no page")
                    (t/is-nil (core/oget (get res "result") :paging) "no paging"))))

    ;; ---- streaming ----
    (check "streaming-streams-items" "streaming"
           (fn [] (let [c (make-clock)
                        [server _calls] (recording-server (fn [_n _fd] [(make-response 200 (vs/jt "a" "b" "c") nil) nil]))
                        h (make-harness [(fspec "streaming" "chunkDelay" 5 "sleep" (clock-sleeper c))] :server server)
                        res (h-op h :opname "list" :path "/w")]
                    (t/is-eq (core/oget (get res "result") :streaming) true "streaming")
                    (let [seen ((core/oget (get res "result") :stream))]
                      (t/is-deep (vec seen) ["a" "b" "c"] "items")
                      (t/is-eq @c 15 "delay")
                      (t/is-eq (mget (h-track h "_streaming") "opened") 1 "opened")))))
    (check "streaming-batches-chunk-size" "streaming"
           (fn [] (let [[server _calls] (recording-server (fn [_n _fd] [(make-response 200 (vs/jt 1 2 3 4 5) nil) nil]))
                        h (make-harness [(fspec "streaming" "chunkSize" 2)] :server server)
                        res (h-op h :opname "list" :path "/w")]
                    (t/is-deep (mapv vec ((core/oget (get res "result") :stream))) [[1 2] [3 4] [5]] "batches"))))
    (check "streaming-failed-result-is-not-streamed" "streaming"
           (fn [] (let [[server _calls] (recording-server (fn [_n _fd] [(make-response 503 (vs/jt) nil) nil]))
                        h (make-harness [(fspec "streaming")] :server server)
                        res (h-op h :opname "list" :path "/w")]
                    (t/is-eq (get res "ok") false "failed")
                    (t/is-nil (core/oget (get res "result") :stream) "no stream on a failed result"))))
    (check "streaming-empty-list-streams-nothing" "streaming"
           (fn [] (let [[server _calls] (recording-server (fn [_n _fd] [(make-response 200 (vs/jt) nil) nil]))
                        h (make-harness [(fspec "streaming")] :server server)
                        res (h-op h :opname "list" :path "/w")]
                    (t/is-deep (vec ((core/oget (get res "result") :stream))) [] "nothing streamed"))))
    (check "streaming-non-list-not-streamed" "streaming"
           (fn [] (let [h (make-harness [(fspec "streaming")])
                        res (h-op h)]
                    (t/is-nil (core/oget (get res "result") :streaming) "not streamed"))))

    ;; ---- proxy ----
    (check "proxy-routes-and-agent" "proxy"
           (fn [] (let [[server calls] (recording-server nil)
                        agent-url (atom nil)
                        h (make-harness [(fspec "proxy" "url" "http://proxy:8080"
                                                "agent" (fn [u _t] (reset! agent-url u) (vs/jm "a" 1)))] :server server)]
                    (h-op h)
                    (t/is-eq (mget (vs/getprop (nth @calls 0) "fetchdef") "proxy") "http://proxy:8080" "proxy")
                    (t/is-deep (mget (vs/getprop (nth @calls 0) "fetchdef") "dispatcher") (vs/jm "a" 1) "dispatcher")
                    (t/is-eq @agent-url "http://proxy:8080" "agent url")
                    (t/is-eq (mget (h-track h "_proxy") "routed") 1 "routed"))))
    (check "proxy-bypasses-no-proxy" "proxy"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "proxy" "url" "http://proxy:8080" "noProxy" (vs/jt "api.test"))]
                                        :server server :base "http://api.test")]
                    (h-op h)
                    (t/is-nil (mget (vs/getprop (nth @calls 0) "fetchdef") "proxy") "bypassed"))))
    (check "proxy-inactive-or-no-url-noop" "proxy"
           (fn [] (let [[server calls] (recording-server nil)
                        h (make-harness [(fspec "proxy" "active" false)] :server server)]
                    (h-op h)
                    (t/is-nil (mget (vs/getprop (nth @calls 0) "fetchdef") "proxy") "no proxy inactive")
                    (let [[server2 calls2] (recording-server nil)
                          h2 (make-harness [(fspec "proxy")] :server server2)]
                      (h-op h2)
                      (t/is-nil (mget (vs/getprop (nth @calls2 0) "fetchdef") "proxy") "no proxy no url")))))
    (check "proxy-from-env-fills-an-empty-option" "proxy"
           (fn [] (t/is-eq (proxy-env-child) "[nil \"http://env-proxy:8080\"]" "noProxy empty, then listed")))
    (check "proxy-an-empty-url-is-no-url" "proxy"
           (fn [] (t/is-nil (routed-through "url" "" "noProxy" (vs/jt)) "no proxy")))

    ;; ---- composition ----
    (check "cache-plus-netsim-hit-skips-failure" "cache"
           (fn [] (when (present? "netsim")
                    (let [h (make-harness [(fspec "netsim" "failEvery" 2) (fspec "cache" "ttl" 10000)])]
                      (t/is-eq (get (h-op h :path "/w") "ok") true "1")
                      (t/is-eq (get (h-op h :path "/w") "ok") true "2 (cache hit)")
                      (t/is-eq (mget (h-track h "_netsim") "calls") 1 "1 netsim call")))))

    (origin-checks check)
    (file-transfer-checks check)
    nil))
