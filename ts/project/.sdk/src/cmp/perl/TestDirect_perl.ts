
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

import { perlStringLiteral } from './utility_perl'

import { LANG } from './Language_perl'


const lit = (text: any): string => stringLiteral(LANG, String(text))


// Blocked without the ids its request needs, rather than sent with undef.
// A GET-only live run excludes a test needing an id that only a write gives.
function getOnlyKeysBlock(model: any, entity: any, label: string, block: string, keys: string[]): string {
  return liveDirectGetOnly(model, entity, label, keys).map((miss) =>
    `  if ($setup->{live} && ($ENV{${LIVE_GETONLY_ENV}} // '') eq 'TRUE' && !defined $setup->{idmap}{${perlStringLiteral(miss.key)}}) {
    note(${perlStringLiteral(liveExcludedLines({ excluded: [miss] })[0])});
    note(${perlStringLiteral(liveExcludedSummary({ excluded: [miss] }))});
    pass('${label}: skipped, a GET-only live run excludes it');
    last ${block};
  }
`).join('')
}


function liveKeysBlock(N: string, label: string, block: string, keys: string[],
  entidEnvVar: string): string {
  return 0 === keys.length ? '' : `  if ($setup->{live}) {
    my @missing = grep { !defined $setup->{idmap}{$_} } (${keys.map((k) => `${lit(k)}`).join(', ')});
    if (@missing) {
      ${N}TestRunner::live_miss(LIVE_STRICT, ${lit(label)}, 'Live test blocked: needs ' . join(', ', @missing) . ' via ${entidEnvVar}');
      last ${block};
    }
  }
`
}


