import {
  flowSteps, leftWrites, opReachable, invalidRequest, validateSeeds, fact, fileContentDigest, hasLiveScenarios,
  routeCall, routeParams,
  routeDirectPath,
} from '@voxgig/sdkgen'
import { flowOwnIdParams, flowRemoveChecked } from '@voxgig/sdkgen'

import {
  KIT,
  Model,
  ModelEntity,
  ModelEntityFlow,
  ModelEntityFlowStep,
  getModelPath,
  nom,
} from '@voxgig/apidef'


import {
  Content,
  File,
  cmp,
  each,
  buildIdNames,
  getMatchEntries,
  isAuthActive, entityRecordIdField,
  liveFlowNeeds, liveStrict, liveStrictNote,
  liveGates, liveExcludedLines, liveExcludedSummary, LIVE_GETONLY_ENV,
  liveRouteExamples, liveStepExamples, flowLoadRoute, flowLoadReadsRecord,
  liveEntity, liveIdentity, liveRepeatsId, liveLoadComparesId, liveUnrouted,
} from '@voxgig/sdkgen'

import { perlStringLiteral } from './utility_perl'


// See TestEntity_ts.ts for the GenCtx/OpGen contract. Flow-step variables
// are held in a single declared perl hash (%V) so generated steps never
// fight over `my` declarations.
type GenCtx = {
  model: Model
  entity: ModelEntity
  flow: ModelEntityFlow
  N: string
  PROJUPPER: string
}

type OpGen = (ctx: GenCtx, step: ModelEntityFlowStep, index: number) => void


// The live prologue of a flow built from offline fixtures: blocked without
// the ids it binds, a create-less load reading the first listed record, and
// a lenient run reporting a failed check without failing the test.
function liveFlowGate(N: string, entity: any, needs: any, identity: any, entidEnv: string,
  strict: boolean): string {
  const label = entity.name + ': basic flow'
  let out = ''
  if (null != needs.examples) {
    out += `  if ($setup->{live}) {
    my %live_ex = (${needs.examples.map(([k, ex]: any) => perlLit(k) + ' => ' + perlLit(ex)).join(', ')});
    for my $k (sort keys %live_ex) {
      $setup->{idmap}{$k} = $live_ex{$k} if $setup->{synthetic_only} || !defined $setup->{idmap}{$k};
    }
  }
`
  }
  if (0 < needs.keys.length) {
    out += `  if ($setup->{live}) {
    my @missing = grep { $setup->{synthetic_only} || !defined $setup->{idmap}{$_} } (${needs.keys.map((k: string) => `'${k}'`).join(', ')});
    if (@missing) {
      ${N}TestRunner::live_miss(LIVE_STRICT, '${label}', 'Live entity test blocked: needs ' . join(', ', @missing) . ' via ${entidEnv}');
      last BASIC_FLOW;
    }
  }
`
  }
  if (null != needs.blocked) {
    out += `  if ($setup->{live}) {
    ${N}TestRunner::live_miss(LIVE_STRICT, '${label}', 'Live entity test blocked: ${needs.blocked}');
    last BASIC_FLOW;
  }
`
  }
  out += '  my $client = $setup->{client};\n'
  if (null != needs.record) {
    const id = `$setup->{idmap}{${perlLit(needs.record)}}`
    out += `  if ($setup->{live}) {
    ${N}TestRunner::live_existing($setup, LIVE_STRICT, '${label}', '${entity.name}',
      sub { [{ 'id' => ${id} }] }, ${perlLit(identity.field)}, ${id}) or last BASIC_FLOW;
  }
`
  }
  if (null != needs.discover) {
    const match = '{' + Object.entries(needs.discover)
      .map(([k, v]: any) => `'${k}' => $setup->{idmap}{'${v}'}`)
      .concat(liveRouteExamples(entity, 'list', Object.keys(needs.discover))
        .map(([k, ex]) => `'${k}' => ${perlLit(ex)}`)).join(', ') + '}'
    const omit = needs.unrouted || []
    out += `  if ($setup->{live}) {
    my $live_id = $setup->{synthetic_only} ? undef : $setup->{idmap}{${perlLit(identity.key)}};
${undefined === identity.ex ? '' : `    $live_id //= ${perlLit(identity.ex)};
`}${0 === omit.length ? '' : `    my $live_match = ${match};
${omit.map(([name, key]: [string, string]) => `    delete $live_match->{${perlLit(name)}} if ${unsupplied(key)};\n`).join('')}`}    ${N}TestRunner::live_pace();
    ${N}TestRunner::live_existing($setup, LIVE_STRICT, '${label}', '${entity.name}',
      sub { $client->${entity.Name}(undef)->list(${0 === omit.length ? match : '$live_match'}, undef) }, ${perlLit(identity.field)}, $live_id)
      or last BASIC_FLOW;
  }
`
  }
  if (!strict) {
    out += `  local $main::TODO = $setup->{live} ? 'live run, main.kit.test.live.strict is false' : undef;
  eval {
`
  }
  return out
}


