
import {
  KIT,
  Model,
  ModelEntity,
  nom,
  depluralize,
} from '@voxgig/apidef'

import {
  Content,
  File,
  cmp,
  snakify,
  isAuthActive,
  pointParts,
  pointSlash,
  pointPlaceholders,
  liveStrict,
  liveStrictNote,
  pointIsGraphql,
  graphqlDirectSkip,
  liveExampleIds,
  directPoint,
  liveQueryExamples,
  liveEntity,
  liveDirectGetOnly, liveExcludedLines, liveExcludedSummary, LIVE_GETONLY_ENV,
  liveDirectDiscovery,
  fact,
  stringLiteral,
} from '@voxgig/sdkgen'


import { rustVarName } from './utility_rust'

import { LANG } from './Language_rust'


const lit = (text: any): string => stringLiteral(LANG, String(text))

function rawLit(text: string): string {
  let fence = '##'
  while (text.includes('"' + fence)) fence += '#'
  return `r${fence}"${text}"${fence}`
}


// Blocked without the ids its request needs, rather than sent without them.
// A GET-only live run excludes a test needing an id that only a write gives.
function getOnlyKeysBlock(model: any, entity: any, test: string, keys: string[]): string {
  return liveDirectGetOnly(model, entity, test, keys).map((miss) =>
    `    if setup.live && std::env::var(${lit(LIVE_GETONLY_ENV)}).map(|v| v == "TRUE").unwrap_or(false)
        && getp(&setup.idmap, ${lit(miss.key)}).is_noval() {
        println!("{}", ${lit(liveExcludedLines({ excluded: [miss] })[0])});
        eprintln!("skip: {}", ${lit(liveExcludedSummary({ excluded: [miss] }))});
        return;
    }
`).join('')
}


function liveKeysBlock(keys: string[], entidEnvVar: string): string {
  return 0 === keys.length ? '' : `    if setup.live {
        for live_key in [${keys.map((k) => lit(k)).join(', ')}] {
            if getp(&setup.idmap, live_key).is_noval() {
                live_miss(LIVE_STRICT, &format!("Live test blocked: needs {} via ${entidEnvVar}", live_key));
                return;
            }
        }
    }
`
}


// Replace raw OpenAPI parameter names in path parts with model parameter
// names (twin of TestDirect_go's normalizePathParams).
function normalizePathParams(
  parts: string[],
  params: any[],
  rename?: Record<string, string>
): string {
  return parts.map((part: string) => {
    return part.replace(/\{([^}]+)\}/g, (match: string, rawName: string) => {
      const snaked = snakify(rawName)
      const depluralized = depluralize(snaked)
      const param = params.find((p: any) =>
          p.n === snaked || p.n === depluralized) ||
        params.find((p: any) =>
          p.or === snaked || p.or === depluralized)
      if (param) return '{' + param.n + '}'

      if (rename) {
        for (const [origCamel, renamedTo] of Object.entries(rename)) {
          if (renamedTo === rawName) {
            const origSnaked = snakify(origCamel)
            const origDepluralized = depluralize(origSnaked)
            const renamedParam = params.find(
              (p: any) => p.or === origSnaked || p.n === origSnaked ||
                p.or === origDepluralized || p.n === origDepluralized
            )
            if (renamedParam) return '{' + renamedParam.n + '}'
          }
        }
      }

      return match
    })
  }).join('/')
}


