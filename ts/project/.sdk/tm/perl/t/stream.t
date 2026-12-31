#!perl
# ProjectName SDK entity stream() test
#
# Exercises the generated entity-base stream(action, args, callopts) method.
# stream() runs an operation through the full pipeline and returns an
# ITERATOR coderef (call it repeatedly; undef when exhausted). With the
# streaming feature active the result carries an incremental iterator and
# stream() yields from it (honouring chunk.size); otherwise it falls back to
# yielding the materialised items, so stream() always yields. API-agnostic:
# it discovers an entity a bare list call reaches from the config and seeds it
# via the test mock.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Scalar::Util ();
use Cwd ();

use ProjectNameSDK;
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

# True when this SDK was generated with the named feature.
sub has_feature {
  my ($name) = @_;
  my $f = ProjectNameConfig::make_config()->{feature};
  return (Voxgig::Struct::ismap($f) && defined $f->{$name}) ? 1 : 0;
}

# The name of an entity whose `list` a bare call reaches: by a point with no
# action, no required params and an answer that is a record's.
sub find_list_entity {
  my $config = ProjectNameConfig::make_config();
  my $entities = ProjectNameHelpers::to_map(
    ProjectNameHelpers::gp($config, 'entity')) || {};
  for my $name (sort keys %$entities) {
    my $points = ProjectNameHelpers::gpath($config, "entity.$name.op.list.points");
    next unless Voxgig::Struct::islist($points);
    for my $p (@$points) {
      my $select = ProjectNameHelpers::to_map(ProjectNameHelpers::gp($p, 'select'));
      next if defined ProjectNameHelpers::gp($select, '$action')
        || 'raw' eq (ProjectNameHelpers::gpath($p, 'response.kind') // '');
      my $params = ProjectNameHelpers::gpath($p, 'args.params');
      my $reqd = Voxgig::Struct::islist($params)
        ? scalar(grep { ProjectNameHelpers::is_true($_->{reqd}) } @$params)
        : 0;
      return $name if 0 == $reqd;
    }
  }
  return undef;
}

sub drain {
  my ($iter) = @_;
  my @seen;
  while (defined(my $item = $iter->())) {
    push @seen, $item;
  }
  return \@seen;
}

my $entname = find_list_entity();

SKIP: {
  skip('no entity in this SDK has a list a bare call reaches', 1) unless defined $entname;

  my $method = ProjectNameTestRunner::accessors(ProjectNameSDK->test(undef, undef))->{$entname}
    // die "no accessor of this client makes $entname\n";

  # Seed three items for the discovered entity via the test mock. The mock's
  # init walk sets each record id to its map key.
  my $seed = {
    $entname => {
      'S1' => { 'id' => 'S1', 'name' => 'one' },
      'S2' => { 'id' => 'S2', 'name' => 'two' },
      'S3' => { 'id' => 'S3', 'name' => 'three' },
    },
  };

  # --- Fallback: no streaming feature -> materialised items. ---
  {
    my $sdk = ProjectNameSDK->test({ 'entity' => $seed }, undef);
    my $ent = $sdk->$method(undef);
    my $iter = eval { $ent->stream('list', {}, undef) };
    unless (is(ref $iter, 'CODE', 'stream returns an iterator coderef')) {
      diag($@);
      last SKIP;
    }
    my $seen = drain($iter);
    is(scalar @$seen, 3, 'stream fallback yields all materialised items');
    ok((grep { Voxgig::Struct::ismap($_) && ($_->{id} // '') eq 'S2' } @$seen),
      'stream fallback yields bare record hashrefs');
  }

  # --- Streaming active: yields from the streaming feature's iterator. ---
  if (has_feature('streaming')) {
    {
      my $sdk = ProjectNameSDK->test(
        { 'entity' => $seed },
        ProjectNameTestRunner::at_path({ 'feature' => { 'streaming' => {
          'active' => Voxgig::Struct::JTRUE() } } }));
      my $ent = $sdk->$method(undef);
      my $seen = drain($ent->stream('list', {}, undef));
      is(scalar @$seen, 3, 'stream (streaming active) yields all items');
      ok((grep { Voxgig::Struct::ismap($_) && ($_->{id} // '') eq 'S3' } @$seen),
        'stream (streaming active) yields bare records');
    }

    # chunk.size groups items into arrayref batches: 3 items / 2 -> [2, 1].
    {
      my $sdk = ProjectNameSDK->test(
        { 'entity' => $seed },
        ProjectNameTestRunner::at_path({ 'feature' => { 'streaming' => {
          'active' => Voxgig::Struct::JTRUE(), 'chunk' => { 'size' => 2 } } } }));
      my $ent = $sdk->$method(undef);
      my $batches = drain($ent->stream('list', {}, undef));
      is(scalar @$batches, 2, 'stream chunk.size groups items into 2 batches');
      is(scalar @{ $batches->[0] }, 2, 'stream chunk.size first batch size 2');
      is(scalar @{ $batches->[1] }, 1, 'stream chunk.size final batch size 1');
    }

    # signal cancels iteration between yields.
    {
      my $sdk = ProjectNameSDK->test(
        { 'entity' => $seed },
        ProjectNameTestRunner::at_path({ 'feature' => { 'streaming' => {
          'active' => Voxgig::Struct::JTRUE() } } }));
      my $ent = $sdk->$method(undef);
      my $cancel = 0;
      my $iter = $ent->stream('list', {}, { 'signal' => sub { $cancel } });
      ok(defined $iter->(), 'stream signal: first item yielded before cancel');
      $cancel = 1;
      ok(!defined $iter->(), 'stream signal stops iteration when aborted');
    }
  }
  else {
    note('feature "streaming" not present; fallback path only');
  }
}

done_testing();