const TestEntity = cmp(function TestEntity(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const entity: ModelEntity = liveEntity(ctx$, props.entity)
  const target = props.target

  const basicflow: ModelEntityFlow | undefined =
    getModelPath(model, `main.${KIT}.flow.Basic${nom(entity, 'Name')}Flow`)
  const fileflow: any = getModelPath(model, `main.${KIT}.flow.File${nom(entity, 'Name')}Flow`,
    { required: false })
  const dobasic = null != basicflow && true === basicflow.active
  const dofile = null != fileflow && true === fileflow.active && 'file' === fileflow.kind &&
    (null == (entity as any).session || false === (entity as any).session.active)
  if (!dobasic && !dofile) {
    return
  }
  const setupflow: any = dobasic ? basicflow : fileflow

  const N = model.const.Name
  const ENVVAR = fact(model.main[KIT], 'env')
  const PROJUPPER = ENVVAR.prefix
  const ENTIDVAR = ENVVAR.entid[entity.name]

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n    '${ENVVAR.apikey}' => '',${authSecret ? `\n    '${ENVVAR.secret}' => '',` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `\n        %{ ${N}TestRunner::credential($env->{'${ENVVAR.apikey}'}${authSecret ? `, $env->{'${ENVVAR.secret}'}` : ''}) },`
    : ''

  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: makeOptions raises rather than
  // request a URL with a literal `{account_id}` in it. So the live suite
  // takes them from the environment the same way it takes the credential.
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n    '${ENVVAR.server[v.name]}' => ${perlStringLiteral(v.dflt)},`).join('')
  const serverLiveField = 0 === svars.length ? '' : `
        'server' => { 'variable' => {${svars
      .map((v: any) => `
          '${v.name}' => $env->{'${ENVVAR.server[v.name]}'},`).join('')}
        } },`

  const idnames = [...new Set([...buildIdNames(entity, setupflow),
    ...(dofile ? buildIdNames(entity, fileflow) : [])])]
  const idnamesStr = idnames.map(n => `'${n}'`).join(', ')

  const allSteps = Object.values(flowSteps(setupflow)) as any[]
  const updateData = Object.entries(Object.assign({}, ...allSteps
    .filter((s: any) => 'update' === s.o || 'patch' === s.o).map((s: any) => s.d || {})))
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  const aliases = updateData.map(([k, v]: any) => [k, v])

  // An entity whose basic flow has no steps yields an EMPTY list, and Perl's
  // `for my $x () {` is a syntax error (unlike `for my $x (()) {`, which is a
  // valid empty loop) — the whole test file then fails to compile. The loop
  // below therefore wraps this in a second pair of parens, which is a no-op
  // for a non-empty list because Perl flattens it.
  const opsList = Array.from(new Set(
    (allSteps as any[]).map((s: any) => s.o).filter(Boolean)))
    .map(o => `'${o}'`).join(', ')

  const genCtx: GenCtx = { model, entity, flow: setupflow, N, PROJUPPER }

  const strict = liveStrict(model, target.name)
  // The failure tests stream and list with no match, so they need a list a
  // bare call can reach.
  const hasList = opReachable((entity.op as any)?.list, [])

  File({ name: entity.name + '_entity.t' }, () => {

    Content(`#!perl
# ${entity.Name} entity test

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Cwd ();

use ${N}SDK;
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

${liveStrictNote(strict, '#')}
use constant LIVE_STRICT => ${strict ? 1 : 0};

{
  my $testsdk = ${N}SDK->test(undef, undef);
  my $ent = $testsdk->${entity.Name}(undef);
  ok(defined $ent, '${entity.name}: create instance');
}
${freedTest(N, entity)}`)

    if (dobasic) {
      Content(`${hasList ? failureTests(N, entity) + validateListTest(N, entity) : ''}${validateTest(N, props.entity)}${routeTest(N, entity)}${directRouteTest(model, entity)}
BASIC_FLOW: {
  my $setup = ${entity.name}_basic_setup(undef);
  my $_live = $setup->{live} ? 1 : 0;
  # Per-op sdk-test-control.json skip.
  for my $_op ((${opsList})) {
    my ($_should_skip, $_reason) = ${N}TestRunner::is_control_skipped(
      'entityOp', "${entity.name}." . $_op, $_live ? 'live' : 'unit');
    if ($_should_skip) {
      note($_reason || 'skipped via sdk-test-control.json');
      pass('${entity.name}: basic flow skipped via sdk-test-control.json');
      last BASIC_FLOW;
    }
  }
`)
    }

    const flowBody = (flow: any) => {
      const steps = flowSteps(flow) as any[]
      Content(liveFlowGate(N, entity, liveFlowNeeds(entity, flow), liveIdentity(entity, flow), ENTIDVAR, strict) +
        '  my %V;\n\n')

      // Check if the flow has a create step
      const flowHasCreate = steps.some((s: any) => s.o === 'create')
      if (!flowHasCreate) {
        Content(`  # Bootstrap entity data from existing test data.
  $V{${entity.name}_ref01_data_raw} = Voxgig::Struct::items(${N}Helpers::to_map(
    ${N}Helpers::gpath($setup->{data}, 'existing.${entity.name}')));
  $V{${entity.name}_ref01_data} = undef;
  if (@{ $V{${entity.name}_ref01_data_raw} || [] }) {
    $V{${entity.name}_ref01_data} = ${N}Helpers::to_map($V{${entity.name}_ref01_data_raw}[0][1]);
  }

`)
      }

      // Model-driven step iteration
      each(steps, (step: any, index: any) => {
        const opgen: OpGen = GENERATE_OP[step.o]
        if (opgen) {
          Content(`  ${N}TestRunner::live_pace() if $setup->{live};\n`)
          opgen({ ...genCtx, flow }, step, index)
          Content('\n')
        }
      })

      Content(strict ? '' : `    1;
  } or ${N}TestRunner::live_observe($@, $setup, LIVE_STRICT, '${entity.name}: basic flow');
`)
    }

    if (dobasic) {
      for (const { getOnly, plan, runs } of liveGates(entity, basicflow as any)) {
        Content(`  if ($setup->{live}${getOnly ? ` && ($ENV{${LIVE_GETONLY_ENV}} // '') eq 'TRUE'` : ''}) {
${liveExcludedLines(plan).map((line) => '    note(' + perlLit(line) + ');\n').join('')}`)
        if (!runs) {
          Content(`    note(${perlLit(liveExcludedSummary(plan))});
    pass('${entity.name}: basic flow skipped, the live run leaves no step to run');
    last BASIC_FLOW;
  }

`)
        }
        else {
          flowBody(plan.flow)
          Content(`    last BASIC_FLOW;
  }

`)
        }
      }

      flowBody(basicflow)

      Content(`}

`)
    }

    if (dofile) {
      Content(fileFlowTest(model, entity, fileflow, ENVVAR))
    }

    // The setup both flows share, the file flow's ids included.
    Content(`sub ${entity.name}_basic_setup {
  my ($extra) = @_;
  ${N}TestRunner::load_env_local();
  # Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
  $extra //= { feature => { rbac => { permissions => ['*'] }, validate => { active => 0 } } };

  my $entity_data_file = Cwd::abs_path(
    "$FindBin::Bin/../${ctx$.stdrep.SDKREL}/.sdk/test/entity/${entity.name}/${entity.Name}TestData.json");
  my $entity_data = do {
    open my $fh, '<:raw', $entity_data_file or die "Cannot open $entity_data_file: $!";
    local $/;
    Voxgig::Struct::parse_json(<$fh>);
  };
${fixtureIdentity(entity)}
  my $options = {};
  $options->{entity} = $entity_data->{existing};

  my $client = ${N}SDK->test($options, ${N}TestRunner::at_path($extra));

  # Generate idmap via transform.
  my $idmap = Voxgig::Struct::transform(
    [${idnamesStr}],
    {
      '\`$PACK\`' => ['', {
        '\`$KEY\`' => '\`$COPY\`',
        '\`$VAL\`' => ['\`$FORMAT\`', 'upper', '\`$COPY\`'],
      }],
    }
  );

  # Whether *_ENTID supplied the idmap, read before env_override consumes
  # it: without it, the ids a live flow binds are the fixture's synthetic ones.
  my $entid_env_raw = $ENV{'${ENTIDVAR}'};
  my $idmap_overridden = (defined $entid_env_raw && $entid_env_raw =~ /^\\s*\\{/) ? 1 : 0;

  my $env = ${N}TestRunner::env_override({
    '${ENTIDVAR}' => $idmap,
    '${ENVVAR.live}' => 'FALSE',
    '${PROJUPPER}_TEST_EXPLAIN' => 'FALSE',${apikeyEnvEntry}${serverEnvEntry}
  });

  my $idmap_resolved = ${N}Helpers::to_map($env->{'${ENTIDVAR}'});
  if (!defined $idmap_resolved) {
    $idmap_resolved = ${N}Helpers::to_map($idmap);
  }
`)

    // Add aliases
    for (const [key, val] of aliases) {
      Content(`  if (!defined $idmap_resolved->{'${key}'}) {
    $idmap_resolved->{'${key}'} = $idmap_resolved->{'${val}'};
  }
`)
    }

    Content(`
  if ((($env->{'${ENVVAR.live}'}) || '') eq 'TRUE') {
    my $merged_opts = Voxgig::Struct::merge([
      # FIRST, so the generated fields below win: sdk-test-control.json's
      # test.client.options adds to the live client, it does not redirect it.
      ${N}TestRunner::live_client_options(),
      {${apikeyLiveField}${serverLiveField}
      },
      (Voxgig::Struct::ismap($extra) ? $extra : {}),
    ]);
    $client = ${N}SDK->new(${N}TestRunner::at_path(${N}Helpers::to_map($merged_opts)));
  }

  my $live = ((($env->{'${ENVVAR.live}'}) || '') eq 'TRUE') ? 1 : 0;
  return {
    'client' => $client,
    'data' => $entity_data,
    'idmap' => $idmap_resolved,
    'env' => $env,
    'explain' => ((($env->{'${PROJUPPER}_TEST_EXPLAIN'}) || '') eq 'TRUE') ? 1 : 0,
    'live' => $live,
    'synthetic_only' => ($live && !$idmap_overridden) ? 1 : 0,
    'now' => ${N}Helpers::now_ms(),
  };
}

done_testing();
`)
  })
})


// The file flow as its own block beside the basic flow's, in the same file:
// perl's entity test is one script per entity, so the flow is a labelled
// block rather than a test function. A write that is switched off is named.
function fileFlowTest(model: any, entity: any, flow: any, ENVVAR: any): string {
  const N = model.const.Name
  const Name = entity.Name
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const writes = steps.some((step: any) => 'create' === step.o ||
    (step.f || []).some((file: any) => 'put' === file.dir))
  const ops = [...new Set(steps.map((step: any) => step.o))]
  const created = steps.some((step: any) => 'create' === step.o)
  const recid = '$record->{' + rid(entity) + '}'
  const content = (file: any) =>
    `${N}TestRunner::file_content('${file.content}', ${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ?
    `$client->binary->bytes(${content(file)})` : content(file)
  const select = (file: any) => '' === (file.action ?? '') ? '' :
    ` '$action' => ${perlLit(file.action)},`
  const handle = (file: any) => '' === (file.action ?? '') ? 'binary()' :
    `binary(${perlLit(file.action)})`
  const digest = (file: any) => perlLit(fileContentDigest(file.content, file.size, file.seed))
  const label = entity.name + ': ' + flow.name

  const lines: string[] = []
  for (const step of steps) {
    const files: any[] = step.f || []
    const sfx = step.i?.suffix ?? ''
    const match = '{ ' + Object.entries(step.m || {})
      .filter(([k]) => !k.endsWith('$'))
      .map(([k, v]: any) => `${perlLit(k)} => ` + ('id' === k && created ? recid :
        '*' === v ? perlLit(v) : `($setup->{idmap}{${perlLit(v)}} // $setup->{idmap}{${perlLit(k)}})`))
      .join(', ') + ' }'

    lines.push(`
  # ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}`)

    if ('create' === step.o) {
      lines.push(`  my $create${sfx} = { %{ ${N}Helpers::to_map(${N}Helpers::gp(
    ${N}Helpers::gpath($setup->{data}, 'new.${entity.name}'), ${perlLit(step.i?.ref ?? entity.name + '_ref01')})) || {} } };`)
      for (const [k, v] of Object.entries(step.m || {})) {
        if (!k.endsWith('$')) lines.push(`  $create${sfx}->{${perlLit(k)}} = $setup->{idmap}{${perlLit(v)}};`)
      }
      for (const file of files) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`  $create${sfx}->{${perlLit(key)}} = ${source(file)};`)
        if ('' !== (file.action ?? '')) lines.push(`  $create${sfx}->{'$action'} = ${perlLit(file.action)};`)
      }
      lines.push(`  $record = $client->${Name}(undef)->create($create${sfx}, undef)->data_get;
  ok(defined ${recid}, '${label}: create: id');
  push @own, $record->{id};
  $moved += ${files.length};`)
      continue
    }

    if ('remove' === step.o) {
      lines.push(`  $at->(${match})->remove(${match}, undef);
  pass('${label}: remove');`)
      continue
    }

    for (const file of files) {
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`  $at->(${match})->${handle(file)}->put(${source(file)});`)
      }
      else if ('put' === file.dir && 'text' === file.content) {
        lines.push(`  $at->(${match})->${step.o}({ %{ ${match} },${select(file)} '$body' => ${source(file)} }, undef)
    if $setup->{live};`)
      }
      else if ('put' === file.dir) {
        const key = 'field' === file.via ? perlLit(file.field) : "'$body'"
        lines.push(`  $at->(${match})->${step.o}({ %{ ${match} },${select(file)} ${key} => ${source(file)} }, undef);`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`  $seed->(${true === file.first ? '{}' : match}, ${perlLit(file.action ?? '')}) unless $setup->{live};`)
        }
        lines.push(`  my $got${sfx} = $at->(${match})->${handle(file)}->bytes;`)
        lines.push(null == file.size ? `  ok(0 < length $got${sfx}, '${label}: content arrives');` :
          `  ok($got${sfx} eq ${content(file)}, '${label}: the content read back');
  is(Digest::SHA::sha256_hex($got${sfx}), ${digest(file)}, '${label}: the digest the model gives');`)
      }
      else {
        const got = '$got' + sfx
        lines.push(`  if ($setup->{live}) {
    my ${got} = $at->(${match})->load({ %{ ${match} },${select(file)} }, undef)->data_get->{'$body'};
    ${null == file.size ? `ok(defined ${got} && !ref ${got} && 0 < length ${got}, '${label}: text arrives');` :
          `is(${got}, ${content(file)}, '${label}: the text read back');
    my $raw${sfx} = ${got};
    utf8::encode($raw${sfx}) if utf8::is_utf8($raw${sfx});
    is(Digest::SHA::sha256_hex($raw${sfx}), ${digest(file)}, '${label}: the digest the model gives');`}
  }`)
      }
      // The mock keeps no text body: a text step runs live only.
      lines.push('text' === file.content ? '  if ($setup->{live}) { $moved++ } else { $offline++ }' :
        '  $moved++;')
    }
  }

  return `FILE_FLOW: {
  my $setup = ${entity.name}_basic_setup(undef);
  my $_live = $setup->{live} ? 1 : 0;
  for my $_op ((${ops.map((o) => perlLit(o)).join(', ')})) {
    my ($_should_skip, $_reason) = ${N}TestRunner::is_control_skipped(
      'entityOp', "${entity.name}." . $_op, $_live ? 'live' : 'unit');
    if ($_should_skip) {
      note($_reason || 'skipped via sdk-test-control.json');
      pass('${label}: skipped via sdk-test-control.json');
      last FILE_FLOW;
    }
  }
${writes ? `  if ($_live && ($ENV{${LIVE_GETONLY_ENV}} // '') eq 'TRUE') {
    pass('${label}: skipped, a GET-only live run and the flow writes');
    last FILE_FLOW;
  }
` : ''}${hasLiveScenarios(model) ? `  if ($_live) {
    pass('${label}: covered by live operation scenarios');
    last FILE_FLOW;
  }
` : ''}  require Digest::SHA;
  my $client = $setup->{client};
  my $record = {};
  my @own;
  my ($moved, $offline) = (0, 0);

  # Each step addresses its record afresh: a read of text replaces an entity's data.
  my $at = sub {
    my ($match) = @_;
    my $ent = $client->${Name}(undef);
    $ent->data_set({ %$record, %$match });
    $ent->match_set($match);
    return $ent;
  };

  # Offline, a read of content the flow did not write reads what the mock is seeded
  # with: under the record it names, or the first by key, and under each the flow made.
  my $seed = sub {
    my ($match, $slot) = @_;
    my ($test) = grep { 'test' eq $_->get_name } @{ $client->{features} || [] };
    my $existing = ${N}Helpers::gpath($setup->{data}, 'existing.${entity.name}');
    my ($first) = sort keys %{ ref $existing eq 'HASH' ? $existing : {} };
    my %content = (('' eq $slot ? '$body' : $slot) => ${N}TestRunner::file_content('bytes', 64, 0));
    my %held = map { ($_ => { %content }) } grep { defined } $match->{id} // $first, @own;
    $test->_seed_slots({ ${perlLit(entity.name)} => \\%held }) if $test;
  };
${lines.join('\n')}

${leftWrites(flow).map((text) => `  note(${perlLit('file: ' + flow.name + ' ' + text)});\n`).join('')}  note("file: ${flow.name} moved $moved transfer(s), $offline left to a live run");
}

`
}


const generateCreate: OpGen = (ctx, step, index) => {
  const { entity, flow, N } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const datavar = step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? ''))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`  # CREATE
`)
  if (needsEnt) {
    Content(`  $V{${entvar}} = $client->${entity.Name}(undef);
`)
  }

  Content(`  $V{${datavar}} = ${N}Helpers::to_map(${N}Helpers::gp(
    ${N}Helpers::gpath($setup->{data}, 'new.${entity.name}'), '${ref}'));
`)

  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`  $V{${datavar}}{'${key}'} = $setup->{idmap}{'${val}'};
`)
  }

  Content(`
  $V{${datavar}_result} = $V{${entvar}}->create($V{${datavar}}, undef);
  $V{${datavar}} = ${N}Helpers::to_map(ref($V{${datavar}_result}) && $V{${datavar}_result}->can('data_get') ? $V{${datavar}_result}->data_get : $V{${datavar}_result});
  ok(defined $V{${datavar}}, '${entity.name} create: data');
`)
  if (null != ctx.entity.id) {
    Content(`  ok(defined $V{${datavar}}{${rid(ctx.entity)}}, '${entity.name} create: id');
`)
  }
}

