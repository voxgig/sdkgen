
import { cmp, each, File, Content, fact, featureDocs, entitySession } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { fileSeed } from './fileexample_perl'
import { perlStringLiteral } from './utility_perl'


function perlData(v: any): string {
  if (null == v) return 'undef'
  if ('boolean' === typeof v) return v ? '1' : '0'
  if ('number' === typeof v) return String(v)
  if ('string' === typeof v) return perlStringLiteral(v)
  if (Array.isArray(v)) return '[' + v.map(perlData).join(', ') + ']'
  return '{ ' + Object.keys(v).map((k) => perlStringLiteral(k) + ' => ' + perlData(v[k])).join(', ') + ' }'
}


const ReadmeExamplesTest = cmp(function ReadmeExamplesTest(props: any) {
  const { target, ctx$: { model } } = props
  // The root README where the run writes one beside this target, and the
  // target's own documents where it writes them.
  const link = fact(target, 'link').readme
  const own = fact(target, 'phase').readme
  if ('' === link && !own) {
    return
  }

  const Name = model.const.Name
  const sdkClass = Name + 'SDK'

  // Entity accessor ($client->Name) => lowercase fixture storage key.
  const entities = each(getModelPath(model, `main.${KIT}.entity`))
    .filter((e: any) => e && e.active !== false)
  const entityLines = entities
    .map((e: any) => `  '${nom(e, 'Name')}' => '${e.name}',`)
    .join('\n')

  // The declared identity field of each entity that names one other than
  // `id`, by fixture key: the mock keys a record by it, so the seed does too.
  const idFieldLines = entities
    .filter((e: any) => 'string' === typeof e.id?.field && '' !== e.id.field && 'id' !== e.id.field)
    .map((e: any) => `  '${e.name}' => '${String(e.id.field).replace(/[\\']/g, '\\$&')}',`)
    .join('\n')

  const files = fileSeed(model, entities.filter((e: any) => 'string' === typeof e.name), target)
  const sessions = entities.filter((e: any) => null != entitySession(e))
    .map((e: any) => nom(e, 'Name')).sort()
  const sdkopts = featureDocs(model, target).some((f: any) => 'binary' === f.name) ?
    ", { 'feature' => { 'binary' => { 'active' => 1 } } }" : ''

  // Perl test files use the `.t` extension (run by `prove`), not target.ext
  // (`pl`); this component is invoked inside the `t/` folder by Test_perl.
  File({ name: 'readme_examples.t' }, () => {

    Content(`#!perl
# ${Name} SDK - documentation example COMPLETENESS gate.
#
# Guarantees every fenced perl code example across ALL THREE package docs is
# unit-tested. Reads the root ../README.md, the Perl ../README.md, and
# ../REFERENCE.md, extracts every fenced perl block (tagged by source doc +
# index) and enforces:
#
#   1. SYNTAX - 'perl -c' on every block (SDK lib on \@INC).
#   2. RUN    - every RUNNABLE block (constructs the SDK, drives \$client, or
#      performs an entity op) is EXECUTED offline in seeded test mode
#      (${sdkClass}->test) against the real SDK. Captured output is scanned for
#      a real perl-level error (undefined subroutine, no such method, ...)
#      REGARDLESS of exit code, so a bug an example's own eval swallows and
#      prints cannot slip through. Expected not-found domain errors are
#      tolerated. Each block runs in a directory of its own, removed after,
#      since a file example writes where it runs. A block that drives an
#      upload session is syntax-checked only: the mock answers no session.
#   3. COMPLETENESS - every block is partitioned into exactly one of
#      {executed, syntaxchecked-nonrunnable, syntaxchecked-session,
#      illustration}; the counts must sum
#      to the total. A runnable-looking block that was not executed belongs to
#      no bucket and FAILS the gate.
#
# Perl is dynamically typed, so syntax + actually running every example is the
# strongest check available without a live server.

use strict;
use warnings;
use Test::More;
use File::Temp ();
use File::Basename ();
use File::Spec ();
use File::Path ();
use Cwd ();
use Data::Dumper ();

my $TEST_DIR = File::Basename::dirname(Cwd::abs_path(__FILE__));
my $PKG_ROOT = Cwd::abs_path(File::Spec->catdir($TEST_DIR, '..'));
my $LIB = File::Spec->catdir($PKG_ROOT, 'lib');

# The three documentation sources this gate covers.
my %DOCS = (
${'' === link ? '' : `  'root README'    => File::Spec->catfile($PKG_ROOT, ${link.split('/').map((seg: string) => "'" + seg + "'").join(', ')}),
`}${own ? `  'perl README'    => File::Spec->catfile($PKG_ROOT, 'README.md'),
  'perl REFERENCE' => File::Spec->catfile($PKG_ROOT, 'REFERENCE.md'),
` : ''});

my $SDK_CLASS = '${sdkClass}';

# Entity accessor (\$client->Name) => fixture storage key (lowercase name).
my %ENTITIES = (
${entityLines}
);

# Fixture key => the entity's declared identity field, where it is not "id".
my %ID_FIELDS = (
${idFieldLines}
);

# Fixture key => the records a file example addresses, by id.
my %FILE_RECORDS = %{ +${perlData(files.entity)} };

# Fixture key => the slot content those records hold.
my %FILE_BINARY = %{ +${perlData(files.binary)} };

# The simulated network the seed adds, where a file example resumes a download.
my %FILE_NET = %{ +${perlData(files.net ?? {})} };

# A block that drives an upload session, which the mock does not answer.
my $SESSION_CALL = ${0 === sessions.length ? 'undef' :
    'qr/\\$client->(?:' + sessions.join('|') + ')\\b[\\s\\S]*->(?:send|resume)\\b/'};

# The client options every seeded constructor adds.
my $SDK_OPTS = ${perlStringLiteral(sdkopts)};

# Documented SDK method names - used only to recognise the NARROW
# signature/method-table "illustration" class.
my @METHODS = qw(options_map get_utility prepare direct data_get data_set match_get match_set make get_name);

# Perl-level errors that indicate a real bug in a documented example (as
# opposed to an expected not-found / domain error, which is tolerated).
my $FATAL = qr/Can't locate object method|Can't locate \\S+ in \\@INC|Undefined subroutine|Not a HASH reference|Not an ARRAY reference|Not a CODE reference|Not a SCALAR reference|Can't use string \\(.*?\\) as a? \\w+ ref|Can't use an undefined value as a? \\w+ reference|Can't call method .* on (?:an undefined value|unblessed reference)|Global symbol .* requires explicit package|Bareword .* not allowed|syntax error|Modification of a read-only value/;

# The one error a snippet may leave uncaught: the not-found a test-mode call
# gets for a record the mock does not hold.
my $NOT_FOUND = qr/\\b404\\b|not found/i;

my $FENCE = chr(96) x 3;

my @TMPFILES;
END { unlink @TMPFILES if @TMPFILES }


sub read_doc {
  my ($path) = @_;
  return undef unless -e $path;
  open my $fh, '<:encoding(UTF-8)', $path or return undef;
  local $/;
  my $c = <$fh>;
  close $fh;
  return $c;
}


# Extract every fenced perl block from a document. Split on the fence: odd
# segments are the inside of a fenced block (info string on the first line,
# then code). Only blocks whose info string is exactly "perl" are returned, so
# other-language and plain fences are skipped.
sub blocks_in {
  my ($text) = @_;
  my @blocks;
  my @parts = split /\\Q$FENCE\\E/, $text, -1;
  for (my $i = 1; $i < @parts; $i += 2) {
    my @lines = split /\\n/, $parts[$i], -1;
    my $info = defined $lines[0] ? $lines[0] : '';
    $info =~ s/^\\s+|\\s+$//g;
    if ('perl' eq $info) {
      shift @lines;
      push @blocks, join("\\n", @lines);
    }
  }
  return @blocks;
}


sub all_blocks {
  my @all;
  for my $label (sort keys %DOCS) {
    my $text = read_doc($DOCS{$label});
    next unless defined $text;
    my $i = 0;
    for my $code (blocks_in($text)) {
      push @all, { doc => $label, n => $i, code => $code };
      $i++;
    }
  }
  return @all;
}


# --- classification --------------------------------------------------------

# A block is RUNNABLE when it constructs the SDK, drives \$client, or performs
# an entity operation. Every runnable block MUST be executed.
sub runnable {
  my ($b) = @_;
  return 0 if session($b);
  return 1 if $b =~ /\\Q$SDK_CLASS\\E->(?:new|test)\\b/;
  return 1 if $b =~ /\\\$client\\b/;
  return 1 if $b =~ /->(?:load|list|create|update|patch|remove)\\b/;
  return 0;
}


sub session {
  my ($b) = @_;
  return defined $SESSION_CALL && $b =~ $SESSION_CALL ? 1 : 0;
}


# A block "mentions the SDK" when it references \$client, the SDK class, an
# entity accessor, or an entity operation.
sub looks_sdk {
  my ($b) = @_;
  return 1 if $b =~ /\\\$client\\b/;
  return 1 if $b =~ /\\b\\Q$SDK_CLASS\\E\\b/;
  return 1 if $b =~ /->(?:load|list|create|update|patch|remove)\\b/;
  for my $name (keys %ENTITIES) {
    return 1 if $b =~ /->\\Q$name\\E\\b/;
  }
  return 0;
}


# NARROW illustration class: a non-runnable block that references the SDK class
# or a documented method NAME as a signature, and never uses \$client.
sub illustration {
  my ($b) = @_;
  return 0 if runnable($b);
  return 0 if $b =~ /\\\$client\\b/;
  return 1 if $b =~ /\\b\\Q$SDK_CLASS\\E\\b/;
  for my $m (@METHODS) {
    return 1 if $b =~ /\\b\\Q$m\\E\\s*\\(/;
  }
  return 0;
}


sub classify {
  my ($b) = @_;
  return 'syntaxchecked_session' if session($b);
  return 'executed' if runnable($b);
  return 'illustration' if illustration($b);
  return 'syntaxchecked_nonrunnable' unless looks_sdk($b);
  return 'unclassified';
}


# --- execution -------------------------------------------------------------

# Build the SDK test option (as Perl source) for the entities a block
# references, falling back to seeding all entities when none are named: one
# record each, the records a file example addresses, and their slot content.
sub fixtures_literal {
  my ($block) = @_;
  my %refs;
  for my $name (sort keys %ENTITIES) {
    $refs{$name} = $ENTITIES{$name} if $block =~ /->\\Q$name\\E\\b/;
  }
  %refs = %ENTITIES unless %refs;
  my %entity;
  my %binary;
  for my $storage (values %refs) {
    my $record = { 'id' => 'test01' };
    $record->{ $ID_FIELDS{$storage} } = 'test01' if exists $ID_FIELDS{$storage};
    $entity{$storage} = { 'test01' => $record, %{ $FILE_RECORDS{$storage} || {} } };
    $binary{$storage} = $FILE_BINARY{$storage} if exists $FILE_BINARY{$storage};
  }
  my $seed = { 'entity' => \\%entity };
  $seed->{binary} = \\%binary if %binary;
  $seed->{net} = \\%FILE_NET if %binary && %FILE_NET;
  local $Data::Dumper::Terse = 1;
  local $Data::Dumper::Indent = 0;
  local $Data::Dumper::Sortkeys = 1;
  return Data::Dumper::Dumper($seed);
}


# Rewrite a runnable block into an executable offline test-mode program: the
# SDK lib is put on \@INC by absolute path; any real ->new/->test constructor,
# its argument list matched to the parenthesis that balances it, becomes
# ${sdkClass}->test(<fixtures>); a block that only uses \$client gets such a
# constructor prepended.
sub to_runner {
  my ($block) = @_;
  my $fixtures = fixtures_literal($block);
  my $body;
  if ($block =~ /\\Q$SDK_CLASS\\E->(?:new|test)\\b/) {
    ($body = $block) =~ s/\\Q$SDK_CLASS\\E->(?:new|test)(?:\\s*(?<args>\\((?:[^()]++|(?&args))*\\)))?/$SDK_CLASS->test($fixtures$SDK_OPTS)/g;
  }
  else {
    $body = "my \\\$client = $SDK_CLASS->test($fixtures$SDK_OPTS);\\n" . $block;
  }
  return "use lib '$LIB';\\nuse $SDK_CLASS;\\n" . $body;
}


sub write_temp {
  my ($source) = @_;
  my ($fh, $path) = File::Temp::tempfile(
    'readme_XXXXXX', SUFFIX => '.pl', DIR => File::Spec->tmpdir, UNLINK => 0);
  binmode($fh, ':encoding(UTF-8)');
  print $fh $source;
  close $fh;
  push @TMPFILES, $path;
  return $path;
}


# --- tests -----------------------------------------------------------------

my @BLOCKS = all_blocks();

ok(scalar(@BLOCKS) > 0, 'docs contain perl examples');


# 1. SYNTAX gate: every documented perl block must compile.
{
  my @failures;
  for my $blk (@BLOCKS) {
    my $path = write_temp($blk->{code});
    my $out = qx{"$^X" -I"$LIB" -c "$path" 2>&1};
    if (0 != $?) {
      push @failures, "$blk->{doc} #$blk->{n}:\\n$out\\n$blk->{code}";
    }
  }
  is(scalar(@failures), 0, 'all perl doc blocks have valid syntax')
    or diag(join("\\n\\n", @failures));
}


# 2. RUN gate: every runnable perl block executes offline without a FATAL
# perl-level error (even one an example's eval swallows and prints), and dies
# of nothing but a not-found.
{
  my $ran = 0;
  my @failures;
  for my $blk (@BLOCKS) {
    next unless runnable($blk->{code});
    $ran++;
    my $path = write_temp(to_runner($blk->{code}));
    # A file example writes where it runs: a directory of its own.
    my $home = Cwd::getcwd();
    my $run = File::Temp::tempdir('readme_run_XXXXXX', DIR => File::Spec->tmpdir);
    chdir $run or die "cannot enter $run: $!";
    my $out = qx{"$^X" -I"$LIB" "$path" 2>&1};
    my $status = $?;
    chdir $home or die "cannot return to $home: $!";
    File::Path::remove_tree($run);
    $? = $status;
    my $uncaught = 0 != $? && $out !~ $NOT_FOUND;
    if ($out =~ $FATAL || $uncaught) {
      push @failures, "$blk->{doc} #$blk->{n} (exit @{[ $? >> 8 ]}):\\n$out\\n$blk->{code}";
    }
  }
  ok($ran > 0, 'at least one runnable perl example executed');
  is(scalar(@failures), 0, 'perl doc examples run offline without programming errors')
    or diag(join("\\n\\n", @failures));
}


# 3. COMPLETENESS gate: every block is executed, syntaxchecked-nonrunnable,
# syntaxchecked-session, or a narrow illustration - nothing is silently
# dropped.
{
  my %buckets = (
    executed => [], syntaxchecked_nonrunnable => [], syntaxchecked_session => [],
    illustration => [], unclassified => []);
  my %per_doc;
  for my $blk (@BLOCKS) {
    my $cls = classify($blk->{code});
    push @{ $buckets{$cls} }, $blk;
    $per_doc{$blk->{doc}} ||= { total => 0, executed => 0, syntaxchecked_nonrunnable => 0,
      syntaxchecked_session => 0, illustration => 0, unclassified => 0, ran => [], session => [] };
    $per_doc{$blk->{doc}}{total}++;
    $per_doc{$blk->{doc}}{$cls}++;
    push @{ $per_doc{$blk->{doc}}{ran} }, $blk->{n} if 'executed' eq $cls;
    push @{ $per_doc{$blk->{doc}}{session} }, $blk->{n} if 'syntaxchecked_session' eq $cls;
  }

  for my $doc (sort keys %per_doc) {
    my $c = $per_doc{$doc};
    note(sprintf('%-16s total=%d executed=%d syntaxchecked=%d illustration=%d%s',
      $doc, $c->{total}, $c->{executed}, $c->{syntaxchecked_nonrunnable} + $c->{syntaxchecked_session},
      $c->{illustration}, $c->{unclassified} ? ' UNCLASSIFIED=' . $c->{unclassified} : ''));
    note(sprintf('%-16s executed blocks %s%s', $doc,
      @{ $c->{ran} } ? join(', ', @{ $c->{ran} }) : 'none',
      @{ $c->{session} } ? '; syntax-checked only, as the mock answers no upload session: '
        . join(', ', @{ $c->{session} }) : ''));
  }

  my @unclassified = map { "$_->{doc} #$_->{n}:\\n$_->{code}" } @{ $buckets{unclassified} };
  is(scalar(@unclassified), 0,
    'no runnable-looking perl block was left unexecuted')
    or diag(join("\\n\\n", @unclassified));

  my $total = scalar(@BLOCKS);
  my $sum = scalar(@{ $buckets{executed} })
    + scalar(@{ $buckets{syntaxchecked_nonrunnable} })
    + scalar(@{ $buckets{syntaxchecked_session} })
    + scalar(@{ $buckets{illustration} });
  is($sum, $total,
    'every perl block is executed, syntaxchecked-nonrunnable, or illustration');

  ok(scalar(@{ $buckets{executed} }) > 0, 'at least one executed perl example');
}


done_testing();
`)
  })
})


export {
  ReadmeExamplesTest
}