const TestDirect = cmp(function TestDirect(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)
  const rustcrate: string = props.rustcrate

  const ENVVAR = fact(model.main[KIT], 'env')

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n        (${lit(ENVVAR.apikey)}, Value::str("")),${authSecret ? `\n        (${lit(ENVVAR.secret)}, Value::str("")),` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `credential(getp(&env, ${lit(ENVVAR.apikey)}), ${authSecret ? `getp(&env, ${lit(ENVVAR.secret)})` : 'Value::Noval'}, None)`
    : ''

  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n        (${lit(ENVVAR.server[v.name])}, Value::str(${lit(v.dflt)})),`).join('')
  const serverLiveEntry = 0 === svars.length ? '' :
    `jo(vec![("server", jo(vec![("variable", jo(vec![${svars
      .map((v: any) => `(${lit(v.name)}, getp(&env, ${lit(ENVVAR.server[v.name])}))`).join(', ')}]))]))])`
  const serverLiveField = '' === serverLiveEntry ? '' : ',\n                ' + serverLiveEntry

  const opnames = Object.keys(entity.op || {})
  const hasLoad = opnames.includes('load')
  const hasList = opnames.includes('list')

  if (!hasLoad && !hasList) {
    return
  }

  const loadOp = (entity.op as any)?.load
  const listOp = (entity.op as any)?.list

  // Load point info.
  const loadPoint = directPoint(entity, 'load')
  const loadPath = loadPoint ? normalizePathParams(pointParts(loadPoint), loadPoint?.g?.params || [], loadPoint?.r?.param) + pointSlash(loadPoint) : ''
  const allLoadParams = loadPoint?.g?.params || []
  // Only path params that actually appear in the URL template drive the
  // direct-test path-param setup and URL-substitution asserts.
  const _pathPlaceholders = new Set<string>(pointPlaceholders(loadPoint))
  const _renameMap = (loadPoint?.r?.param || {}) as Record<string, string>
  const _renamedPlaceholders = new Set<string>()
  for (const ph of _pathPlaceholders) {
    _renamedPlaceholders.add(ph)
    for (const [orig, renamed] of Object.entries(_renameMap)) {
      if (renamed === ph) _renamedPlaceholders.add(orig)
    }
  }
  const loadParams = allLoadParams.filter((p: any) =>
    _renamedPlaceholders.has(p.n) || _renamedPlaceholders.has(p.or))

  // List point info.
  const listPoint = directPoint(entity, 'list')
  const listPath = listPoint ? normalizePathParams(pointParts(listPoint), listPoint?.g?.params || [], listPoint?.r?.param) + pointSlash(listPoint) : ''
  const listParams = listPoint?.g?.params || []

  const entidEnvVar = ENVVAR.entid[entity.name]

  const exampleIds = liveExampleIds(entity)
  const rustJson = (ex: any) => `json_parse(${rawLit(JSON.stringify(ex))}).unwrap_or(Value::Noval)`
  const liveQueryBlock = (point: any) => {
    const lines = liveQueryExamples(point)
      .map(([name, ex]) => `        setp(&query, ${lit(name)}, ${rustJson(ex)});\n`).join('')
    return '    let query = Value::empty_map();\n' +
      (lines ? '    if setup.live {\n' + lines + '    }\n' : '')
  }

  // The *_ENTID key a live test reads a parameter's value from.
  const liveKey = (param: any): string =>
    ('id' === param.n ? entity.name : param.n.replace(/_id$/, '')) + '01'

  const evar = rustVarName(entity.name)

  const stem = entity.name + '_direct_test'

  File({ name: stem + '.' + target.ext }, () => {

    Content(`// Generated direct-call tests for the ${entity.name} entity (mirrors the
// go TestDirect generator; the live-mode path uses idmap-provided IDs).

#![allow(unused_variables, unused_imports, dead_code)]

use std::cell::RefCell;
use std::rc::Rc;

use crate::common::*;

use ${rustcrate}::core::helpers::{getp, ja, jo, json_thunk, setp, to_int, to_map};
use ${rustcrate}::utility::voxgigstruct as vs;
use ${rustcrate}::{json_parse, Value, ${model.const.Name}SDK};

${liveStrictNote(liveStrict(model, target.name), '//')}
const LIVE_STRICT: bool = ${liveStrict(model, target.name)};

struct ${entity.Name}DirectSetup {
    client: Rc<${model.const.Name}SDK>,
    calls: Rc<RefCell<Vec<Value>>>,
    live: bool,
    idmap: Value,
    body: String,
}

fn ${evar}_direct_setup(mockres: Value) -> ${entity.Name}DirectSetup {
    load_env_local();

    let calls: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));

    let env = env_override(jo(vec![
        (${lit(entidEnvVar)}, Value::empty_map()),
        (${lit(ENVVAR.live)}, Value::str("FALSE")),${apikeyEnvEntry}${serverEnvEntry}
    ]));

    let live = getp(&env, ${lit(ENVVAR.live)}) == Value::str("TRUE");

    if live {
        // live_client_options() FIRST, so the generated entries below win:
        // sdk-test-control.json's test.client.options adds to the live
        // client, it does not redirect it.
        let client = ${model.const.Name}SDK::new(at_path(&to_map(&vs::merge(
            &ja(vec![
                live_client_options(),
                ${'' === apikeyLiveField ? 'Value::empty_map()' : apikeyLiveField}${serverLiveField},
            ]),
            None,
        ))))
        .unwrap();
        let idmap = match to_map(&getp(&env, ${lit(entidEnvVar)})) {
            Value::Map(m) => Value::Map(m),
            _ => Value::empty_map(),
        };
${0 === exampleIds.length ? '' : `        // A path parameter's example stands in for an id *_ENTID does not give.
${exampleIds.map(([key, ex]) => `        if getp(&idmap, ${lit(key)}).is_noval() {
            setp(&idmap, ${lit(key)}, ${rustJson(ex)});
        }
`).join('')}`}        return ${entity.Name}DirectSetup {
            client,
            calls,
            live: true,
            idmap,
            body: String::new(),
        };
    }

    let data = if mockres.is_noval() || mockres.is_null() {
        jo(vec![("id", Value::str("direct01"))])
    } else {
        mockres
    };
    let body = vs::jsonify(&data, None);
    let sent = body.clone();

    let c = calls.clone();
    let mock_fetch = Value::func(move |_inj, args, _r, _s| {
        let url = vs::get_elem(args, &Value::Num(0.0), Value::Noval);
        let init = vs::get_elem(args, &Value::Num(1.0), Value::Noval);
        c.borrow_mut().push(jo(vec![("url", url), ("init", init)]));
        jo(vec![
            ("status", Value::Num(200.0)),
            ("statusText", Value::str("OK")),
            ("headers", Value::empty_map()),
            ("json", json_thunk(data.clone())),
            ("body", Value::str(sent.clone())),
        ])
    });

    let client = ${model.const.Name}SDK::new(at_path(&jo(vec![
        ("auth", jo(vec![("active", Value::Bool(false))])),
        ("base", Value::str("http://localhost:8080")),
        ("system", jo(vec![("fetch", mock_fetch)])),
    ])))
    .unwrap();

    ${entity.Name}DirectSetup {
        client,
        calls,
        live: false,
        idmap: Value::empty_map(),
        body,
    }
}
`)

    // ---- list test ----
    if (hasList && pointIsGraphql(listPoint)) {
      Content(`