const generateList: OpGen = (ctx, step, index) => {
  const { entity, flow, N } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const matchvar = step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? ''))
  const listvar = step.i.listvar ?? (ref + '_list' + (step.i.suffix ?? ''))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`  # LIST
`)
  if (needsEnt) {
    Content(`  $V{${entvar}} = $client->${entity.Name}(undef);
`)
  }

  const matchEntries = getMatchEntries(step)
  if (matchEntries.length === 0) {
    Content(`  $V{${matchvar}} = {};
`)
  } else {
    Content(`  $V{${matchvar}} = {
`)
    for (const [key, val] of matchEntries) {
      Content(`    '${key}' => $setup->{idmap}{'${val}'},
`)
    }
    Content(`  };
`)
  }
  Content(liveFill(entity, step, matchvar, flow))

  Content(`
  $V{${listvar}_result} = $V{${entvar}}->list($V{${matchvar}}, undef);
  ok(Voxgig::Struct::islist($V{${listvar}_result}), '${entity.name} list: is array');
`)

  // Handle validators
  const allSteps = Object.values(flowSteps(flow)) as any[]
  if (step.v) {
    for (const validator of step.v) {
      const validRef = validator.def?.ref
      const hasRefData = validRef && allSteps.some((s: any) => 'create' === s.o &&
        ((s.i.ref ?? entity.name + '_ref01') === validRef))

      if ('ItemExists' === validator.apply && hasRefData) {
        const refDataVar = validRef + '_data'
        Content(`
  $V{found_item} = Voxgig::Struct::select(
    ${N}TestRunner::entity_list_to_data($V{${listvar}_result}),
    { '${entityRecordIdField(entity)}' => $V{${refDataVar}}{${rid(entity)}} });
  ok(!Voxgig::Struct::isempty($V{found_item}), '${entity.name} list: item exists');
`)
      } else if ('ItemNotExists' === validator.apply && hasRefData) {
        const refDataVar = validRef + '_data'
        Content(`
  $V{not_found_item} = Voxgig::Struct::select(
    ${N}TestRunner::entity_list_to_data($V{${listvar}_result}),
    { '${entityRecordIdField(entity)}' => $V{${refDataVar}}{${rid(entity)}} });
  ok(Voxgig::Struct::isempty($V{not_found_item}), '${entity.name} list: item not exists');
`)
      }
    }
  }
}


