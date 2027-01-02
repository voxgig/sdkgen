
import {
  cmp, each, File, Content, fact, featureDocs, entitySession, optionPairs, optionPath,
  ownFetchLoad, exampleParts,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { LANG } from './Language_perl'
import { fileSeed } from './fileexample_perl'
import { perlObject, perlStringLiteral } from './utility_perl'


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
    ', ' + perlObject(optionPairs(model, [['feature.binary.active', '1']])) : ''
  const authActive = optionPath(model, 'auth.active')
  const credhint = 'Pass the credential it names' + (null == authActive ? '.' :
    ', or set ' + authActive + ' to false for a client that calls only operations needing none.')
  const kit = model.main[KIT]
  const credentials = [...new Set([fact(kit, 'auth'), ...fact(kit, 'schemes')]
    .flatMap((s: any) => s.needs))].sort()
  // The call on a client that a block gives a transport of its own.
  const ownFetch = ownFetchLoad(model)
  const ownCall = null == ownFetch ? null :
    exampleParts(LANG, { model, ent: ownFetch.ent, op: 'load', idF: ownFetch.idF })
  const ownLoad = null == ownCall ? 'undef' : `${ownCall.factory}->load(${ownCall.arg})->data_get`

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
#   1. SYNTAX - every block compiles in this process, as the body of a sub
#      nothing calls (SDK lib on \@INC).
#   2. RUN    - every RUNNABLE block (constructs the SDK, drives \$client, or
#      performs an entity op) is EXECUTED offline in test mode against the real
#      SDK. A mock client the block makes itself, ${sdkClass}->test(...), runs
#      as printed; any other is seeded. Captured output is scanned for
#      a real perl-level error (undefined subroutine, no such method, ...)
#      REGARDLESS of exit code, so a bug an example's own eval swallows and
#      prints cannot slip through. Expected not-found domain errors are
#      tolerated, except in a block that makes its own mock client, which must
#      seed what it loads, or in a file example, whose record and content are
#      seeded. Each block runs in a directory of its own, removed after,
#      since a file example writes where it runs. A block that drives an
#      entity which is an upload session other than one in parts is
#      syntax-checked only: the mock answers no such session. Each
#      ${sdkClass}->new the block runs is also built as written, outside
#      test mode, and a client the SDK refuses with its own error FAILS the
#      block: a reader running it would get that error. An environment
#      variable the block reads, unset here, and a credential option it passes
#      empty, hold a placeholder for that build. A construction whose
#      arguments are all names the block never assigns is a signature, and
#      runs seeded only; one whose arguments cannot be evaluated here, or that
#      fails with any other error, is not judged. Where the options give the
#      client a transport of the block's own, an operation on that client must
#      read the record that direct reads, or the block FAILS.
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
use JSON::PP ();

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

# A block that drives an entity which is an upload session, which the mock does not
# answer, but for one in parts.
my $SESSION_CALL = ${0 === sessions.length ? 'undef' :
    'qr/\\$client->(?:' + sessions.join('|') + ')\\b[\\s\\S]*->(?:send|resume)\\b/'};

# The client options every seeded constructor adds.
my $SDK_OPTS = ${perlStringLiteral(sdkopts)};

# The options a scheme of this SDK authenticates with. A block's own
# construction is built as written; where it passes one of these empty, or
# reads an environment variable unset here, that build gets $PLACEHOLDER: a
# reader has the real value.
my @CREDENTIALS = qw(${credentials.join(' ')});
my $PLACEHOLDER = 'readme-placeholder';
my $BUILT = '@@VOXBUILT';
my $REFUSED = '@@VOXREFUSED ';
my $UNJUDGED = '@@VOXUNJUDGED';
my $READ = '@@VOXREAD';
my $MISREAD = '@@VOXMISREAD ';

# Where the options hold a transport of the block's own.
my @FETCH_AT = (${(ownFetch?.at ?? []).map(perlStringLiteral).join(', ')});

# Documented SDK method names - used only to recognise the NARROW
# signature/method-table "illustration" class.
my @METHODS = qw(options get_utility prepare direct data_get data_set match_get match_set make get_name);

# Perl-level errors that indicate a real bug in a documented example (as
# opposed to an expected not-found / domain error, which is tolerated).
my $FATAL = qr/Can't locate object method|Can't locate \\S+ in \\@INC|Undefined subroutine|Not a HASH reference|Not an ARRAY reference|Not a CODE reference|Not a SCALAR reference|Can't use string \\(.*?\\) as a? \\w+ ref|Can't use an undefined value as a? \\w+ reference|Can't call method .* on (?:an undefined value|unblessed reference)|Global symbol .* requires explicit package|Bareword .* not allowed|syntax error|Modification of a read-only value/;

# The one error a snippet may leave uncaught: the not-found a test-mode call
# gets for a record the mock does not hold.
my $NOT_FOUND = qr/\\b404\\b|not found/i;

# A file's handle, not the client's builder of the same name, or an upload. A file
# example's record is seeded, so a not-found there fails, as it does in a block that
# makes its own mock client.
my $FILE_HANDLE = qr/(?<!\\$client)->binary\\b|->send\\(/;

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
  # The file of an upload can go to a record of another entity.
  %refs = %ENTITIES if !%refs || 0 <= index $block, '->send(';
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
# SDK lib is put on \\@INC by absolute path; a mock client the block makes
# itself, ->test, stays as printed; any ->new or signature, its argument list
# matched to the parenthesis that balances it, becomes
# ${sdkClass}->test(<fixtures>), each ->new but a signature built as written
# first; a block that only uses \\$client gets such a constructor prepended.
# Answers the program, and how many signatures and mock clients of its own it
# holds.
sub to_runner {
  my ($block) = @_;
  my $fixtures = fixtures_literal($block);
  my $seeded = "$SDK_CLASS->test($fixtures$SDK_OPTS)";
  my %held = (signatures => 0, mocks => 0);
  my $body;
  if ($block =~ /\\Q$SDK_CLASS\\E->(?:new|test)\\b/) {
    ($body = $block) =~ s{\\Q$SDK_CLASS\\E->(?<how>new|test)(?:\\s*(?<args>\\((?:[^()]++|(?&args))*\\)))?}
      {constructor($&, $+{how}, $+{args} // '()', $block, $seeded, \\%held)}ge;
  }
  else {
    $body = "my \\$client = $seeded;\\n" . $block;
  }
  return ("use lib '$LIB';\\nuse $SDK_CLASS;\\n" . as_written($block, $seeded) . $body, \\%held);
}


# A constructor as the runner calls it: seeded for a signature, as printed for
# any other ->test, else built as written over a thunk of its own arguments.
sub constructor {
  my ($call, $how, $args, $block, $seeded, $held) = @_;
  my $inner = substr($args, 1, -1);
  if (signature($inner, $block)) {
    $held->{signatures}++ if 'new' eq $how;
    return $seeded;
  }
  if ('test' eq $how) {
    $held->{mocks}++;
    return $call;
  }
  return '$::readme_as_written->(sub { (' . $inner . ') })';
}


# A construction whose arguments are all names the block never assigns is a
# signature, the parameters named under its heading.
sub signature {
  my ($inner, $block) = @_;
  my @args = split /,/, $inner, -1;
  return 0 unless @args;
  for my $arg (@args) {
    return 0 unless $arg =~ /\\A\\s*([\\$%@]?)([A-Za-z_]\\w*)\\s*\\z/ && 'undef' ne $2;
    my $name = quotemeta($1 . $2);
    return 0 if $block =~ /$name\\s*=(?![=~>])|\\b(?:my|our|local|state)\\s*\\(?[^;=]*$name\\b|\\bforeach?\\s+(?:my\\s+)?$name\\b/;
  }
  return 1;
}


# The build as written, and a placeholder for each environment variable the
# block reads that is unset here.
sub as_written {
  my ($block, $seeded) = @_;
  my %seen;
  my $env = join '', map {
    "\\$ENV{'$_'} = '$PLACEHOLDER' unless defined \\$ENV{'$_'} && length \\$ENV{'$_'};\\n"
  } grep { !$seen{$_}++ } ($block =~ /\\$ENV\\{\\s*['"]?(\\w+)['"]?\\s*\\}/g);
  my $helper = <<'HELPER';
$::readme_as_written = sub {
  my ($thunk) = @_;
  my @args;
  unless (eval { @args = $thunk->(); 1 }) {
    print "\\n", __UNJUDGED__, "\\n";
    return __SEEDED__;
  }
  if ('HASH' eq ref $args[0]) {
    my %given = %{ $args[0] };
    for my $name (@{ __CREDENTIALS__ }) {
      $given{$name} = __PLACEHOLDER__
        if exists $given{$name} && (!defined $given{$name} || '' eq $given{$name});
    }
    $args[0] = \\%given;
  }
  my $client;
  if (eval { $client = __SDKCLASS__->new(@args); 1 }) {
    print "\\n", __BUILT__, "\\n";
    $::readme_read->($client, $args[0]);
  }
  else {
    my $err = $@;
    if (Scalar::Util::blessed($err) && 'HASH' eq Scalar::Util::reftype($err) && $err->{is_sdk_error}
      && defined $err->{code} && '' ne $err->{code}) {
      my $said = "$err->{code}: $err";
      $said =~ s/\\s+\\z//;
      print "\\n", __REFUSED__, JSON::PP->new->ascii->allow_nonref->encode($said), "\\n";
    }
    else {
      print "\\n", __UNJUDGED__, "\\n";
    }
  }
  return __SEEDED__;
};
# A client on a transport of the block's own reads by an operation the record
# that direct reads.
$::readme_read = sub {
  my ($client, $options) = @_;
  my @at = @{ __FETCHAT__ };
  my $fetch = @at ? $options : undef;
  $fetch = 'HASH' eq ref $fetch ? $fetch->{$_} : undef for @at;
  my $said = defined $fetch ? $client->direct({ 'path' => '/', 'method' => 'GET' })->{data} : undef;
  return unless 'HASH' eq ref $said && %$said;
  my $record;
  unless (eval { $record = ${ownLoad}; 1 }) {
    print "\\n", __UNJUDGED__, "\\n";
    return;
  }
  my $json = JSON::PP->new->ascii->canonical->allow_nonref;
  my %read = 'HASH' eq ref $record ? map { $_ => $record->{$_} } grep { exists $record->{$_} } keys %$said : ();
  my ($answered, $kept) = ($json->encode($said), $json->encode(\\%read));
  print "\\n", ($answered eq $kept ? __READ__ : __MISREAD__ . "answered $answered, read $kept"), "\\n";
};
HELPER
  my %fill = (
    __CREDENTIALS__ => '[' . join(', ', map { "'$_'" } @CREDENTIALS) . ']',
    __PLACEHOLDER__ => "'$PLACEHOLDER'",
    __SDKCLASS__ => $SDK_CLASS,
    __BUILT__ => "'$BUILT'",
    __REFUSED__ => "'$REFUSED'",
    __UNJUDGED__ => "'$UNJUDGED'",
    __READ__ => "'$READ'",
    __MISREAD__ => "'$MISREAD'",
    __FETCHAT__ => '[' . join(', ', map { "'$_'" } @FETCH_AT) . ']',
    __SEEDED__ => $seeded,
  );
  $helper =~ s/(__[A-Z]+__)/$fill{$1}/g;
  return "use Scalar::Util ();\\nuse JSON::PP ();\\n" . $env . $helper;
}


# The builds a block's output reports, counted in the tally, and a failure
# for each client the SDK refused, or whose operation missed its record.
sub as_written_failures {
  my ($out, $blk, $tally) = @_;
  my @failures;
  for my $line (split /\\n/, $out) {
    $line =~ s/^\\s+|\\s+$//g;
    if ($line eq $BUILT) {
      $tally->{built}++;
    }
    elsif ($line eq $UNJUDGED) {
      $tally->{unjudged}++;
    }
    elsif ($line eq $READ) {
      $tally->{read}++;
    }
    elsif (0 == index($line, $MISREAD)) {
      push @failures, "$blk->{doc} #$blk->{n} gives its client a transport of its own, and an operation on "
        . "that client misses the record:\\n    " . substr($line, length $MISREAD) . "\\n\\n$blk->{code}";
    }
    elsif (0 == index($line, $REFUSED)) {
      $tally->{built}++;
      my $said = JSON::PP->new->allow_nonref->decode(substr($line, length $REFUSED));
      my $fix = 0 == index($said, 'auth_required: ')
        ? ${perlStringLiteral(credhint)}
        : 'Change the options as the error says.';
      push @failures, "$blk->{doc} #$blk->{n} builds a client the SDK refuses outside test mode, "
        . "as a reader running it would see:\\n    $said\\n  $fix\\n\\n$blk->{code}";
    }
  }
  return @failures;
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


# The error compiling a block, or undef. As under perl -c, its use lines and
# BEGIN blocks run, strict and warnings are its own to turn on, and what
# follows __END__ or __DATA__ is not code. A package of its own keeps its subs
# from another block's.
sub compile_error {
  my ($blk, $k) = @_;
  (my $code = $blk->{code}) =~ s/^__(?:END|DATA)__\\b.*//ms;
  my @warnings;
  local $SIG{__WARN__} = sub { push @warnings, @_ };
  return undef
    if eval "no strict; no warnings; package ReadmeBlock::N$k; sub {\\n#line 1 \\"$blk->{doc} #$blk->{n}\\"\\n$code\\n}";
  return join '', $@, @warnings;
}


# --- tests -----------------------------------------------------------------

my @BLOCKS = all_blocks();

ok(scalar(@BLOCKS) > 0, 'docs contain perl examples');


# 1. SYNTAX gate: every documented perl block must compile.
{
  local @INC = ($LIB, @INC);
  my @failures;
  my $k = 0;
  for my $blk (@BLOCKS) {
    my $error = compile_error($blk, $k++);
    push @failures, "$blk->{doc} #$blk->{n}:\\n$error\\n$blk->{code}" if defined $error;
  }
  is(scalar(@failures), 0, 'all perl doc blocks have valid syntax')
    or diag(join("\\n\\n", @failures));
}


# 2. RUN gate: every runnable perl block executes offline without a FATAL
# perl-level error (even one an example's eval swallows and prints), and dies
# of nothing but a not-found, and no file example or block with a mock client of
# its own of that.
{
  my $ran = 0;
  my %tally = (built => 0, signatures => 0, unjudged => 0, read => 0);
  my @failures;
  for my $blk (@BLOCKS) {
    next unless runnable($blk->{code});
    $ran++;
    my ($program, $held) = to_runner($blk->{code});
    $tally{signatures} += $held->{signatures};
    my $path = write_temp($program);
    # A file example writes where it runs: a directory of its own.
    my $home = Cwd::getcwd();
    my $run = File::Temp::tempdir('readme_run_XXXXXX', DIR => File::Spec->tmpdir);
    chdir $run or die "cannot enter $run: $!";
    my $out = qx{"$^X" -I"$LIB" "$path" 2>&1};
    my $status = $?;
    chdir $home or die "cannot return to $home: $!";
    File::Path::remove_tree($run);
    $? = $status;
    my $uncaught = 0 != $? &&
      ($out !~ $NOT_FOUND || $held->{mocks} || $blk->{code} =~ $FILE_HANDLE);
    if ($out =~ $FATAL || $uncaught) {
      push @failures, "$blk->{doc} #$blk->{n} (exit @{[ $? >> 8 ]}):\\n$out\\n$blk->{code}";
    }
    push @failures, as_written_failures($out, $blk, \\%tally);
  }
  diag("readme: built $tally{built} as written, $tally{signatures} signatures, $tally{unjudged} not evaluable");
  diag("readme: read $tally{read} records through a transport of a block's own");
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
      @{ $c->{session} } ? '; syntax-checked only, as the mock answers no such upload session: '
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
