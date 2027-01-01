
import { KIT, getModelPath, nom } from '@voxgig/apidef'

import {
  cmp,
  Content,
  buildIdNames,
  each,
  entityRecordIdField,
  entitySlots, linkedSlotOptions,
  fileContentDigest,
  flowSteps,
  leftWrites,
  invalidRequest,
  opReachable,
  opReadsRecord,
} from '@voxgig/sdkgen'
import { clojureAccessor } from './Language_clojure'


// The entity's active file flow, or nil. An upload session has none: its
// bytes move through send.
function fileFlowOf(model: any, entity: any): any {
  const flow = getModelPath(model, `main.${KIT}.flow.File${nom(entity, 'Name')}Flow`, { required: false })
  return null != flow && true === flow.active && 'file' === flow.kind &&
    (null == entity.session || false === entity.session.active) ? flow : undefined
}


// Whether a plain create sends the entity's own file, for which test mode asks
// that the record be there.
function createsFile(entity: any, slots: any[]): boolean {
  return slots.some((slot: any) => '' === slot.name) &&
    each(entity.op?.create?.points || [])
      .some((pt: any) => null == pt.q?.['$action'] && true === pt.rb?.binary)
}


const TestEntity = cmp(function TestEntity(props: any) {
  const e = props.entity

  // Each smoke call passes only what it shows, so a bare call must reach a
  // route: a name for create, nothing for list.
  const hasCreate = opReadsRecord(e.op?.create, ['name']) && !createsFile(e, entitySlots(e, linkedSlotOptions(props.ctx$.model, props.target)))
  const hasList = opReachable(e.op?.list, [])

  // Accessor existence.
  Content(`  (t/run-check rec "gen-exists-${e.name}"
    (fn [] (let [sdk (api/test-sdk nil nil)]
             (t/is-true (some? (api/${clojureAccessor(e.name)} sdk nil)) "${e.name} accessor present"))))
`)

  // create+list smoke run through the mock transport.
  if (hasCreate || hasList) {
    Content(`  (t/run-check rec "gen-smoke-${e.name}"
    (fn [] (let [sdk (api/test-sdk nil nil)
                 ent (api/${clojureAccessor(e.name)} sdk nil)]
`)
    if (hasCreate) {
      Content(`             (let [res (e-${e.name}/create ent (vs/jm "name" "smoke") nil)
                   rec (if (map? res) ((:data-get res)) res)]
               ;; create resolves to the ENTITY; the record is data-get.
               (t/is-true (vs/ismap rec) "create resolves to an entity carrying a record")
               (t/is-true (some? (vs/getprop rec "id")) "created record has an id"))
`)
    }
    if (hasList) {
      Content(`             (let [items (e-${e.name}/list ent (vs/jm) nil)]
               ;; list resolves to one entity per record.
               (t/is-true (sequential? items) "list returns a sequential collection"))
`)
    }
    Content(`             )))
`)
  }

  if (hasList) {
    Content(`  (t/run-check rec "gen-list-${e.name}"
    (fn [] (let [seed (vs/jm "${e.name}" (vs/jm "L1" (vs/jm "id" "L1" "name" "a")
                                                "L2" (vs/jm "id" "L2" "name" "b")))
                 items (e-${e.name}/list (api/${clojureAccessor(e.name)} (api/test-sdk (vs/jm "entity" seed) nil) nil)
                                         (vs/jm) nil)]
             ;; list resolves to one entity per record; data-get reads the record.
             (t/is-eq (count items) 2 "list answers each seeded record")
             (t/is-true (every? (fn [item] (and (map? item) (vs/ismap ((:data-get item))))) items)
                        "each listed item is an entity carrying its record"))))
  (t/run-check rec "gen-stream-${e.name}"
    (fn [] (let [seed (vs/jm "${e.name}" (vs/jm "S1" (vs/jm "id" "S1" "name" "a")
                                                "S2" (vs/jm "id" "S2" "name" "b")
                                                "S3" (vs/jm "id" "S3" "name" "c")))]
             ;; Fallback (no streaming feature): materialised items.
             (let [sdk (api/test-sdk (vs/jm "entity" seed) nil)
                   items (vec (e-${e.name}/stream (api/${clojureAccessor(e.name)} sdk nil) "list" (vs/jm) nil))]
               (t/is-eq (count items) 3 "stream fallback yields materialised items")
               (t/is-true (vs/ismap (first items)) "stream yields bare record maps"))
             ;; signal cancels iteration between yields.
             (let [sdk (api/test-sdk (vs/jm "entity" seed) nil)
                   n (atom 0) sig (fn [] (>= (swap! n inc) 2))
                   items (vec (e-${e.name}/stream (api/${clojureAccessor(e.name)} sdk nil) "list" (vs/jm) (vs/jm "signal" sig)))]
               (t/is-eq (count items) 1 "stream signal stops after first yield"))
             ;; Streaming feature active: yields from the streaming iterator.
             (when (vs/getpath (config/shared-config) "feature.streaming")
               (let [ssdk (api/test-sdk (vs/jm "entity" seed) (t/at-path (vs/jm "feature" (vs/jm "streaming" (vs/jm "active" true)))))]
                 (t/is-eq (count (vec (e-${e.name}/stream (api/${clojureAccessor(e.name)} ssdk nil) "list" (vs/jm) nil))) 3
                          "stream (streaming active) yields all items"))
               (let [csdk (api/test-sdk (vs/jm "entity" seed) (t/at-path (vs/jm "feature" (vs/jm "streaming" (vs/jm "active" true "chunk" (vs/jm "size" 2))))))
                     batches (vec (e-${e.name}/stream (api/${clojureAccessor(e.name)} csdk nil) "list" (vs/jm) nil))]
                 (t/is-eq (count batches) 2 "stream chunk.size groups items into 2 batches"))))))
`)

    // Failure paths: the stream, the caller's ctrl, and a throwing hook.
    Content(`  (t/run-check rec "gen-stream-error-${e.name}"
    (fn [] (let [offline (vs/jm "net" (vs/jm "offline" true))
                 err (try (vec (e-${e.name}/stream (api/${clojureAccessor(e.name)} (api/test-sdk offline nil) nil) "list" (vs/jm) nil)) nil
                          (catch Throwable e e))]
             (t/is-true (and (some? err) (.contains (str (.getMessage ^Throwable err)) "offline"))
                        "the transport failure raises from the stream")
             (t/is-eq (count (vec (e-${e.name}/stream (api/${clojureAccessor(e.name)} (api/test-sdk offline nil) nil) "list" (vs/jm)
                                                 (vs/jm "ctrl" (vs/jm "throw" false)))))
                      0 "throw false ends the stream quietly")
             (when (vs/getpath (config/shared-config) "feature.rbac")
               (let [denied (api/test-sdk nil (t/at-path (vs/jm "feature" (vs/jm "rbac" (vs/jm "active" true "rules" (vs/jm "${e.name}.list" "nobody"))))))]
                 (t/is-throws (fn [] (vec (e-${e.name}/stream (api/${clojureAccessor(e.name)} denied nil) "list" (vs/jm) nil)))
                              "rbac_denied" "the rbac denial raises from the stream"))))))
  (t/run-check rec "gen-stream-ctrl-${e.name}"
    (fn [] (let [explain (vs/jm)
                 ctrl (vs/jm "explain" explain)]
             (vec (e-${e.name}/stream (api/${clojureAccessor(e.name)} (api/test-sdk nil nil) nil) "list" (vs/jm) (vs/jm "ctrl" ctrl)))
             (t/is-eq (vec (vs/keysof ctrl)) ["explain"] "the stream changed the caller's ctrl")
             (t/is-true (identical? explain (vs/getprop ctrl "explain")) "the caller's explain record is not its own")
             (t/is-true (pos? (count (vs/keysof explain))) "the caller's explain record was not filled"))))
  (t/run-check rec "gen-unexpected-${e.name}"
    (fn [] (let [seen (atom 0)
                 hook (atom {:name "failhook" :active true :version "0.0.1" :_options nil
                             "init" (fn [_ctx _opts] nil)
                             "PreSpec" (fn [_ctx] (throw (RuntimeException. "${e.name} hook failed")))
                             "PreUnexpected" (fn [_ctx] (swap! seen inc))})
                 ent (api/${clojureAccessor(e.name)} (t/extended-client (vs/jm "feature" (vs/jm "test" (vs/jm "active" true)) "extend" [hook])) nil)
                 err (try (e-${e.name}/list ent (vs/jm) nil) nil (catch Throwable e e))]
             (t/is-true (and (some? err) (.contains (str (.getMessage ^Throwable err)) "hook failed"))
                        "the hook's failure is raised")
             (t/is-true (pos? @seen) "PreUnexpected did not fire")
             (let [fired @seen]
               (t/is-nil (e-${e.name}/list ent (vs/jm) (vs/jm "throw" false)) "throw false should resolve to nothing")
               (t/is-true (> @seen fired) "PreUnexpected did not fire under throw false")))))
`)
  }

  const fileflow = fileFlowOf(props.ctx$.model, e)
  if (null != fileflow) {
    Content(fileFlowCheck(e, fileflow, `${props.ctx$.stdrep.SDKREL}/.sdk/test/entity/${e.name}/${nom(e, 'Name')}TestData.json`))
  }

  const bad = invalidRequest(e)
  if (null != bad) {
    const args = Object.entries(bad.args)
      .map(([k, v]) => JSON.stringify(k) + ' ' + JSON.stringify(v)).join(' ')
    Content(`  (t/run-check rec "gen-validate-${e.name}"
    (fn [] (when (vs/getpath (config/shared-config) "feature.validate")
             (let [client (api/test-sdk nil (t/at-path (vs/jm "feature" (vs/jm "validate" (vs/jm "active" true)))))]
               (t/is-throws (fn [] (e-${e.name}/${bad.op} (api/${clojureAccessor(e.name)} client nil) (vs/jm ${args}) nil))
                            "validate_failed" "validate refuses an invalid request")))))
`)
  }
})