const generateUpdate: OpGen = (ctx, step, index) => {
  const { entity, flow, N } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const datavar = step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? ''))
  const resdatavar = step.i.resdatavar ?? (ref + '_resdata' + (step.i.suffix ?? ''))
  const markdefvar = step.i.markdefvar ?? (ref + '_markdef' + (step.i.suffix ?? ''))
  const srcdatavar = step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? ''))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasEntIdU = null != entity.id

  Content(`  # ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`  $V{${entvar}} = $client->${entity.Name}(undef);
`)
  }
  Content(`  $V{${datavar}_up} = {
`)
  if (hasEntIdU) {
    Content(`    'id' => $V{${srcdatavar}}{${rid(entity)}},
`)
  }

  if (step.d) {
    const dataEntries = Object.entries(step.d).filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    for (const [key] of dataEntries) {
      Content(`    '${key}' => $setup->{idmap}{'${key}'},
`)
    }
  }

  Content(`  };
`)
  Content(parentMatch(step, `${datavar}_up`, entity, hasEntIdU ? srcdatavar : undefined))

  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        const fieldname = step.i.textfield
        const fieldvalue = spec.def?.mark ?? `Mark01-${ref}`
        Content(`
  $V{${markdefvar}_name} = '${fieldname}';
  $V{${markdefvar}_value} = '${fieldvalue}_' . $setup->{now};
  $V{${datavar}_up}{ $V{${markdefvar}_name} } = $V{${markdefvar}_value};
`)
      }
    }
  }

  Content(`
  $V{${resdatavar}_result} = $V{${entvar}}->${step.o}($V{${datavar}_up}, undef);
  $V{${resdatavar}} = ${N}Helpers::to_map(ref($V{${resdatavar}_result}) && $V{${resdatavar}_result}->can('data_get') ? $V{${resdatavar}_result}->data_get : $V{${resdatavar}_result});
  ok(defined $V{${resdatavar}}, '${entity.name} ${step.o}: data');
`)
  if (hasEntIdU) {
    Content(`  is($V{${resdatavar}}{${rid(entity)}}, $V{${datavar}_up}{id}, '${entity.name} ${step.o}: id')${liveDeclared(liveRepeatsId(entity))};
`)
  }

  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        Content(`  is($V{${resdatavar}}{ $V{${markdefvar}_name} }, $V{${markdefvar}_value}, '${entity.name} ${step.o}: mark');
`)
      }
    }
  }
}


const generateLoad: OpGen = (ctx, step, index) => {
  const { entity, flow, N } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const matchvar = step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? ''))
  const datavar = step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? ''))
  const srcdatavar = step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? ''))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const hasEntVar = priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const flowHasCreate = Object.values(flowSteps(flow)).some((s: any) => (s as any).o === 'create')
  const preambleRef = entity.name + '_ref01'
  const hasSrcData = (!flowHasCreate && srcdatavar === (preambleRef + '_data')) ||
    priorSteps.some((s: any) => {
      if ('create' === s.o) {
        const priorRef = s.i.ref ?? entity.name + '_ref01'
        const priorDatvar = s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? ''))
        return priorDatvar === srcdatavar
      }
      return false
    })

  const hasEntId = null != entity.id

  Content(`  # LOAD
`)
  if (!hasEntVar) {
    Content(`  $V{${entvar}} = $client->${entity.Name}(undef);
`)
  }
  if (!hasSrcData && (hasEntId || flowLoadReadsRecord(entity, step))) {
    Content(`  $V{${srcdatavar}_raw} = Voxgig::Struct::items(${N}Helpers::to_map(
    ${N}Helpers::gpath($setup->{data}, 'existing.${entity.name}')));
  $V{${srcdatavar}} = undef;
  if (@{ $V{${srcdatavar}_raw} || [] }) {
    $V{${srcdatavar}} = ${N}Helpers::to_map($V{${srcdatavar}_raw}[0][1]);
  }
`)
  }
  if (hasEntId) {
    Content(`  $V{${matchvar}} = {
    'id' => $V{${srcdatavar}}{${rid(entity)}},
  };
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}  $V{${datavar}_loaded} = $V{${entvar}}->load($V{${matchvar}}, undef);
  $V{${datavar}_load_result} = ${N}Helpers::to_map(ref($V{${datavar}_loaded}) && $V{${datavar}_loaded}->can('data_get') ? $V{${datavar}_loaded}->data_get : $V{${datavar}_loaded});
  ok(defined $V{${datavar}_load_result}, '${entity.name} load: data');
  is($V{${datavar}_load_result}{${rid(entity)}}, $V{${srcdatavar}}{${rid(entity)}}, '${entity.name} load: id')${liveDeclared(liveLoadComparesId(entity, flow))};