function normalizePathParams(
  parts: string[],
  params: any[],
  rename?: Record<string, string>
): string {
  return parts.map((part: string) => {
    return part.replace(/\{([^}]+)\}/g, (match: string, rawName: string) => {
      const snaked = snakify(rawName)
      const depluralized = depluralize(snaked)
      // Prefer exact name match - orig matches can collide when one param's
      // original name was renamed to another param's current name (e.g. badge
      // load: param 'group_id' has orig 'id', and another param has name 'id').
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


// Single-quoted Perl string literal for a scalar example value.
function perlScalar(v: any): string {
  if ('number' === typeof v || 'boolean' === typeof v) {
    return 'boolean' === typeof v ? (v ? '1' : '0') : String(v)
  }
  const s = String(v).replace(/\\/g, '\\\\').replace(/'/g, "\\'")
  return `'${s}'`
}


const TestDirect = cmp(function TestDirect(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const entity: ModelEntity = liveEntity(ctx$, props.entity)
  const target = props.target

  const N = model.const.Name
  const ENVVAR = fact(model.main[KIT], 'env')

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n    ${lit(ENVVAR.apikey)} => '',${authSecret ? `\n    ${lit(ENVVAR.secret)} => '',` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `\n      %{ ${N}TestRunner::credential($env->{${lit(ENVVAR.apikey)}}${authSecret ? `, $env->{${lit(ENVVAR.secret)}}` : ''}) },`
    : ''

  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: makeOptions raises rather than
  // request a URL with a literal `{account_id}` in it. So the live suite
  // takes them from the environment the same way it takes the credential.
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n    ${lit(ENVVAR.server[v.name])} => ${perlStringLiteral(v.dflt)},`).join('')
  const serverLiveField = 0 === svars.length ? '' : `
      'server' => { 'variable' => {${svars
      .map((v: any) => `
        ${lit(v.name)} => $env->{${lit(ENVVAR.server[v.name])}},`).join('')}
      } },`

  const opnames = Object.keys(entity.op || {})
  const hasLoad = opnames.includes('load')
  const hasList = opnames.includes('list')

  if (!hasLoad && !hasList) {
    return
  }

  const loadOp = entity.op?.load
  const listOp = entity.op?.list

  const loadPoint = directPoint(entity, 'load')
  const loadPath = loadPoint ? normalizePathParams(pointParts(loadPoint), loadPoint?.g?.params || [], loadPoint?.r?.param) + pointSlash(loadPoint) : ''
  const allLoadParams = loadPoint?.g?.params || []
  // Only path params that actually appear in the URL template drive direct-
  // test path-param setup and URL-substitution asserts (see TestDirect_rb).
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

  const listPoint = directPoint(entity, 'list')
  const listPath = listPoint ? normalizePathParams(pointParts(listPoint), listPoint?.g?.params || [], listPoint?.r?.param) + pointSlash(listPoint) : ''
  const listParams = listPoint?.g?.params || []

  // Required query params with spec-provided examples - needed in live mode.
  const loadLiveQueryLines = liveQueryExamples(loadPoint)
    .map(([name, ex]) => `    $query->{${lit(name)}} = ${perlScalar(ex)};`)
    .join('\n')

  const loadAllHaveExamples =
    loadParams.length > 0 &&
    loadParams.every((p: any) => undefined !== p.ex && null !== p.ex)
  const loadExampleLines = loadAllHaveExamples
    ? loadParams.map((p: any) => `    $params->{${lit(p.n)}} = ${perlScalar(p.ex)};`).join('\n')
    : ''

  const entidEnvVar = ENVVAR.entid[entity.name]

  const exampleIds = liveExampleIds(entity)
  const listLiveQueryLines = liveQueryExamples(listPoint)
    .map(([name, ex]) => `    $query->{${lit(name)}} = ${perlScalar(ex)};\n`).join('')

  // The *_ENTID key a live test reads a parameter's value from.
  const liveKey = (param: any): string =>
    ('id' === param.n ? entity.name : param.n.replace(/_id$/, '')) + '01'

  File({ name: entity.name + '_direct.t' }, () => {

    Content(`#!perl
# ${entity.Name} direct test

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Cwd ();
use JSON::PP ();

use ${N}SDK;
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

${liveStrictNote(liveStrict(model, target.name), '#')}
use constant LIVE_STRICT => ${liveStrict(model, target.name) ? 1 : 0};

sub live_ok {
  my ($result) = @_;
  my $status = ${N}Helpers::to_int($result->{status});
  return !defined $result->{err} && $result->{ok} && $status >= 200 && $status < 300;
}

`)

    if (hasList && pointIsGraphql(listPoint)) {
      Content(`SKIP: {
  skip(${lit(graphqlDirectSkip('list', entity.name))}, 1);
}

`)
    }
    else if (hasList && listPoint) {
      const label = 'direct-list-' + entity.name
      Content(`DIRECT_LIST: {
  my $setup = ${entity.name}_direct_setup([
    { 'id' => 'direct01' },
    { 'id' => 'direct02' },
  ]);
  my ($_should_skip, $_reason) = ${N}TestRunner::is_control_skipped(
    'direct', ${lit(label)}, $setup->{live} ? 'live' : 'unit');
  if ($_should_skip) {
    note($_reason || 'skipped via sdk-test-control.json');
    pass('${label}: skipped via sdk-test-control.json');
    last DIRECT_LIST;
  }
${getOnlyKeysBlock(model, entity, label, 'DIRECT_LIST', listParams.map(liveKey))}${liveKeysBlock(N, label, 'DIRECT_LIST', listParams.map(liveKey), entidEnvVar)}  ${N}TestRunner::live_pace() if $setup->{live};
  my $client = $setup->{client};

  my $params = {};
  my $query = {};
${listLiveQueryLines ? '  if ($setup->{live}) {\n' + listLiveQueryLines + '  }\n' : ''}`)
      listParams.forEach((lp: any, i: number) => {
        Content(`  $params->{${lit(lp.n)}} = $setup->{live} ? $setup->{idmap}{${lit(liveKey(lp))}} : 'direct0${i + 1}';
`)
      })
      Content(`
  my $result = $client->direct({
    'path' => ${lit(listPath)},
    'method' => 'GET',
    'params' => $params,
    'query' => $query,
  });
  if ($setup->{live}) {
    if (!live_ok($result)) {
      ${N}TestRunner::live_miss(LIVE_STRICT, ${lit(label)}, 'Live list failed: ' . ${N}TestRunner::live_describe($result));
      last DIRECT_LIST;
    }
    if (!defined ${N}TestRunner::live_list($result->{data})) {
      ${N}TestRunner::live_miss(LIVE_STRICT, ${lit(label)}, 'Live list returned no list: ' . ${N}TestRunner::live_describe($result));
      last DIRECT_LIST;
    }
    pass('${label}: live ok');
  }
  else {
    ok(!defined $result->{err}, '${label}: no error');
    ok($result->{ok}, '${label}: ok');
    is(${N}Helpers::to_int($result->{status}), 200, '${label}: status');
    ok(Voxgig::Struct::islist($result->{data}), '${label}: data is array');
    is(scalar @{ $result->{data} }, 2, '${label}: data length');
    is($result->{text}, $setup->{body}, '${label}: text is the body sent');
    is(scalar @{ $setup->{calls} }, 1, '${label}: 1 call');
  }
}

`)
    }

    if (hasLoad && pointIsGraphql(loadPoint)) {
      Content(`SKIP: {
  skip(${lit(graphqlDirectSkip('load', entity.name))}, 1);
}

`)
    }
    else if (hasLoad && loadPoint) {
      const label = 'direct-load-' + entity.name
      const discovery = liveDirectDiscovery(entity, loadParams, listPoint)
      const discover = null != discovery
      const idParam = discovery?.param
      const idField = discovery?.field
      const loadLiveIdKeys: string[] = loadAllHaveExamples ? [] :
        discover ? listParams.map(liveKey).concat(loadParams.filter((p: any) => idParam !== p.n).map(liveKey)) :
          loadParams.map(liveKey)
      Content(`DIRECT_LOAD: {
  my $setup = ${entity.name}_direct_setup({ 'id' => 'direct01' });
  my ($_should_skip, $_reason) = ${N}TestRunner::is_control_skipped(
    'direct', ${lit(label)}, $setup->{live} ? 'live' : 'unit');
  if ($_should_skip) {
    note($_reason || 'skipped via sdk-test-control.json');
    pass('${label}: skipped via sdk-test-control.json');
    last DIRECT_LOAD;
  }
${getOnlyKeysBlock(model, entity, label, 'DIRECT_LOAD', [...new Set(loadLiveIdKeys)])}${liveKeysBlock(N, label, 'DIRECT_LOAD', [...new Set(loadLiveIdKeys)], entidEnvVar)}  ${N}TestRunner::live_pace() if $setup->{live};
  my $client = $setup->{client};

  my $params = {};
  my $query = {};
  if ($setup->{live}) {
${loadLiveQueryLines ? loadLiveQueryLines + '\n' : ''}`)
      if (loadAllHaveExamples) {
        Content(loadExampleLines + '\n')
      }
      else if (discover) {
        // The list sends the query its route requires, as direct-list does.
        const listQuery = liveQueryExamples(listPoint)
          .map(([name, ex]) => `${perlScalar(name)} => ${perlScalar(ex)}`).join(', ')
        Content(`    my $list_result = $client->direct({
      'path' => ${lit(listPath)},
      'method' => 'GET',
      'params' => {${listParams.map((p: any) => `${lit(p.n)} => $setup->{idmap}{${lit(liveKey(p))}}`).join(', ')}},${'' === listQuery ? '' : `
      'query' => {${listQuery}},`}
    });
    if (!live_ok($list_result)) {
      ${N}TestRunner::live_miss(LIVE_STRICT, ${lit(label)}, 'Live list discovery failed: ' . ${N}TestRunner::live_describe($list_result));
      last DIRECT_LOAD;
    }
    my $records = ${N}TestRunner::live_list($list_result->{data});
    if (!defined $records) {
      ${N}TestRunner::live_miss(LIVE_STRICT, ${lit(label)}, 'Live list discovery returned no list: ' . ${N}TestRunner::live_describe($list_result));
      last DIRECT_LOAD;
    }
    if (!@$records) {
      ${N}TestRunner::live_empty(${lit(label)}, 'The account has no ${entity.name} record to load');
      last DIRECT_LOAD;
    }
    my $first = ref $records->[0] eq 'HASH' ? $records->[0] : {};
    my $found = $first->{${lit(idField)}};
    if (!defined $found) {
      ${N}TestRunner::live_miss(LIVE_STRICT, ${lit(label)}, 'Live load blocked: discovery returned no usable identity');
      last DIRECT_LOAD;
    }
    $params->{${lit(idParam)}} = $found;
`)
        for (const p of loadParams.filter((p: any) => idParam !== p.n)) {
          Content(`    $params->{${lit(p.n)}} = $setup->{idmap}{${lit(liveKey(p))}};
`)
        }
      }
      else {
        for (const p of loadParams) {
          Content(`    $params->{${lit(p.n)}} = $setup->{idmap}{${lit(liveKey(p))}};
`)
        }
      }
      Content(`  }
  else {
`)
      for (let i = 0; i < loadParams.length; i++) {
        Content(`    $params->{${lit(loadParams[i].n)}} = 'direct0${i + 1}';
`)
      }
      Content(`  }

  my $result = $client->direct({
    'path' => ${lit(loadPath)},
    'method' => 'GET',
    'params' => $params,
    'query' => $query,
  });
  if ($setup->{live}) {
    if (!live_ok($result)) {
      ${N}TestRunner::live_miss(LIVE_STRICT, ${lit(label)}, 'Live load failed: ' . ${N}TestRunner::live_describe($result));
      last DIRECT_LOAD;
    }
    if (!defined $result->{data}) {
      ${N}TestRunner::live_miss(LIVE_STRICT, ${lit(label)}, 'Live load returned no data: ' . ${N}TestRunner::live_describe($result));
      last DIRECT_LOAD;
    }
    pass('${label}: live ok');
  }
  else {
    ok(!defined $result->{err}, '${label}: no error');
    ok($result->{ok}, '${label}: ok');
    is(${N}Helpers::to_int($result->{status}), 200, '${label}: status');
    ok(defined $result->{data}, '${label}: data');
    if (Voxgig::Struct::ismap($result->{data})) {
      is($result->{data}{id}, 'direct01', '${label}: id');
    }
    is($result->{text}, $setup->{body}, '${label}: text is the body sent');
    is(scalar @{ $setup->{calls} }, 1, '${label}: 1 call');
  }
}

`)
    }

    Content(`
sub ${entity.name}_direct_setup {
  my ($mockres) = @_;
  ${N}TestRunner::load_env_local();

  my $calls = [];

  my $env = ${N}TestRunner::env_override({
    ${lit(entidEnvVar)} => {},
    ${lit(ENVVAR.live)} => 'FALSE',${apikeyEnvEntry}${serverEnvEntry}
  });

  my $live = ((($env->{${lit(ENVVAR.live)}}) || '') eq 'TRUE') ? 1 : 0;

  if ($live) {
    # live_client_options() FIRST so the generated fields below win:
    # sdk-test-control.json's test.client.options adds to the live client,
    # it does not redirect it (a later key wins in a Perl hash literal).
    my $client = ${N}SDK->new(${N}TestRunner::at_path({
      %{ ${N}TestRunner::live_client_options() },${apikeyLiveField}${serverLiveField}
    }));
    my $idmap = $env->{${lit(entidEnvVar)}};
${0 === exampleIds.length ? '' : `    # A path parameter's example stands in for an id *_ENTID does not give.
    $idmap = { ${exampleIds.map(([key, ex]) => `${lit(key)} => ${perlScalar(ex)}`).join(', ')},
      %{ ref $idmap eq 'HASH' ? $idmap : {} } };
`}    return {
      'client' => $client,
      'calls' => $calls,
      'live' => 1,
      'idmap' => ref $idmap eq 'HASH' ? $idmap : {},
    };
  }

  $mockres = { 'id' => 'direct01' } unless defined $mockres;
  my $body = JSON::PP->new->canonical->encode($mockres);

  my $mock_fetch = sub {
    my ($url, $init) = @_;
    push @$calls, { 'url' => $url, 'init' => $init };
    return ({
      'status' => 200,
      'statusText' => 'OK',
      'headers' => {},
      'json' => sub { return $mockres; },
      'body' => $body,
    }, undef);
  };

  my $client = ${N}SDK->new(${N}TestRunner::at_path({
    'auth' => { 'active' => 0 },
    'base' => 'http://localhost:8080',
    'system' => {
      'fetch' => $mock_fetch,
    },
  }));

  return {
    'client' => $client,
    'calls' => $calls,
    'live' => 0,
    'idmap' => {},
    'body' => $body,
  };
}

done_testing();
`)
  })
})


export {
  TestDirect
}