#[test]
#[ignore = ${lit(graphqlDirectSkip('list', entity.name))}]
fn ${evar}_direct_list() {}
`)
    }
    else if (hasList && listPoint) {
      const listLiveParams = listParams.map((p: any) => ({ name: p.n, key: liveKey(p) }))

      Content(`
#[test]
fn ${evar}_direct_list() {
    let setup = ${evar}_direct_setup(ja(vec![
        jo(vec![("id", Value::str("direct01"))]),
        jo(vec![("id", Value::str("direct02"))]),
    ]));
    let mode = if setup.live { "live" } else { "unit" };
    let (skip, reason) = is_control_skipped("direct", "direct-list-${entity.name}", mode);
    if skip {
        eprintln!(
            "skip: {}",
            if reason.is_empty() {
                "skipped via sdk-test-control.json".to_string()
            } else {
                reason
            }
        );
        return;
    }
${getOnlyKeysBlock(model, entity, 'direct-list-' + entity.name, listLiveParams.map((lp: any) => lp.key))}${liveKeysBlock(listLiveParams.map((lp: any) => lp.key), entidEnvVar)}    if setup.live {
        live_pace();
    }
    let client = setup.client.clone();

    let params = Value::empty_map();
${liveQueryBlock(listPoint)}`)
      listLiveParams.forEach((lp: any, i: number) => {
        Content(`    if setup.live {
        setp(&params, ${lit(lp.name)}, getp(&setup.idmap, ${lit(lp.key)}));
    } else {
        setp(&params, ${lit(lp.name)}, Value::str("direct0${i + 1}"));
    }
`)
      })

      Content(`
    let result = match client.direct(jo(vec![
        ("path", Value::str(${lit(listPath)})),
        ("method", Value::str("GET")),
        ("params", params.clone()),
        ("query", query.clone()),
    ])) {
        Ok(result) => result,
        Err(err) if setup.live => {
            live_miss(LIVE_STRICT, &format!("Live list failed: {}", err));
            return;
        }
        Err(err) => panic!("direct failed: {}", err),
    };

    if setup.live {
        if !live_ok(&result) {
            live_miss(LIVE_STRICT, &format!("Live list failed: {}", live_describe(&result)));
            return;
        }
        if live_list(&getp(&result, "data")).is_none() {
            live_miss(LIVE_STRICT, &format!("Live list returned no list: {}", live_describe(&result)));
            return;
        }
    } else {
        assert_eq!(getp(&result, "ok"), Value::Bool(true), "expected ok true");
        assert_eq!(to_int(&getp(&result, "status")), 200, "expected status 200");

        let data = getp(&result, "data");
        assert!(
            matches!(data, Value::List(_)),
            "expected data to be an array"
        );
        assert_eq!(vs::size(&data), 2, "expected 2 items");
        assert_eq!(getp(&result, "text"), Value::str(setup.body.clone()), "expected text to be the body sent");

        assert_eq!(setup.calls.borrow().len(), 1, "expected 1 call");
`)

      if (listParams.length > 0) {
        Content(`
        let call = setup.calls.borrow()[0].clone();
        assert_eq!(
            getp(&getp(&call, "init"), "method"),
            Value::str("GET"),
            "expected method GET"
        );
        let url = match getp(&call, "url") {
            Value::Str(u) => u,
            _ => String::new(),
        };
`)
        for (let i = 0; i < listParams.length; i++) {
          Content(`        assert!(
            url.contains("direct0${i + 1}"),
            "expected url to contain direct0${i + 1}, got {}",
            url
        );
`)
        }
      }

      Content(`    }
}
`)
    }

    // ---- load test ----
    if (hasLoad && pointIsGraphql(loadPoint)) {
      Content(`