`)
  }
  else {
    Content(`  $V{${matchvar}} = {};
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}  $V{${datavar}_loaded} = $V{${entvar}}->load($V{${matchvar}}, undef);
  ok(defined $V{${datavar}_loaded}, '${entity.name} load: data');
`)
  }
}


const generateRemove: OpGen = (ctx, step, index) => {
  const { entity, flow, N } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const matchvar = step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? ''))
  const srcdatavar = step.i.srcdatavar ?? (ref + '_data')

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`  # REMOVE
`)
  if (needsEnt) {
    Content(`  $V{${entvar}} = $client->${entity.Name}(undef);
`)
  }
  // Always match the prior-created entity by id to avoid mock-order flakes.
  Content(`  $V{${matchvar}} = {
    'id' => $V{${srcdatavar}}{${rid(entity)}},
  };
${parentMatch(step, matchvar, entity, srcdatavar)}`)
  const checked = flowRemoveChecked(entity, step)
  if (checked) {
    Content(`  if (!$setup->{live}) {
    is(${N}Helpers::to_map($V{${entvar}}->load($V{${matchvar}}, undef)->data_get)->{${rid(entity)}}, $V{${srcdatavar}}{${rid(entity)}}, '${entity.name} remove: the record loads before');
  }
`)
  }
  Content(`  $V{${entvar}}->remove($V{${matchvar}}, undef);
  pass('${entity.name} remove: completed');