// The entity's file flow, as one check named `gen-file-<entity>` among the
// generated checks: this target's entity tests are checks in one runner
// against the mock, not a test per flow with a live switch, so the flow runs
// offline only and each text step, which the mock does not keep, is left to
// a live run. A write that is switched off is named.
function fileFlowCheck(entity: any, flow: any, fixture: string): string {
  const e = 'e-' + entity.name
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const created = steps.some((step: any) => 'create' === step.o)
  const idfield = JSON.stringify(entityRecordIdField(entity))
  const idmap = buildIdNames(entity, flow).map((n: string) => JSON.stringify(n) + ' ' + JSON.stringify(n.toUpperCase()))
  const ex = (v: any) => JSON.stringify(v)
  const content = (file: any) => `(fc/content ${ex(file.content)} ${Number(file.size)} ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ? `(binary/bytes ${content(file)})` : content(file)
  const handle = (file: any, m: string) => '' === (file.action ?? '') ?
    `(${e}/binary (at ${m}))` : `(${e}/binary (at ${m}) ${ex(file.action)})`

  const lines: string[] = []
  steps.forEach((step: any, index: number) => {
    const files: any[] = step.f || []
    const m = 'm' + index
    const pairs = Object.entries(step.m || {}).filter(([k]) => !k.endsWith('$'))
      .map(([k, v]) => '[' + ex(k) + ' ' + ('id' === k && created ? `(vs/getprop record ${idfield})` :
        '*' === v ? ex(v) : `(or (get idmap ${ex(v)}) (get idmap ${ex(k)}))`) + ']')
    const body: string[] = []

    if ('create' === step.o) {
      body.push(`(let [data (vs/clone (or (vs/getpath fixture ${ex('new.' + entity.name + '.' + (step.i?.ref ?? entity.name + '_ref01'))}) (vs/jm)))]`,
        `  (doseq [[k v] ${m}] (.put ^java.util.Map data k v))`)
      for (const file of files) {
        body.push(`  (.put ^java.util.Map data ${ex('field' === file.via ? file.field : '$body')} ${source(file)})`)
        if ('' !== (file.action ?? '')) body.push(`  (.put ^java.util.Map data "$action" ${ex(file.action)})`)
      }
      body.push(`  (let [made ((:data-get (${e}/create (at []) data nil)))]`,
        `    (doseq [k (vs/keysof made)] (.put ^java.util.Map record k (vs/getprop made k))))`,
        `  (t/is-some (vs/getprop record ${idfield}) "the created record's identity")`,
        '  (swap! own conj (vs/getprop record "id"))',
        `  (swap! moved + ${files.length}))`)
    }
    else if ('remove' === step.o) {
      body.push(`(${e}/remove (at ${m}) (apply vs/jm (mapcat identity ${m})) nil)`)
    }
    else {
      for (const file of files) {
        if ('text' === file.content || ('get' === file.dir && 'slot' !== file.via)) {
          body.push('(swap! offline inc)')
          continue
        }
        if ('put' === file.dir && 'slot' === file.via) {
          body.push(`(handle/put ${handle(file, m)} ${source(file)})`)
        }
        else if ('put' === file.dir) {
          const key = 'field' === file.via ? file.field : '$body'
          const select = '' === (file.action ?? '') ? '' : ` "$action" ${ex(file.action)}`
          body.push(`(${e}/${step.o} (at ${m}) (apply vs/jm (concat (mapcat identity ${m}) [${ex(key)} ${source(file)}${select}])) nil)`)
        }
        else if (null == file.size) {
          body.push(`(seed ${true === file.first ? '[]' : m} ${ex(file.action ?? '')})`,
            `(t/is-true (pos? (alength ^bytes (handle/bytes ${handle(file, m)}))) "content arrives")`)
        }
        else {
          body.push(`(let [got (handle/bytes ${handle(file, m)})]`,
            `  (t/is-true (java.util.Arrays/equals ^bytes got ^bytes ${content(file)}) "the content read back")`,
            `  (t/is-eq (sha256 got) ${ex(fileContentDigest(file.content, file.size, file.seed))} "the model's digest"))`)
        }
        body.push('(swap! moved inc)')
      }
    }

    lines.push(`
             ;; ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}
             (let [${m} [${pairs.join(' ')}]]
${body.map((line) => '               ' + line).join('\n')})`)
  })

  // The fixture is a full project's: an SDK generated on its own has none,
  // and its runner runs every check.
  return `  (t/run-check rec "gen-file-${entity.name}"
    (fn [] (if-not (.exists (java.io.File. ${ex(fixture)}))
           (println "skip: no test data for this entity in this project: ${entity.name}")
           (let [fixture (core/json-parse (slurp ${ex(fixture)}))
                 ;; Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
                 sdk (api/test-sdk (vs/jm "entity" (or (vs/getprop fixture "existing") (vs/jm)))
                                   (t/at-path (vs/jm "feature" (vs/jm "rbac" (vs/jm "permissions" (vs/jt "*"))
                                                                      "validate" (vs/jm "active" false)))))
                 idmap {${idmap.join(' ')}}
                 record (vs/jm)
                 own (atom [])
                 moved (atom 0)
                 offline (atom 0)
                 ;; Each step addresses its record afresh: a read of text replaces an entity's data.
                 at (fn [pairs]
                      (let [ent (api/${clojureAccessor(entity.name)} sdk nil)
                            data (vs/clone record)]
                        (doseq [[k v] pairs] (.put ^java.util.Map data k v))
                        ((:data-set ent) data)
                        ((:match-set ent) (apply vs/jm (mapcat identity pairs)))
                        ent))
                 ;; The model's digest of what a read must return, independent of fc/content.
                 sha256 (fn [^bytes data]
                          (apply str (map #(format "%02x" (bit-and % 0xff))
                                          (.digest (java.security.MessageDigest/getInstance "SHA-256") data))))
                 ;; A read of content the flow did not write reads what the mock is seeded
                 ;; with, under the record it names, or with no id under each there is.
                 seed (fn [pairs slot]
                        (let [f (some #(when (= "test" (core/feature-get-name %)) %) @(core/client-features sdk))
                              id (second (first (filter #(= "id" (first %)) pairs)))
                              ids (if (some? id) [id]
                                    (concat (vs/keysof (vs/getpath fixture ${ex('existing.' + entity.name)})) @own))]
                          ((get @f "seed-slots")
                           (vs/jm ${ex(entity.name)}
                                  (apply vs/jm (mapcat (fn [each]
                                                         [(str each) (vs/jm (if (= "" slot) "$body" slot)
                                                                            (fc/content "bytes" 64 0))])
                                                       ids))))))]
${lines.join('\n')}
${leftWrites(flow).map((text) => `             (println ${ex('file: ' + flow.name + ' ' + text)})\n`).join('')}             (println (str "file: ${flow.name} moved " @moved " transfer(s), " @offline " left to a live run"))))))
`
}


export {
  TestEntity,
  fileFlowOf,
}