#[test]
#[ignore = ${lit(graphqlDirectSkip('load', entity.name))}]
fn ${evar}_direct_load() {}
`)
    }
    else if (hasLoad && loadPoint) {
      const examples = 0 < loadParams.length &&
        loadParams.every((p: any) => undefined !== p.ex && null !== p.ex)
      const discovery = liveDirectDiscovery(entity, loadParams, listPoint)
      const discover = null != discovery
      const idParam = discovery?.param
      const idField = discovery?.field
      const loadLiveIdKeys: string[] = examples ? [] :
        discover ? listParams.map(liveKey).concat(loadParams.filter((p: any) => idParam !== p.n).map(liveKey)) :
          loadParams.map(liveKey)

      Content(`
#[test]
fn ${evar}_direct_load() {
    let setup = ${evar}_direct_setup(jo(vec![("id", Value::str("direct01"))]));
    let mode = if setup.live { "live" } else { "unit" };
    let (skip, reason) = is_control_skipped("direct", "direct-load-${entity.name}", mode);
    if skip {
        eprintln!(
            "skip: {}",
            if reason.is_empty() {
                "skipped via sdk-test-control.json".to_string()
            } else {
                reason
            }
        );
        return;
    }
${getOnlyKeysBlock(model, entity, 'direct-load-' + entity.name, [...new Set(loadLiveIdKeys)])}${liveKeysBlock([...new Set(loadLiveIdKeys)], entidEnvVar)}    if setup.live {
        live_pace();
    }
    let client = setup.client.clone();

    let params = Value::empty_map();
${liveQueryBlock(loadPoint)}    if setup.live {
`)
      if (examples) {
        for (const p of loadParams) {
          Content(`        setp(&params, ${lit(p.n)}, json_parse(${rawLit(JSON.stringify(p.ex))}).unwrap_or(Value::Noval));
`)
        }
      }
      else if (discover) {
        // The list sends the query its route requires, as direct-list does.
        const listQuery = liveQueryExamples(listPoint)
          .map(([name, ex]) => `(${lit(name)}, ${rustJson(ex)})`).join(', ')
        Content(`        let list_result = match client.direct(jo(vec![
            ("path", Value::str(${lit(listPath)})),
            ("method", Value::str("GET")),
            ("params", jo(vec![${listParams.map((p: any) => `(${lit(p.n)}, getp(&setup.idmap, ${lit(liveKey(p))}))`).join(', ')}])),${'' === listQuery ? '' : `
            ("query", jo(vec![${listQuery}])),`}
        ])) {
            Ok(list_result) => list_result,
            Err(err) => {
                live_miss(LIVE_STRICT, &format!("Live list discovery failed: {}", err));
                return;
            }
        };
        if !live_ok(&list_result) {
            live_miss(LIVE_STRICT, &format!("Live list discovery failed: {}", live_describe(&list_result)));
            return;
        }
        let records = match live_list(&getp(&list_result, "data")) {
            Some(records) => records,
            None => {
                live_miss(LIVE_STRICT, &format!("Live list discovery returned no list: {}", live_describe(&list_result)));
                return;
            }
        };
        let first = vs::get_elem(&records, &Value::Num(0.0), Value::Noval);
        if first.is_noval() {
            live_empty("The account has no ${entity.name} record to load");
            return;
        }
        let found = getp(&first, ${lit(idField)});
        if found.is_noval() {
            live_miss(LIVE_STRICT, "Live load blocked: discovery returned no usable identity");
            return;
        }
        setp(&params, ${lit(idParam)}, found);
`)
        for (const p of loadParams.filter((p: any) => idParam !== p.n)) {
          Content(`        setp(&params, ${lit(p.n)}, getp(&setup.idmap, ${lit(liveKey(p))}));
`)
        }
      }
      else {
        for (const p of loadParams) {
          Content(`        setp(&params, ${lit(p.n)}, getp(&setup.idmap, ${lit(liveKey(p))}));
`)
        }
      }
      Content(`    } else {
`)
      loadParams.forEach((p: any, i: number) => {
        Content(`        setp(&params, ${lit(p.n)}, Value::str("direct0${i + 1}"));
`)
      })
      Content(`    }

    let result = match client.direct(jo(vec![
        ("path", Value::str(${lit(loadPath)})),
        ("method", Value::str("GET")),
        ("params", params.clone()),
        ("query", query.clone()),
    ])) {
        Ok(result) => result,
        Err(err) if setup.live => {
            live_miss(LIVE_STRICT, &format!("Live load failed: {}", err));
            return;
        }
        Err(err) => panic!("direct failed: {}", err),
    };

    if setup.live {
        if !live_ok(&result) {
            live_miss(LIVE_STRICT, &format!("Live load failed: {}", live_describe(&result)));
            return;
        }
        if getp(&result, "data").is_noval() {
            live_miss(LIVE_STRICT, &format!("Live load returned no data: {}", live_describe(&result)));
            return;
        }
    } else {
        assert_eq!(getp(&result, "ok"), Value::Bool(true), "expected ok true");
        assert_eq!(to_int(&getp(&result, "status")), 200, "expected status 200");
        assert!(
            !getp(&result, "data").is_noval(),
            "expected data to be non-nil"
        );

        let data = getp(&result, "data");
        if let Value::Map(_) = data {
            assert_eq!(
                getp(&data, "id"),
                Value::str("direct01"),
                "expected data.id to be direct01"
            );
        }
        assert_eq!(getp(&result, "text"), Value::str(setup.body.clone()), "expected text to be the body sent");

        assert_eq!(setup.calls.borrow().len(), 1, "expected 1 call");
        let call = setup.calls.borrow()[0].clone();
        assert_eq!(
            getp(&getp(&call, "init"), "method"),
            Value::str("GET"),
            "expected method GET"
        );
        let url = match getp(&call, "url") {
            Value::Str(u) => u,
            _ => String::new(),
        };
`)

      for (let i = 0; i < loadParams.length; i++) {
        Content(`        assert!(
            url.contains("direct0${i + 1}"),
            "expected url to contain direct0${i + 1}, got {}",
            url
        );
`)
      }

      Content(`    }
}
`)
    }
  })

  props.stems?.push(stem)
})


export {
  TestDirect
}