`)
  if (checked) {
    Content(`  if (!$setup->{live}) {
    eval { $V{${entvar}}->load($V{${matchvar}}, undef); 1 };
    ok(Scalar::Util::blessed($@) && $@->can('not_found') && $@->not_found, '${entity.name} remove: the removed record must not load');
  }
`)
  }
}


// The record field the entity's identity is read from, as a Perl hash key.
function rid(entity: any): string {
  const field = entityRecordIdField(entity)
  return /^[A-Za-z_]\w*$/.test(field) ? field : `'${field}'`
}


// `is` compares string forms, so a number matches the path value naming it;
// live, it compares only as the live entity harness does.
function liveDeclared(compares: boolean): string {
  return compares ? '' : ' unless $setup->{live}'
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  return 'id' === entityRecordIdField(entity) ? '' : `
  for my $fixture_rec (values %{ $entity_data->{existing}{'${entity.name}'} // {} }) {
    $fixture_rec->{${rid(entity)}} = $fixture_rec->{id}
      if ref $fixture_rec eq 'HASH' && defined $fixture_rec->{id};
  }
`
}


// A child's route names its parents, and an entity no earlier step has
// filled knows none of them, so the call itself gives each parent id. A live
// ENTID may key a parent by its field name, the fixture by its own name.
function perlLit(value: any): string {
  return 'string' === typeof value ? perlStringLiteral(value) : true === value ? '1' :
    false === value ? '0' : String(value)
}


// A live step sends each example its route requires and the step leaves unbound.
function liveFill(entity: any, step: any, matchvar: string, flow: any): string {
  const fills = liveStepExamples(entity, step, flow)
  const omit = liveUnrouted(entity, step, flow)
  return 0 === fills.length + omit.length ? '' : `  if ($setup->{live}) {
${fills.map(([k, ex]) => `    $V{${matchvar}}{'${k}'} = ${perlLit(ex)};\n`).join('')}${omit.map(([name, key]) =>
    `    delete $V{${matchvar}}{${perlLit(name)}} if ${unsupplied(key)};\n`).join('')}  }
`
}


// A binding the live route does not take is sent only as *_ENTID gives it.
function unsupplied(key: string): string {
  return `$setup->{synthetic_only} || !defined $setup->{idmap}{${perlLit(key)}}`
}


function parentMatch(step: any, matchvar: string, entity?: any, srcdatavar?: string): string {
  const own = null == srcdatavar ? [] : flowOwnIdParams(entity, step)
  return Object.entries(step.m || {})
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    .map(([key, val]: any) => own.includes(key) ?
      `  $V{${matchvar}}{'${key}'} = $V{${srcdatavar}}{'${key}'} // $V{${srcdatavar}}{${rid(entity)}};
` : `  $V{${matchvar}}{'${key}'} = $setup->{idmap}{'${key}'} // $setup->{idmap}{'${val}'};
`).join('')
}


// A load of a known record fills its route from that record, and from the
// step's binding where the record holds no scalar for it. A record only the
// fixture holds replaces the step's binding offline.
function loadMatch(entity: any, step: any, matchvar: string, srcdatavar: string): string {
  const route = flowLoadRoute(entity, step)
  if (null == route) {
    return parentMatch(step, matchvar, entity, null == entity.id ? undefined : srcdatavar)
  }
  if (route.offline) {
    const own = route.args.filter((arg) => null != arg.field)
    return parentMatch(step, matchvar) + (0 === own.length ? '' : `  if (!$setup->{live}) {
${own.map((arg) => `    {
      my $own = $V{${srcdatavar}}{'${arg.field}'};
      $V{${matchvar}}{'${arg.name}'} = $own if defined $own && !ref $own;
    }
`).join('')}  }
`)
  }
  return route.args.map((arg) => {
    const bound = arg.idmap.map((key) => `$setup->{idmap}{'${key}'}`).join(' // ')
    const own = `$V{${srcdatavar}}{'${arg.field}'}`
    return `  $V{${matchvar}}{'${arg.name}'} = ${null == arg.field ? bound :
      `(defined ${own} && !ref ${own}) ? ${own} : (${bound})`};
`
  }).join('')
}


const GENERATE_OP: Record<string, OpGen> = {
  create: generateCreate,
  list: generateList,
  update: generateUpdate,
  patch: generateUpdate,
  load: generateLoad,
  remove: generateRemove,
}


// A failed operation raises from a stream as it does from the operation: a
// transport failure, and a hook that rejects the call. A dying hook fires
// PreUnexpected, and under throw false the call returns undef. The caller's
// ctrl stays its own.
function failureTests(N: string, entity: ModelEntity): string {
  const Entity = entity.Name
  const Hook = N + 'EntityTest' + Entity + 'FailHook'
  return `
{
  package ${Hook};
  our @ISA = ('${N}BaseFeature');

  sub new {
    my ($class) = @_;
    my $self = ${N}BaseFeature::new($class);
    $self->{name} = 'failhook';
    $self->{unexpected} = 0;
    return $self;
  }

  sub init { }
  sub PreSpec { die "${entity.name} hook failed\\n" }
  sub PreUnexpected { $_[0]->{unexpected}++; return }
}

{
  my $offline = { net => { offline => 1 } };
  my $died = !eval {
    my $next = ${N}SDK->test($offline, undef)->${Entity}(undef)->stream('list', undef, undef);
    1 while defined $next->();
    1;
  };
  like($died ? "$@" : '', qr/offline/, '${entity.name}: a failed stream raises');

  ok(eval {
    my $next = ${N}SDK->test($offline, undef)->${Entity}(undef)
      ->stream('list', undef, { ctrl => { throw => 0 } });
    1 while defined $next->();
    1;
  }, '${entity.name}: under throw false a failed stream ends');

  if (${N}Config::shared_config()->{feature}{rbac}) {
    my $denied = ${N}SDK->test(undef,
      ${N}TestRunner::at_path({ feature => { rbac => { active => 1, rules => { '${entity.name}.list' => 'nobody' } } } }));
    my $denyerr = eval {
      my $next = $denied->${Entity}(undef)->stream('list', undef, undef);
      1 while defined $next->();
      undef;
    } // $@;
    is(ref $denyerr ? $denyerr->{code} : undef, 'rbac_denied',
      '${entity.name}: a denied stream raises');
  }
}

{
  my $explain = {};
  my $ctrl = { explain => $explain };
  my $next = ${N}SDK->test(undef, undef)->${Entity}(undef)
    ->stream('list', undef, { ctrl => $ctrl });
  1 while defined $next->();
  is_deeply([sort keys %$ctrl], ['explain'], '${entity.name}: the stream leaves the caller ctrl');
  ok($explain == $ctrl->{explain} && 0 < keys %$explain,
    '${entity.name}: the caller explain record is filled');
}

{
  my $hook = ${Hook}->new;
  my $client = ${N}TestRunner::extended_client({ feature => { test => { active => 1 } }, extend => [$hook] });

  my $err = eval { $client->${Entity}(undef)->list(undef, undef); undef } // $@;
  like("$err", qr/hook failed/, '${entity.name}: a dying hook fails the operation');
  ok(0 < $hook->{unexpected}, '${entity.name}: PreUnexpected fired');

  my $fired = $hook->{unexpected};
  my $out = eval { $client->${Entity}(undef)->list(undef, { throw => 0 }) };
  ok(!$@ && !defined $out, '${entity.name}: under throw false the call returns undef');
  ok($fired < $hook->{unexpected}, '${entity.name}: PreUnexpected fired under throw false');
}

{
  my $seed = { entity => { '${entity.name}' => { l1 => { id => 'l1' }, l2 => { id => 'l2' } } } };
  my $items = ${N}SDK->test($seed, undef)->${Entity}(undef)->list(undef, undef);
  # list resolves to one entity per record; data_get reads the record.
  is(scalar(@$items), 2, '${entity.name}: list answers each seeded record');
  my $entities = grep {
    Scalar::Util::blessed($_) && $_->can('data_get') && Voxgig::Struct::ismap($_->data_get)
  } @$items;
  is($entities, 2, '${entity.name}: each listed item is an entity carrying its record');
}
`
}


// An entity the caller lets go is freed, and so is one that ran the first of
// list and load its route parameters reach, with each entity a list made.
function freedTest(N: string, entity: ModelEntity): string {
  const freed = ['list', 'load'].map((op) => ({ op, params: routeParams((entity.op as any)?.[op]) }))
    .find(({ op, params }) => opReachable((entity.op as any)?.[op], params.map((p) => p.name)))
  const given = null == freed || 0 === freed.params.length ? 'undef' : '{ ' + freed.params
    .map((p) => perlStringLiteral(p.name) + ' => ' +
      ('string' === typeof p.value ? perlStringLiteral(p.value) : String(p.value))).join(', ') + ' }'
  const listed = 'list' === freed?.op

  return `
{
  my $client = ${N}SDK->test({ entity => { '${entity.name}' => { f1 => { id => 'f1' }, f2 => { id => 'f2' } } } },
    undef);
  my $made;
  {
    my $ent = $client->${entity.Name}(undef);
    $made = $ent;
    Scalar::Util::weaken($made);
  }
  ok(!defined $made, '${entity.name}: an entity the caller lets go is freed');
` + (null == freed ? '' : `
  my ($ran${listed ? ', @items' : ''});
  {
    my $ent = $client->${entity.Name}(undef);
    $ran = $ent;
    Scalar::Util::weaken($ran);
    ${listed ? 'my $out = ' : ''}eval { $ent->${freed.op}(${given}, undef) };${listed ? `
    @items = ref $out eq 'ARRAY' ? @$out : ();
    Scalar::Util::weaken($_) for @items;` : ''}
  }
  ok(!defined $ran, '${entity.name}: an entity that ran ${freed.op} is freed');
` + (!listed ? '' : (0 < freed.params.length ? '' : `  ok(scalar(@items), '${entity.name}: list made an entity');
`) + `  ok(!grep({ defined } @items), '${entity.name}: each entity list made is freed');
`)) + `}
`
}


// An invalid request fails with validate's own error, before it is sent.
function validateTest(N: string, entity: ModelEntity): string {
  const bad = invalidRequest(entity)
  if (null == bad) {
    return ''
  }
  const args = Object.entries(bad.args)
    .map(([k, v]) => perlStringLiteral(k) + ' => ' +
      ('string' === typeof v ? perlStringLiteral(v) : true === v ? '1' : String(v)))
    .join(', ')
  return `
SKIP: {
  skip('feature not present in this SDK: validate', 1)
    unless ${N}Config::shared_config()->{feature}{validate};
  my $client = ${N}SDK->test(undef, ${N}TestRunner::at_path({ feature => { validate => { active => 1 } } }));
  my $err = eval { $client->${entity.Name}(undef)->${bad.op}({ ${args} }, undef); undef } // $@;
  is(ref $err ? $err->{code} : undef, 'validate_failed',
    '${entity.name}: an invalid request fails with validate_failed');
}
`
}


// A create's path parameters are given on the entity, in the data or by the client's
// params option; in the data alone where the rest of the call names another route's. A
// parameter may have a secret's name, so the URL is read with cleaning off.
function routeTest(N: string, entity: ModelEntity): string {
  const params = routeParams((entity.op as any)?.create)
  if (0 === params.length) {
    return ''
  }
  const { rest, rivals } = routeCall((entity.op as any)?.create)
  const literal = (args: { name: string, value: string | number }[]) => 0 === args.length ? '{}' :
    '{ ' + args.map((p) => perlStringLiteral(p.name) + ' => ' +
      ('string' === typeof p.value ? perlStringLiteral(p.value) : String(p.value))).join(', ') + ' }'
  const E = entity.Name
  const open = 0 === rivals.length
  const alone = `create-route: ${entity.name}.create takes its route parameters from the data alone, ` +
    `as another route takes ${rivals.join(' and ')}`
  return `
{
  my $given = ${literal(params)};
  my $rest = ${literal(rest)};
  my $clean = { 'active' => 0 };
  my $client = ${N}SDK->test(undef, ${N}TestRunner::at_path({ 'clean' => $clean }));
${open ? `  my $dflt = ${N}SDK->test(undef, ${N}TestRunner::at_path({ 'clean' => $clean, 'params' => $given }));` :
      `  note(${perlStringLiteral(alone)});`}
  for my $call ([$client->${E}(undef), { %$given, %$rest }]${
      open ? `, [$client->${E}($given), $rest],\n    [$dflt->${E}(undef), $rest]` : ''}) {
    my ($ent, $data) = @$call;
    my $explain = {};
    is($ent->create({ %$data }, { explain => $explain }), $ent,
      '${entity.name}: create takes its route parameters from ${open ? 'the entity, the data or the params option' : 'the data'}');
    my $url = $explain->{fetchdef}{url} // '';
    my @missing = grep { index($url, "$_") < 0 } values %$given;
    ok(!@missing, '${entity.name}: create reaches the route its parameters fill') or diag($url);
  }
}
`
}


// A direct() call of the create's route, written as the API names its
// placeholders, takes them from the params option under the model's names.
function directRouteTest(model: Model, entity: ModelEntity): string {
  const path = routeDirectPath(model, (entity.op as any)?.create)
  if ('' === path) {
    return ''
  }
  const given = '{ ' + routeParams((entity.op as any)?.create).map((p) => perlStringLiteral(p.name) + ' => ' +
    ('string' === typeof p.value ? perlStringLiteral(p.value) : String(p.value))).join(', ') + ' }'
  return `
{
  my $given = ${given};
  my $url = (eval { ${model.const.Name}SDK->test(undef, ${model.const.Name}TestRunner::at_path({ 'params' => $given }))
    ->prepare({ 'path' => ${perlStringLiteral(path)}, 'method' => 'GET' }) } || {})->{url} // '';
  my @missing = grep { index($url, "$_") < 0 } values %$given;
  ok(!@missing, '${entity.name}: direct() takes its route parameters from the params option')
    or diag("$url $@");
}
`
}


// A list response is checked record by record, not entity by entity.
function validateListTest(N: string, entity: ModelEntity): string {
  const seeds = validateSeeds(entity)
  if (null == seeds) {
    return ''
  }
  const seed = (rec: Record<string, any>) =>
    '{ entity => { ' + perlStringLiteral(entity.name) + ' => { v1 => { ' +
    Object.entries(rec).map(([k, v]) => perlStringLiteral(k) + ' => ' +
      ('string' === typeof v ? perlStringLiteral(v) : String(v))).join(', ') +
    ' } } } }'
  return `
SKIP: {
  skip('feature not present in this SDK: validate', ${null == seeds.invalid ? 1 : 2})
    unless ${N}Config::shared_config()->{feature}{validate};
  my $opts = ${N}TestRunner::at_path({ feature => { validate => { active => 1, request => 0, response => 1 } } });
  my $listed = eval {
    ${N}SDK->test(${seed(seeds.valid)}, $opts)->${entity.Name}(undef)->list(undef, undef)
  };
  is_deeply([map { $_->data_get->{id} } @{ $listed // [] }], ['v1'],
    '${entity.name}: validate checks each listed record') or diag("$@");
${null == seeds.invalid ? '' : `  my $err = eval {
    ${N}SDK->test(${seed(seeds.invalid)}, $opts)->${entity.Name}(undef)->list(undef, undef); undef
  } // $@;
  is(ref $err ? $err->{code} : undef, 'validate_failed',
    '${entity.name}: a mistyped listed record fails with validate_failed');
`}}
`
}


export {
  TestEntity
}
