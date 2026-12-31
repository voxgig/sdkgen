#!perl
# ProjectName SDK body codec test
#
# Every form, multipart and raw point this SDK has, driven through a real
# entity operation against a local listener that decodes what arrives. The
# cases come from the client's own config, so no case names an entity.

use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd ();
use lib "$FindBin::Bin/../lib";
use IO::Socket::INET ();
use JSON::PP ();
use Scalar::Util ();
use POSIX ();
use File::Temp ();
use Time::HiRes ();
use Digest::SHA ();
use MIME::Base64 ();

use ProjectNameSDK;
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

my $PROBE = ProjectNameSDK->new(
  ProjectNameTestRunner::at_path({ 'base' => 'http://127.0.0.1:1', 'auth' => { 'active' => 0 } }));
my $CONFIG = $PROBE->get_root_ctx->{config};

sub accessors {
  my ($client) = @_;
  my %out;
  no strict 'refs';
  for my $sym (sort keys %{ ref($client) . '::' }) {
    next unless $sym =~ /^[A-Z]/ && defined &{ ref($client) . "::$sym" };
    my $ent = eval { $client->$sym() };
    next unless Scalar::Util::blessed($ent) && $ent->can('get_name');
    my $name = $ent->get_name;
    $out{$name} = $sym if defined $name && $CONFIG->{entity}{$name};
  }
  return \%out;
}

# An upload session's append is its driver's, not a slot.
sub is_session {
  my ($accessor) = @_;
  return $PROBE->$accessor()->can('resume') ? 1 : 0;
}

# Headers that state a transfer's length, range or condition. A value of a
# test's own there would spoil it, so a point that requires one goes without.
my %TRANSFER_HEADERS = map { ($_ => 1) } qw(accept-encoding content-length if-match if-none-match if-range range);

# What a call on a point must give: each path parameter, and each field its
# selector requires.
sub params {
  my ($point) = @_;
  my %out;
  for my $part (@{ $point->{parts} || [] }) {
    $out{$1} = 'p1' if defined $part && !ref $part && $part =~ /\A\{(.+)\}\z/;
  }
  my $exist = ref $point->{select} eq 'HASH' ? $point->{select}{exist} : undef;
  $out{$_} //= 'p1' for ref $exist eq 'ARRAY' ? @$exist : ();
  my $headers = ref $point->{args} eq 'HASH' ? $point->{args}{header} : undef;
  for my $arg (ref $headers eq 'ARRAY' ? @$headers : ()) {
    delete $out{ $arg->{name} } if $TRANSFER_HEADERS{ lc($arg->{orig} // $arg->{name}) };
  }
  return \%out;
}

sub action_of {
  my ($point) = @_;
  return ref $point->{select} eq 'HASH' ? $point->{select}{'$action'} : undef;
}

# The label of each endpoint left out, and the line that names it.
my @LEFT;

my %WRITES = map { ($_ => 1) } qw(create update patch);

# The operations that may read a slot, in the order the generator asks them.
my @READERS = qw(load create update patch remove);

sub slot_of {
  my ($point) = @_;
  return action_of($point) // '';
}

sub points {
  my ($ops, $opname) = @_;
  return @{ ($ops->{$opname} || {})->{points} || [] };
}

# The operation that reads each slot, by the slot's name: the first that may.
sub readers {
  my ($ops) = @_;
  my %out;
  for my $opname (@READERS) {
    raw_binary($_->{response}) and $out{ slot_of($_) } //= $opname for points($ops, $opname);
  }
  return \%out;
}

# An endpoint that answers bytes is read through its slot: its plain call is refused.
sub reads_slot {
  my ($ops, $opname, $point) = @_;
  return raw_binary($point->{response}) && $opname eq (readers($ops)->{ slot_of($point) } // '') ? 1 : 0;
}

# The first endpoint that reads each slot, with its operation.
sub slot_reads {
  my ($ops) = @_;
  my $readers = readers($ops);
  my %out;
  for my $slot (keys %$readers) {
    my $opname = $readers->{$slot};
    my ($point) = grep { raw_binary($_->{response}) && $slot eq slot_of($_)
      && !defined transfer_header($ops, $opname, $_) } points($ops, $opname);
    $out{$slot} = [$opname, $point] if defined $point;
  }
  return \%out;
}

sub label_of {
  my ($ename, $opname, $point) = @_;
  my $action = action_of($point);
  return "$ename.$opname" . (defined $action ? ":$action" : '');
}

sub is_coded {
  my ($side) = @_;
  return ref $side eq 'HASH' && ($side->{kind} // '') =~ /\A(?:form|multipart|raw)\z/ ? 1 : 0;
}

# Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
# sends the body of a write, and reads the answer of a load or a slot.
sub coded {
  my @out;
  for my $ename (sort keys %{ $CONFIG->{entity} }) {
    my $ops = $CONFIG->{entity}{$ename}{op} || {};
    for my $opname (sort keys %$ops) {
      for my $point (@{ $ops->{$opname}{points} || [] }) {
        my ($sends, $answers) = map { is_coded($_) } @$point{qw(body response)};
        my $driven = raw_binary($point->{response}) ? reads_slot($ops, $opname, $point)
          : ($sends && $WRITES{$opname}) || ($answers && 'load' eq $opname);
        push @out, [label_of($ename, $opname, $point), $driven ? 1 : 0] if $sends || $answers;
      }
    }
  }
  return @out;
}

# The transfer header a call must give to reach an endpoint. The suite has no value for
# one, so it leaves the endpoint out and says so. A call reaches its operation's only
# endpoint, and the only one without an action, whatever it lacks.
sub transfer_header {
  my ($ops, $opname, $point) = @_;
  my $named = defined action_of($point);
  return undef if 2 > grep { $named || !defined action_of($_) } @{ $ops->{$opname}{points} };
  my ($select, $args) = map { ref $_ eq 'HASH' ? $_ : {} } @$point{qw(select args)};
  my %needed = map { ($_ => 1) } @{ $select->{exist} || [] };
  my ($wire) = grep { $TRANSFER_HEADERS{ lc $_ } } map { $_->{orig} // $_->{name} }
    grep { $needed{ $_->{name} } } @{ $args->{header} || [] };
  return $wire;
}

sub raw_binary {
  my ($side) = @_;
  return ref $side eq 'HASH' && 'raw' eq ($side->{kind} // '') && $side->{binary} ? 1 : 0;
}

# Whether the entity has the point's slot: one by its action, or its own file's by a plain read.
sub has_slot {
  my ($ops, $point) = @_;
  return defined action_of($point) || defined readers($ops)->{''} ? 1 : 0;
}

# Whether a point writes a slot's bytes, as the generator defines a slot: a raw
# binary update, patch or create, an unnamed one only beside an unnamed read, by
# the first of those operations that writes it.
sub writes_slot {
  my ($ops, $opname, $point) = @_;
  return 0 unless $WRITES{$opname} && raw_binary($point->{body}) && has_slot($ops, $point);
  for my $writer (qw(update patch create)) {
    for my $p (points($ops, $writer)) {
      return $writer eq $opname ? 1 : 0 if raw_binary($p->{body}) && slot_of($point) eq slot_of($p);
    }
  }
  return 0;
}

# The last path argument that every endpoint of a slot asks for, where its operation has
# others: a call without it reaches none of them.
sub lacked_arg {
  my ($points, $point, $side) = @_;
  my $names = sub { map { ($_ // '') =~ /\A\{(.+)\}\z/ ? $1 : () } @{ $_[0]{parts} || [] } };
  my @own = grep { raw_binary($_->{$side}) && slot_of($_) eq slot_of($point) } @$points;
  return undef if 2 > @$points;
  my @shared = grep { my $name = $_; @own == grep { grep { $name eq $_ } $names->($_) } @own } $names->($point);
  return $shared[-1];
}

sub select_of {
  my ($point) = @_;
  my $action = action_of($point);
  return defined $action ? { '$action' => $action } : {};
}

sub content { return "file:$_[0]\x00\xff\r\n--" }

sub truthy { return $_[0] ? 1 : 0 }

# The data a form or multipart point is sent, and the parts it must arrive as.
sub plan_for {
  my ($client, $body) = @_;
  my (%data, @expect);
  my $form = 'form' eq $body->{kind};
  for my $field (@{ $body->{fields} || [] }) {
    my $name = $field->{name};
    if (truthy($field->{binary})) {
      my $type = $form ? undef : ($field->{media} // 'application/octet-stream');
      $data{$name} = $client->binary->bytes(content($name),
        { name => "/local/dir/$name.bin", type => $type });
      push @expect, $form ? { name => $name, value => content($name) }
        : { name => $name, file => content($name), filename => ($name =~ m{([^/\\]*)\z})[0] . '.bin',
          type => $type };
    }
    elsif ('deepObject' eq ($field->{style} // '')) {
      my $listed = truthy($field->{list});
      $data{$name} = $listed ? ['a', 'b c'] : { a => 'b c', d => [{ e => ['f'] }] };
      push @expect, map { { name => $name . $_->[0], value => $_->[1] } }
        $listed ? (['[]', 'a'], ['[]', 'b c']) : (['[a]', 'b c'], ['[d][0][e][]', 'f']);
    }
    elsif (truthy($field->{list})) {
      $data{$name} = ['a', 'b c'];
      push @expect, { name => $name, value => 'a' }, { name => $name, value => 'b c' };
    }
    elsif (defined $field->{join} && !ref $field->{join}) {
      $data{$name} = ['a', 'b'];
      push @expect, { name => $name, value => 'a' . $field->{join} . 'b' };
    }
    else {
      $data{$name} = "v\"$name\r\n";
      push @expect, { name => $name, value => "v\"$name\r\n" };
    }
  }
  return (\%data, \@expect);
}

sub multipart_parts {
  my ($arrived) = @_;
  my $type = $arrived->{headers}{'content-type'} // '';
  my ($boundary) = $type =~ /boundary=([^;]+)/;
  die "no boundary in $type\n" unless defined $boundary;
  my $text = $arrived->{body};
  die "the body does not close\n" unless $text =~ /\Q--$boundary--\E\r\n\z/;
  my @chunks = split /\Q--$boundary\E/, $text, -1;
  my @parts;
  for my $chunk (@chunks[1 .. $#chunks - 1]) {
    my $at = index($chunk, "\r\n\r\n");
    my $head = substr($chunk, 2, $at - 2);
    my $body = substr($chunk, $at + 4, length($chunk) - $at - 6);
    my @lines = split /\r\n/, $head;
    my ($name, $filename) = map {
      /\AContent-Disposition: form-data; name="([^"]*)"(?:; filename="([^"]*)")?\z/ ? ($1, $2) : ()
    } @lines;
    die "a part without a disposition: $head\n" unless defined $name;
    my ($ctype) = map { /\AContent-Type: (.*)\z/ ? ($1) : () } @lines;
    push @parts, defined $filename
      ? { name => $name, file => $body, filename => $filename, type => $ctype }
      : { name => $name, value => $body };
  }
  return @parts;
}

sub form_pairs {
  my ($text) = @_;
  return map {
    my ($n, $v) = map { (my $s = $_) =~ tr/+/ /; $s =~ s/%([0-9A-Fa-f]{2})/chr(hex $1)/ge; $s }
      split /=/, $_, 2;
    { name => $n, value => $v // '' }
  } grep { length } split /&/, $text;
}

sub arrived_as {
  my ($body, $arrived, $expect, $label) = @_;
  my %want = map { ($_->{name} => 1) } @$expect;
  if ('form' eq $body->{kind}) {
    same($arrived->{headers}{'content-type'}, $body->{media}, "$label: content type");
    same([grep { $want{ $_->{name} } } form_pairs($arrived->{body})],
      [map { { name => $_->{name}, value => $_->{value} } } @$expect], "$label: form pairs");
  }
  else {
    same([grep { $want{ $_->{name} } } multipart_parts($arrived)], $expect, "$label: multipart parts");
  }
}

# What a slot's read is given for its body beside its path, and the check of what arrives: a
# value for each part it declares, its bytes or text, or one name of JSON.
sub filled {
  my ($client, $opname, $point, $label) = @_;
  my $body = $point->{body} || {};
  my $kind = $body->{kind} // '';
  if ($kind =~ /\A(?:form|multipart)\z/) {
    my ($data, $expect) = plan_for($client, $body);
    return ($data, sub { arrived_as($body, $_[0], $expect, $label) });
  }
  if ('raw' eq $kind) {
    my $binary = truthy($body->{binary});
    my $text = "text \"$label\"\n";
    my $given = $binary ? $client->binary->bytes(content($label), { type => $body->{media} }) : $text;
    return ({ '$body' => $given }, sub {
      same([$_[0]{body}, $_[0]{headers}{'content-type'}], [$binary ? content($label) : $text, $body->{media}],
        "$label: the body arrives");
    });
  }
  return ({}, sub { same($_[0]{body}, '', "$label: no body") if 'none' eq $kind })
    if 'none' eq $kind || !$WRITES{$opname} || '`reqdata`' ne (($point->{transform} || {})->{req} // '');
  return ({ codec_note => "v\"$label" }, sub {
    same(JSON::PP->new->decode($_[0]{body})->{codec_note}, "v\"$label", "$label: the JSON arrives");
  });
}

# What a call dies with, and its code.
sub refusal {
  my ($run) = @_;
  return eval { $run->(); 1 } ? undef : $@;
}

sub code_of {
  my ($err) = @_;
  return Scalar::Util::blessed($err) ? $err->code : $err // 'no error';
}

# One listener per request: a child that answers one connection with the
# given answer and reports what arrived through a pipe.
sub serve {
  my ($answer) = @_;
  my $listen = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
    Listen => 1, Proto => 'tcp', ReuseAddr => 1, Timeout => 30) or die "listen: $!";
  my $port = $listen->sockport;
  pipe(my $rd, my $wr) or die "pipe: $!";
  my $pid = fork();
  die "fork: $!" unless defined $pid;
  if (0 == $pid) {
    close $rd;
    my $conn = $listen->accept or POSIX::_exit(1);
    my $head = '';
    while ($head !~ /\r\n\r\n/) {
      my $n = sysread($conn, my $buf, 1);
      last unless $n;
      $head .= $buf;
    }
    my ($line, @lines) = split /\r\n/, $head;
    my %headers = map { my ($k, $v) = split /:\s*/, $_, 2; (lc $k => $v) } grep { length } @lines;
    my $body = '';
    my $len = $headers{'content-length'} // 0;
    while (length $body < $len) {
      my $n = sysread($conn, my $buf, $len - length $body);
      last unless $n;
      $body .= $buf;
    }
    my $out = $answer->{body} // '';
    print {$conn} 'HTTP/1.1 ' . ($answer->{status} // 200) . " OK\r\n"
      . 'Content-Type: ' . ($answer->{type} // 'application/json') . "\r\n"
      . 'Content-Length: ' . length($out) . "\r\nConnection: close\r\n\r\n" . $out;
    close $conn;
    print {$wr} JSON::PP->new->latin1->encode({ line => $line, headers => \%headers,
      body => $body });
    close $wr;
    # Windows forks a thread, where _exit ends the whole test process.
    $^O eq 'MSWin32' ? exit(0) : POSIX::_exit(0);
  }
  close $wr;
  close $listen;
  return {
    base => "http://127.0.0.1:$port",
    arrived => sub {
      local $/;
      my $json = <$rd>;
      close $rd;
      waitpid($pid, 0);
      die "nothing arrived\n" unless defined $json && length $json;
      return JSON::PP->new->latin1->decode($json);
    },
    stop => sub { kill 'TERM', $pid; waitpid($pid, 0) },
  };
}

sub client_for {
  my ($net) = @_;
  return ProjectNameSDK->new(
    ProjectNameTestRunner::at_path({ 'base' => $net->{base}, 'auth' => { 'active' => 0 } }));
}

sub same {
  my ($got, $want, $label) = @_;
  is_deeply($got, $want, $label) or die "$label\n";
}

sub cases {
  my @out;
  my $acc = accessors($PROBE);
  for my $ename (sort keys %{ $CONFIG->{entity} }) {
    my $accessor = $acc->{$ename};
    next unless defined $accessor;
    my $ops = $CONFIG->{entity}{$ename}{op} || {};
    for my $opname (sort keys %$ops) {
      for my $point (@{ $ops->{$opname}{points} || [] }) {
        my $action = action_of($point);
        my $label = label_of($ename, $opname, $point);
        my $rb = $point->{body};
        my $rs = $point->{response};
        my $writes = $WRITES{$opname};

        my $header = transfer_header($ops, $opname, $point);
        if (defined $header) {
          push @LEFT, [$label, "codec: $label left out, its endpoint requires $header"]
            if grep { is_coded($_) } $rb, $rs;
          next;
        }

        my $made = 'load' ne $opname && raw_binary($rs);
        next if $made && !reads_slot($ops, $opname, $point);

        if ($made) {
          push @out, { name => "$label sends what the match holds, and reads its answer through a slot", run => sub {
            my $net = serve({ type => $rs->{media}, body => content($label) });
            my $client = client_for($net);
            my ($data, $check) = filled($client, $opname, $point, $label);
            my $ent = $client->$accessor();
            $ent->match_set({ %{ params($point) }, %$data });
            same($ent->binary($action)->bytes, content($label), "$label: the bytes");
            $check->($net->{arrived}->());
            my ($again) = filled($client, $opname, $point, $label);
            same(code_of(refusal(sub { $ent->$opname({ %{ params($point) }, %{ select_of($point) }, %$again }) })),
              'binary_sink_required', "$label: the plain operation is refused");
          } };
        }

        if (ref $rb eq 'HASH' && $writes && !$made && ($rb->{kind} // '') =~ /\A(?:form|multipart)\z/) {
          push @out, { name => "$label sends a $rb->{kind} body", run => sub {
            my $net = serve({ body => '{"id":"p1"}' });
            my $client = client_for($net);
            my ($data, $expect) = plan_for($client, $rb);
            $client->$accessor()->$opname({ %{ params($point) }, %{ select_of($point) }, %$data });
            arrived_as($rb, $net->{arrived}->(), $expect, $label);
          } };
        }

        my $binary = ref $rb eq 'HASH' && truthy($rb->{binary});
        my $slot = $binary && writes_slot($ops, $opname, $point);
        # Beside no slot, an upload session's append is its driver's.
        if (ref $rb eq 'HASH' && $writes && 'raw' eq ($rb->{kind} // '') && ($slot || !$made)
          && ($slot || !$binary || !is_session($accessor))) {
          push @out, { name => "$label sends a raw " . ($binary ? 'binary' : 'text') . ' body',
            run => sub {
            my $net = serve({ body => '{"id":"p1"}' });
            my $client = client_for($net);
            my $ent = $client->$accessor();
            $ent->data_set(params($point));
            $ent->match_set(params($point));
            if ($slot) {
              my $got = $ent->binary($action)->put(
                $client->binary->bytes(content($label), { type => $rb->{media} }));
              same(Scalar::Util::refaddr($got), Scalar::Util::refaddr($ent),
                "$label: put answers the entity");
              same($net->{arrived}->()->{body}, content($label), "$label: the bytes arrive");
            }
            else {
              my $sent = $binary ? $client->binary->bytes(content($label), { type => $rb->{media} })
                : "text \"$label\"\n";
              my $got = $ent->$opname({ %{ params($point) }, %{ select_of($point) }, '$body' => $sent });
              same(Scalar::Util::refaddr($got), Scalar::Util::refaddr($ent),
                "$label: the operation answers the entity");
              my $arrived = $net->{arrived}->();
              same($arrived->{body}, $binary ? content($label) : "text \"$label\"\n", "$label: the body arrives");
              same($arrived->{headers}{'content-type'}, $rb->{media}, "$label: content type");
            }
          } };
        }

        if (ref $rb eq 'HASH' && $writes && 'raw' eq ($rb->{kind} // '')) {
          push @out, { name => "$label refuses a bare stream past limit.buffer, read no further",
            run => sub {
            my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path(
              { base => 'http://127.0.0.1:1', auth => { active => 0 }, limit => { buffer => 1024 } }));
            my $pulled = 0;
            my $stream = sub { return undef if 64 <= $pulled; $pulled++; "\x00" x 512 };
            my $send = sub {
              my ($via, $given) = @_;
              my $ent = $via->$accessor();
              $ent->data_set(params($point));
              $ent->match_set({ %{ params($point) }, ($made ? ('$body' => $given) : ()) });
              $made ? $ent->binary($action)->bytes
                : $ent->$opname({ %{ params($point) }, %{ select_of($point) }, '$body' => $given });
            };
            my $refused = refusal(sub { $send->($client, $stream) });
            same(code_of($refused), 'binary_too_large', "$label: refused");
            ok("$refused" =~ /binary->stream\(/, "$label: names the stream constructor");
            ok($pulled <= 4, "$label: read no further than the bound ($pulled)");

            my $net = serve($made ? { type => $rs->{media}, body => 'MADE' } : { body => '{"id":"p1"}' });
            my @once = ("\x01" x 1024);
            $send->(client_for($net), sub { shift @once });
            same(length($net->{arrived}->()->{body}), 1024, "$label: a stream within the bound is sent");
          } };
        }

        my %lacked = (read => raw_binary($rs) ? lacked_arg([points($ops, $opname)], $point, 'response') : undef,
          write => $slot && !is_session($accessor) ? lacked_arg([points($ops, $opname)], $point, 'body') : undef);
        for my $way (grep { defined $lacked{$_} } sort keys %lacked) {
          my $name = $lacked{$way};
          push @out, { name => "$label names the path argument that a $way of its slot lacks, and asks for nothing",
            run => sub {
            my $sent = 0;
            my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ base => 'http://api.test',
              auth => { active => 0 }, system => { fetch => sub { $sent++; return (undef, 'sent') } } }));
            my $ent = $client->$accessor();
            my %given = %{ params($point) };
            delete $given{$name};
            $ent->match_set(\%given);
            my $handle = $ent->binary($action);
            my $refused = refusal(sub { 'read' eq $way ? $handle->bytes
              : $handle->put($client->binary->bytes(content($label), { type => $rb->{media} })) });
            same(code_of($refused), 'point_no_match', "$label: refused");
            ok("$refused" =~ /\Q$name\E/, "$label: names $name");
            same($sent, 0, "$label: nothing asked for");
          } };
        }

        if (ref $rs eq 'HASH' && 'load' eq $opname && 'raw' eq ($rs->{kind} // '')) {
          my $binary = truthy($rs->{binary});
          push @out, { name => "$label reads a raw " . ($binary ? 'binary' : 'text') . ' body',
            run => sub {
            if ($binary) {
              my $net = serve({ type => $rs->{media}, body => content($label) });
              my $ent = client_for($net)->$accessor();
              $ent->data_set(params($point));
              $ent->match_set(params($point));
              same($ent->binary($action)->bytes, content($label), "$label: the bytes");
              $net->{arrived}->();
              my $refused = eval { $ent->load({ %{ params($point) }, %{ select_of($point) } }); 1 }
                ? undef : $@;
              same(Scalar::Util::blessed($refused) ? $refused->code : "$refused",
                'binary_sink_required', "$label: a plain load is refused");
            }
            else {
              my $text = "caf\xc3\xa9 $label";
              my $net = serve({ type => $rs->{media}, body => $text });
              my $ent = client_for($net)->$accessor();
              my $explain = {};
              my $got = $ent->load({ %{ params($point) }, %{ select_of($point) } },
                { explain => $explain });
              $net->{arrived}->();
              same(Scalar::Util::refaddr($got), Scalar::Util::refaddr($ent),
                "$label: load answers the entity");
              my $want = $text;
              utf8::decode($want);
              same($ent->data_get->{'$body'}, $want, "$label: the text");
              same($explain->{result}{text}, $want, "$label: the result's text");
            }
          } };
        }
      }
    }
  }
  return (@out, store_cases($acc));
}


# A hook that adds request headers and keeps what the mock answered.
{
  package ProjectNameCodecStoreHook;
  our @ISA = ('ProjectNameBaseFeature');

  sub new {
    my ($class) = @_;
    my $self = ProjectNameBaseFeature::new($class);
    $self->{name} = 'storehook';
    $self->{add} = {};
    return $self;
  }

  sub init { }

  sub PreRequest {
    my ($self, $ctx) = @_;
    $ctx->{spec}{headers}{$_} = $self->{add}{$_} for keys %{ $self->{add} };
    return;
  }

  sub PreResponse {
    my ($self, $ctx) = @_;
    my $res = $ctx->{response};
    # The body as the mock sent it, whatever the core read then takes of it.
    my $body;
    if (ref $res->{stream} eq 'CODE') {
      $body = '';
      while (defined(my $c = $res->{stream}->())) { $body .= $c }
      my $again = $body;
      $res->{stream} = sub { my $c = $again; $again = undef; $c };
    }
    $self->{seen} = { status => $res->{status}, headers => { %{ $res->{headers} || {} } },
      body => $body };
    return;
  }
}

# The mock's byte store answered at the transport, as a server would:
# ranges, validators and digests on the slot of a seeded record.
sub mock_store_case {
  my ($ename, $accessor, $read, $write) = @_;
  my $slot = action_of($read) // '';
  return { name => "$ename: the mock answers slot \"$slot\" as a server would", run => sub {
    my $hook = ProjectNameCodecStoreHook->new;
    # test() clones its options, which would unbless the hook.
    my $mock = sub {
      my ($opts) = @_;
      my $sdk = ProjectNameTestRunner::extended_client(
        { feature => { test => { active => 1, %$opts } }, extend => [$hook] });
      $sdk->{mode} = 'test';
      return $sdk;
    };
    my %id = map { ($_ => 'd1') } map { keys %{ params($_) } } $read, $write // ();
    my $client = $mock->({ entity => { $ename => { d1 => { id => 'd1', %id } } },
      binary => { $ename => { d1 => { ('' eq $slot ? '$body' : $slot) =>
        { data => '0123456789', type => $read->{response}{media} } } } } });
    my $handle = sub {
      my $ent = $client->$accessor();
      $ent->data_set({ id => 'd1', %id });
      $ent->match_set({ id => 'd1', %id });
      return $ent->binary('' eq $slot ? undef : $slot);
    };
    my $get = sub {
      my (%add) = @_;
      $hook->{add} = \%add;
      eval { $handle->()->bytes };
      my $seen = $hook->{seen};
      $hook->{add} = {};
      return $seen;
    };
    my $put = sub {
      my ($source, %add) = @_;
      $hook->{add} = \%add;
      my $ok = eval { $handle->()->put($source); 1 };
      my $seen = $hook->{seen};
      $hook->{add} = {};
      return $seen->{status};
    };
    my $digest = 'sha-256=:' . MIME::Base64::encode_base64(Digest::SHA::sha256('0123456789'), '') . ':';

    my $whole = $get->();
    my $etag = $whole->{headers}{etag};
    same([@$whole{qw(status body)}, @{ $whole->{headers} }{qw(content-length accept-ranges repr-digest)}],
      [200, '0123456789', 10, 'bytes', $digest], 'GET');
    ok($etag =~ /\A"[0-9a-f]{32}"\z/, 'a strong etag');
    for my $r (['bytes=2-4', '234', 'bytes 2-4/10'], ['bytes=7-', '789', 'bytes 7-9/10'],
      ['bytes=-3', '789', 'bytes 7-9/10'], ['bytes=8-20', '89', 'bytes 8-9/10'],
      ['bytes=-20', '0123456789', 'bytes 0-9/10']) {
      my $got = $get->(range => $r->[0]);
      same([$got->{status}, $got->{body}, $got->{headers}{'content-range'}, $got->{headers}{'content-length'}],
        [206, $r->[1], $r->[2], length $r->[1]], $r->[0]);
    }
    for my $r ('bytes=10-', 'bytes=-0') {
      my $got = $get->(range => $r);
      same([$got->{status}, $got->{headers}{'content-range'}], [416, 'bytes */10'], $r);
    }
    for my $r ('bytes=4-2', 'bytes=0-1,4-5') {
      my $got = $get->(range => $r);
      same([$got->{status}, $got->{body}], [200, '0123456789'], "$r: ignored");
    }
    for my $inm ($etag, "\"other\", W/$etag") {
      my $got = $get->('if-none-match' => $inm);
      same([$got->{status}, [sort keys %{ $got->{headers} }]], [304, ['etag']], "if-none-match $inm");
    }
    same($get->('if-none-match' => '"other"')->{status}, 200, 'if-none-match other');
    same($get->('if-match' => '"other"')->{status}, 412, 'if-match other');
    same($get->('if-match' => $etag)->{status}, 200, 'if-match');
    same($get->('if-match' => "W/$etag")->{status}, 412, 'if-match weak');
    same($get->(range => 'bytes=0-0', 'if-range' => '"other"')->{status}, 200, 'if-range other');
    same($get->(range => 'bytes=0-0', 'if-range' => $etag)->{status}, 206, 'if-range');

    if ($write) {
      my $bytes = sub { $client->binary->bytes(@_) };
      same($put->($bytes->('x'), 'if-match' => '"other"'), 412, 'PUT if-match other');
      same($put->($bytes->('x'), 'if-none-match' => '*'), 412, 'PUT if-none-match *');
      same($put->($bytes->('x'), 'repr-digest' => 'sha-256=:AAAA:'), 400, 'PUT wrong digest');
      same($put->($bytes->("\x00\xff\x01"), 'if-match' => $etag, 'content-type' => 'image/png'), 200, 'PUT');
      my $after = $get->();
      same([$after->{body}, $after->{headers}{'content-type'}], ["\x00\xff\x01", 'image/png'], 'read back');
      ok($after->{headers}{etag} ne $etag, 'a new etag');
      my @abc = ('a', 'bc');
      same($put->(sub { shift @abc }, 'repr-digest' => 'sha-256=:'
        . MIME::Base64::encode_base64(Digest::SHA::sha256('abc'), '') . ':'), 200, 'PUT a stream');
      same($get->()->{body}, 'abc', 'the stream read back');
    }

    my $none = $mock->({ entity => { $ename => { d1 => { id => 'd1', %id } } } });
    my $ent = $none->$accessor();
    $ent->match_set({ id => 'd1', %id });
    for my $add ({}, { 'if-match' => '*' }) {
      $hook->{add} = $add;
      eval { $ent->binary('' eq $slot ? undef : $slot)->bytes };
      same($hook->{seen}{status}, 404, 'never written: 404');
    }
    if ($write) {
      $hook->{add} = {};
      # A route with no path parameter names the one record held, so a
      # record not held is written through a client that holds none.
      my $owner = (grep { /\A\{/ } @{ $write->{parts} || [] }) ? $none : $mock->({ entity => { $ename => {} } });
      my $gone = $owner->$accessor();
      $gone->match_set({ id => 'gone', map { ($_ => 'gone') } keys %{ params($write) } });
      eval { $gone->binary('' eq $slot ? undef : $slot)->put($owner->binary->bytes('x')) };
      same($hook->{seen}{status}, 404, 'PUT to a missing record: 404');
    }
    my $text = JSON::PP->new->canonical->allow_blessed->encode($client->{features}[0]->can('slots')
      ? [map { $_->can('slots') ? $_->slots : () } @{ $client->{features} }] : []);
    ok($text !~ /0123456789|abc/, 'the store is described, never copied');
  } };
}

# The slots of an entity that answer bytes, by name, and the write points of
# any binary field, so the test feature's byte store is driven offline.
sub store_cases {
  my ($acc) = @_;
  my @out;
  for my $ename (sort keys %{ $CONFIG->{entity} }) {
    my $accessor = $acc->{$ename};
    next unless defined $accessor;
    my $ops = $CONFIG->{entity}{$ename}{op} || {};
    my $found = slot_reads($ops);
    my %reads = map { ($_ => $found->{$_}[1]) } keys %$found;

    if (%reads) {
      push @out, { name => "$ename: data_set() refuses a binary source, and keeps the record it had",
        run => sub {
        my $client = ProjectNameSDK->new(
          ProjectNameTestRunner::at_path({ base => 'http://127.0.0.1:1', auth => { active => 0 } }));
        my $ent = $client->$accessor();
        $ent->data_set({ title => 'kept' });
        my $refused = eval { $ent->data_set({ title => 'lost',
          meta => { file => $client->binary->bytes('x') } }); 1 } ? undef : $@;
        same(Scalar::Util::blessed($refused) ? $refused->code : "$refused", 'binary_source_refused',
          "$ename: refused");
        ok("$refused" =~ /meta\.file/, "$ename: names the path");
        same($ent->data_get, { title => 'kept' }, "$ename: the record kept");
      } };
    }

    my $offline = sub {
      my ($point, %extra) = @_;
      my $client = ProjectNameSDK->test({ entity => { $ename => { p1 => { %{ params($point) } } } },
        %extra });
      my $ent = $client->$accessor();
      $ent->data_set(params($point));
      $ent->match_set(params($point));
      return ($client, $ent);
    };

    my %writes;
    for my $opname (qw(update patch create)) {
      for my $point (@{ ($ops->{$opname} || {})->{points} || [] }) {
        my $rb = $point->{body};
        # One left out keeps its slot's place: put() sends to no other.
        $writes{ action_of($point) // '' } //= defined transfer_header($ops, $opname, $point) ? 0 : $point
          if ref $rb eq 'HASH' && 'raw' eq ($rb->{kind} // '') && truthy($rb->{binary});
      }
    }
    push @out, mock_store_case($ename, $accessor, $reads{$_}, $writes{$_} || undef) for sort keys %reads;

    for my $slot (sort keys %reads) {
      my $point = $reads{$slot};
      push @out, { name => "$ename: slot \"$slot\" never written answers 404, and a seeded one its bytes",
        run => sub {
        my (undef, $ent) = $offline->($point);
        my $missing = eval { $ent->binary('' eq $slot ? undef : $slot)->bytes; 1 } ? undef : $@;
        same(ref $missing ? $missing->{status} : $missing, 404, "$ename $slot: 404");
        my (undef, $seeded) = $offline->($point, binary => { $ename => { p1 => {
          ('' eq $slot ? '$body' : $slot) => { data => "seed\x00$slot",
            type => $point->{response}{media} } } } });
        same($seeded->binary('' eq $slot ? undef : $slot)->bytes, "seed\x00$slot", "$ename $slot: seeded");
      } };
    }

    for my $opname (qw(create update patch)) {
      for my $point (@{ ($ops->{$opname} || {})->{points} || [] }) {
        my $rb = $point->{body};
        next unless ref $rb eq 'HASH' && !defined transfer_header($ops, $opname, $point);
        my $slot = action_of($point) // '';
        if ('raw' eq ($rb->{kind} // '') && truthy($rb->{binary}) && $reads{$slot} && $writes{$slot}) {
          push @out, { name => "$ename.$opname: slot \"$slot\" round-trips offline, outside the record",
            run => sub {
            my ($client, $ent) = $offline->($point);
            $ent->match_set({ %{ params($reads{$slot}) }, %{ params($point) } });
            my $bytes = content("offline $slot");
            my $h = $ent->binary('' eq $slot ? undef : $slot);
            my $got = $h->put($client->binary->bytes($bytes, { type => $rb->{media} }));
            same(Scalar::Util::refaddr($got), Scalar::Util::refaddr($ent), "$ename: put answers the entity");
            same($h->bytes, $bytes, "$ename: read back");
            ok(Voxgig::Struct::jsonify($ent->data_get) !~ /offline/, "$ename: the bytes stay out of the record");
            my ($test) = grep { 'test' eq $_->get_name } @{ $client->{features} };
            my $store = $test->slots;
            same([sort keys %{ $store->{$ename}{p1}{$slot} }], ['etag', 'size', 'type'], "$ename: described");
            same($store->{$ename}{p1}{$slot}{size}, length $bytes, "$ename: size");
          } };
        }
        # A raw binary body that is no slot is the operation's own: in test
        # mode it answers as declared, a record or text, and no bytes are kept.
        if ('raw' eq ($rb->{kind} // '') && truthy($rb->{binary}) && !has_slot($ops, $point)
          && !is_session($accessor)) {
          push @out, { name => "$ename.$opname: a plain raw binary body answers a record offline", run => sub {
            my $client = ProjectNameSDK->test({ entity => { $ename => { p1 => { %{ params($point) } } } } });
            my $ent = $client->$accessor();
            unless ('create' eq $opname) {
              $ent->data_set(params($point));
              $ent->match_set(params($point));
            }
            my $got = $ent->$opname({ %{ params($point) }, %{ select_of($point) },
              '$body' => $client->binary->bytes(content("plain $opname"), { type => $rb->{media} }) });
            same(Scalar::Util::refaddr($got), Scalar::Util::refaddr($ent), "$ename: the operation answers the entity");
            my $record = $ent->data_get;
            ok(defined $record->{id}, "$ename: the record has an id")
              unless 'raw' eq (($point->{response} || {})->{kind} // '');
            ok(Voxgig::Struct::jsonify($record) !~ /plain /, "$ename: the bytes stay out of the record");
            my ($test) = grep { 'test' eq $_->get_name } @{ $client->{features} };
            same($test->slots->{$ename} // {}, {}, "$ename: no bytes kept");
          } };
        }
        if ('multipart' eq ($rb->{kind} // '') && 'create' eq $opname && !raw_binary($point->{response})) {
          for my $field (grep { truthy($_->{binary}) } @{ $rb->{fields} || [] }) {
            next unless $reads{ $field->{name} };
            push @out, { name => "$ename.create: multipart field \"$field->{name}\" fills its slot offline",
              run => sub {
              my $client = ProjectNameSDK->test();
              my $bytes = content("part $field->{name}");
              my $ent = $client->$accessor();
              $ent->create({ %{ params($point) }, %{ select_of($point) },
                $field->{name} => $client->binary->bytes($bytes, { type => $field->{media} }) });
              ok(Voxgig::Struct::jsonify($ent->data_get) !~ /part /, "$ename: the bytes stay out of the record");
              my $made = $ent->data_get;
              $ent->match_set({ map { ($_ => $made->{$_} // $made->{id}) }
                keys %{ params($reads{ $field->{name} }) } });
              same($ent->binary($field->{name})->bytes, $bytes, "$ename: the part read back");
            } };
          }
        }
      }
    }
  }
  return @out;
}

my @CASES = cases();
my ($ran, $failed) = (0, 0);

note($_->[1]) for @LEFT;
subtest 'this SDK has a point to drive' => sub {
  my @coded = coded();
  my @driven = map { $_->[0] } grep { $_->[1] } @coded;
  plan skip_all => 'the suite sends what a write sends and reads what a load or a slot reads, so it drives none of ' .
    join(', ', map { $_->[0] } @coded) if @coded && !@driven;
  ok(0 < @coded, 'a form, multipart or raw point was found');
  my %left = map { ($_->[0] => 1) } @LEFT;
  my @missed = grep { my $label = $_; !$left{$label} && !grep { 0 == index($_->{name}, "$label ") } @CASES } @driven;
  is_deeply(\@missed, [], 'a case drives each point the suite can drive');
};

for my $kase (@CASES) {
  $ran++;
  subtest $kase->{name} => sub {
    my $ok = eval { $kase->{run}->(); 1 };
    unless ($ok) {
      $failed++;
      fail($kase->{name} . ': ' . ($@ // 'failed'));
    }
    pass($kase->{name}) if $ok;
  };
}

note("codec: ran $ran case(s), $failed failed");


# A listener that serves every connection from one child, by path, and
# appends what arrived to a log. The plan for a request answers its steps,
# each data to write after a delay, and may hold the connection open, as a
# stall does. The child multiplexes its connections rather than forking per
# connection, and stops by itself when asked through a file: Windows forks a
# thread, which neither a nested fork nor a signal serves.
# Listeners still running when the suite ends, a failed case included.
my @LISTENING;
END { $_->() for @LISTENING }

# Seconds a held connection stays open when its client never goes, past
# every limit put against it.
my $STALL = 10;

sub listener {
  my ($host, $where, $plan) = @_;
  my $listen = IO::Socket::INET->new(LocalAddr => $host, LocalPort => 0,
    Listen => 16, Proto => 'tcp', ReuseAddr => 1) or die "listen: $!";
  my $port = $listen->sockport;
  my $log = File::Temp->new;
  my $stop = "$log.stop";
  my $pid = fork();
  die "fork: $!" unless defined $pid;
  if (0 == $pid) {
    require IO::Select;
    # A client that goes mid-answer ends its connection, not the listener.
    $SIG{PIPE} = 'IGNORE';
    $listen->blocking(0);
    my $select = IO::Select->new($listen);
    my @conns;
    until (-e $stop) {
      for my $fh ($select->can_read(0.005)) {
        if ($fh == $listen) {
          my $conn = $listen->accept or next;
          $conn->blocking(0);
          $select->add($conn);
          push @conns, { fh => $conn, buf => '', state => 'head' };
          next;
        }
        my ($c) = grep { $_->{fh} == $fh } @conns;
        my $n = sysread($fh, my $got, 65536);
        $c->{buf} .= $got if $n;
        next if $n;
        $c->{closed} = 1;
        $select->remove($fh);
      }
      my $now = Time::HiRes::time();
      for my $c (@conns) {
        if ('head' eq $c->{state} && $c->{buf} =~ /\r\n\r\n/) {
          my ($head, $rest) = split /\r\n\r\n/, $c->{buf}, 2;
          $c->{buf} = $rest // '';
          my ($line, @lines) = split /\r\n/, $head;
          my %headers = map { my ($k, $v) = split /:\s*/, $_, 2; (lc $k => $v) } grep { length } @lines;
          my ($method, $url) = split / /, $line // '';
          $c->{req} = { where => $where, method => $method, url => $url, headers => \%headers, body => '' };
          $c->{plan} = $plan->($c->{req});
          $c->{state} = $c->{plan}{noread} ? 'logged' : 'body';
          # A listener that never reads the body leaves it to fill the socket.
          $select->remove($c->{fh}) if $c->{plan}{noread};
        }
        if ('body' eq $c->{state}) {
          my $h = $c->{req}{headers};
          my $done = $c->{closed};
          if (($h->{'transfer-encoding'} // '') =~ /chunked/i) {
            my ($rest, $body) = ($c->{buf}, '');
            while ($rest =~ /\A([0-9a-fA-F]+)\r\n/) {
              my ($n, $at) = (hex $1, length($1) + 2);
              if (0 == $n) { $done = 1; last }
              last if length($rest) < $at + $n + 2;
              $body .= substr($rest, $at, $n);
              $rest = substr($rest, $at + $n + 2);
            }
            $c->{req}{body} = $body;
          }
          else {
            my $len = $h->{'content-length'} // 0;
            $done ||= $len <= length $c->{buf};
            $c->{req}{body} = substr($c->{buf}, 0, $len);
          }
          $c->{state} = 'logged' if $done;
        }
        if ('logged' eq $c->{state}) {
          open(my $fh, '>>', "$log") or die;
          print {$fh} JSON::PP->new->latin1->canonical->encode($c->{req}), "\n";
          close $fh;
          $c->{steps} = [map { { %$_, at => $now + ($_->{after} // 0) } } @{ $c->{plan}{steps} || [] }];
          $c->{state} = 'answer';
        }
        if ('answer' eq $c->{state}) {
          while (@{ $c->{steps} } && $c->{steps}[0]{at} <= $now) {
            my $step = shift @{ $c->{steps} };
            if (defined $step->{data}) {
              $c->{fh}->blocking(1);
              print { $c->{fh} } $step->{data};
              $c->{fh}->blocking(0);
            }
            @$c{qw(state until)} = ('hold', $now + $STALL) if $step->{hold};
          }
          if ('answer' eq $c->{state} && !@{ $c->{steps} }) {
            $select->remove($c->{fh});
            close $c->{fh};
            $c->{state} = 'done';
          }
        }
        if ('hold' eq $c->{state} && ($c->{closed} || $c->{until} <= $now)) {
          $select->remove($c->{fh});
          close $c->{fh};
          $c->{state} = 'done';
        }
      }
      @conns = grep { 'done' ne $_->{state} } @conns;
    }
    close $_->{fh} for @conns;
    # Windows forks a thread, where _exit ends the whole test process.
    $^O eq 'MSWin32' ? exit(0) : POSIX::_exit(0);
  }
  close $listen;
  my $stopped = 0;
  my $halt = sub {
    return if $stopped++;
    open(my $fh, '>', $stop) or die;
    close $fh;
    waitpid($pid, 0);
    unlink $stop;
  };
  push @LISTENING, $halt;
  return {
    base => "http://$host:$port",
    arrived => sub {
      open(my $fh, '<', "$log") or return [];
      my @out = map { JSON::PP->new->latin1->decode($_) } grep { /\S/ } <$fh>;
      close $fh;
      return \@out;
    },
    clear => sub { truncate("$log", 0) },
    stop => $halt,
    log => $log,
  };
}

sub reply {
  my ($status, $headers, $body) = @_;
  $body //= '';
  return { steps => [{ data => "HTTP/1.1 $status X\r\n"
    . join('', map { "$_: $headers->{$_}\r\n" } sort keys %$headers)
    . 'Content-Length: ' . length($body) . "\r\nConnection: close\r\n\r\n" . $body }] };
}

sub fails_with {
  my ($run) = @_;
  my ($res, $err);
  my $ok = eval { ($res, $err) = $run->(); 1 };
  return $ok ? $err : $@;
}

sub drain {
  my ($res) = @_;
  return $res->{body} unless ref $res->{stream} eq 'CODE';
  my $out = '';
  while (defined(my $chunk = $res->{stream}->())) { $out .= $chunk }
  return $out;
}


# Other origins on a file transfer: a download follows bare of every
# credential, an upload is refused, and the Location's query never reaches a
# diagnostic.
{
  my $SECRET = 'ORIGIN-SECRET-w2e3r4t5';
  my $CAPABILITY = 'CAPSIG-q1w2e3r4t5';
  my %tally = (refused => 0, followed => 0, leaked => 0);
  my $other = listener('127.0.0.1', 'other', sub {
    my ($req) = @_;
    reply(200, { 'Content-Type' => $req->{headers}{'x-want'} // 'application/octet-stream' },
      'GET' eq $req->{method} ? 'FAR-BYTES' : '{}');
  });
  (my $otherbase = $other->{base}) =~ s/127\.0\.0\.1/localhost/;
  my $api = listener('127.0.0.1', 'api', sub {
    my ($req) = @_;
    my $path = $req->{url} =~ s/\?.*//sr;
    return reply(302, { Location => "$otherbase/file?sig=$CAPABILITY&x=1" }) if '/dl-out' eq $path;
    return reply(302, { Location => '/file' }) if '/dl-in' eq $path;
    return reply(307, { Location => "$otherbase/up" }) if '/up-out' eq $path;
    return reply(307, { Location => '/up-landed' }) if '/up-in' eq $path;
    return reply(200, { 'Content-Type' => 'application/octet-stream' }, 'BYTES')
      if $path =~ m{\A/(?:file|up-landed)\z};
    return reply($req->{headers}{'x-hop'}, { Location => "$otherbase/far?sig=$CAPABILITY" });
  });
  my $wheres = sub {
    [map { $_->{where} } sort { ($a->{where} eq 'api' ? 0 : 1) <=> ($b->{where} eq 'api' ? 0 : 1) }
      @{ $api->{arrived}->() }, @{ $other->{arrived}->() }]
  };
  my $clear = sub { $_->{clear}->() for $api, $other };
  # The credential where a listener may see it: where this API's own auth
  # puts it (a header, a Basic pair, a cookie, the query), or in the header
  # these cases set, which is all an API declaring no auth carries.
  my $carries = sub {
    my ($a) = @_;
    my ($pair) = ($a->{headers}{authorization} // '') =~ /\Abasic\s+(\S+)/i;
    return JSON::PP->new->canonical->encode($a->{headers}) =~ /\Q$SECRET\E/
      || ($a->{url} // '') =~ /\Q$SECRET\E/
      || (defined $pair && MIME::Base64::decode_base64($pair) =~ /\Q$SECRET\E/);
  };
  my $bare = sub {
    for my $a (@{ $other->{arrived}->() }) {
      $tally{leaked}++ if $carries->($a);
    }
    same($tally{leaked}, 0, 'no credential reached another origin');
  };
  my $opts_with = sub {
    my (%extra) = @_;
    return ProjectNameTestRunner::signed({ base => $api->{base},
      %{ ProjectNameTestRunner::credential($SECRET, $SECRET) }, clean => { values => [$SECRET] },
      headers => { authorization => "Bearer $SECRET" }, %extra });
  };
  my $client_with = sub { ProjectNameSDK->new(ProjectNameTestRunner::at_path($opts_with->(@_))) };
  # A signer that hashes the body cannot read a stream, so a stream goes out on
  # the scheme keyed pins; undef where the API declares none.
  my $stream_with = sub {
    my $opts = ProjectNameTestRunner::keyed(ProjectNameTestRunner::at_path($opts_with->(@_)));
    return defined $opts ? ProjectNameSDK->new($opts) : undef;
  };
  my $fetch = sub {
    my ($client, $path, $def) = @_;
    my $ctx = $client->get_root_ctx;
    return $ctx->{utility}{fetcher}->($ctx, $api->{base} . $path,
      { method => 'GET', headers => { authorization => "Bearer $SECRET" }, %$def });
  };
  my $refused = sub {
    my ($err, $label, $why) = @_;
    same(Scalar::Util::blessed($err) ? $err->code : "$err", 'binary_redirect_refused', "$label: refused");
    ok("$err" =~ $why, "$label: names the rule") if $why;
    ok("$err" !~ /\Q$CAPABILITY\E/, "$label: the Location is not named");
    $tally{refused}++;
  };

  # The slots that another origin can be tried with. A read that sends data is tried
  # by a 303, which drops its body, and by a 307, which keeps it.
  my @slots;
  my $acc = accessors($PROBE);
  for my $ename (sort keys %{ $CONFIG->{entity} }) {
    next unless defined $acc->{$ename};
    my $ops = $CONFIG->{entity}{$ename}{op} || {};
    for my $opname (qw(load update patch create remove)) {
      for my $point (points($ops, $opname)) {
        next if defined transfer_header($ops, $opname, $point);
        my %slot = (accessor => $acc->{$ename}, slot => slot_of($point), op => $opname, point => $point);
        if (reads_slot($ops, $opname, $point)) {
          push @slots, { %slot, way => 'read', hop => 'load' eq $opname ? 302 : 303 };
          push @slots, { %slot, way => 'send', hop => 307 }
            if 'load' ne $opname && %{ (filled($PROBE, $opname, $point, 'origin'))[0] };
        }
        push @slots, { %slot, way => 'write', hop => 307 } if writes_slot($ops, $opname, $point);
      }
    }
  }
  SKIP: {
    skip 'this SDK declares no binary slot', 1 unless @slots;
    pass('this SDK has a slot to send to another origin');
  }

  my %outcome = (read => 'a download follows to another origin, bare',
    send => 'a download that sends a body never follows to another origin',
    write => 'an upload never follows to another origin');
  for my $s (@slots) {
    my ($accessor, $slot, $op, $point, $way) = @$s{qw(accessor slot op point way)};
    subtest "$accessor slot \"$slot\": $outcome{$way}" => sub {
      $clear->();
      my $want = 'write' eq $way ? 'application/json' : $point->{response}{media};
      my $given = { base => $api->{base}, %{ ProjectNameTestRunner::credential($SECRET, $SECRET) },
        clean => { values => [$SECRET] },
        headers => { authorization => "Bearer $SECRET", 'x-want' => $want, 'x-hop' => "$s->{hop}" } };
      # A signer refuses a form it cannot hash, so there the header is the credential.
      my $unsigned = 'multipart' eq (($point->{body} || {})->{kind} // '') && ProjectNameTestRunner::signs($given);
      my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path(
        $unsigned ? { %$given, auth => { active => 0 } } : ProjectNameTestRunner::signed($given)));
      my $ent = $client->$accessor();
      $ent->data_set(params($point));
      $ent->match_set({ %{ params($point) },
        %{ 'write' eq $way || 'load' eq $op ? {} : (filled($client, $op, $point, 'origin'))[0] } });
      my $handle = $ent->binary('' eq $slot ? undef : $slot);
      my $explain = {};
      if ('read' eq $way) {
        same($handle->bytes(undef, { explain => $explain }), 'FAR-BYTES', 'the far bytes');
        same($wheres->(), ['api', 'other'], 'both origins reached');
        same([@{ $other->{arrived}->()->[0] }{qw(method body)}], ['GET', ''], 'the hop asks, and sends nothing');
        ok($carries->($api->{arrived}->()->[0]), 'the API got the credential');
        $bare->();
        $tally{followed}++;
      }
      else {
        my $err = refusal(sub { 'send' eq $way ? $handle->bytes(undef, { explain => $explain })
          : $handle->put($client->binary->bytes('UP', { type => $point->{body}{media} }), undef, { explain => $explain }) });
        $refused->($err, $way, qr/an upload never follows/);
        same($wheres->(), ['api'], 'only the API reached');
        ok(ref $explain->{err}, 'the explain record holds the error');
        ok(JSON::PP->new->allow_blessed->convert_blessed->allow_unknown->encode($explain) !~ /\Q$CAPABILITY\E/,
          'the explain record holds no capability');
      }
    };
  }

  subtest 'origins at the fetcher (O1 to O8)' => sub {
    # Where this SDK carries it, retry is on: it repeats no refusal.
    my $carried = ProjectNameConfig::make_config()->{feature} || {};
    my $feature = $carried->{retry} ? { retry => { active => 1, delay => { min => 1 } } } : {};
    my $client = $client_with->(feature => $feature);
    my $read = { transfer => { direction => 'read', slot => 'file' } };

    $clear->();
    my ($res, $err) = $fetch->($client, '/dl-out', $read);
    same([$err, drain($res)], [undef, 'FAR-BYTES'], 'O1: followed');
    same($wheres->(), ['api', 'other'], 'O1: arrivals');
    $bare->();
    my $cleaned = $client->get_root_ctx->{utility}{clean}->($client->get_root_ctx,
      "went to $otherbase/file?sig=$CAPABILITY&x=1");
    ok($cleaned !~ /\Q$CAPABILITY\E/, 'O1: the capability is masked');
    $tally{followed}++;

    my $plain = $client_with->();
    $clear->();
    ($res, $err) = $fetch->($plain, '/dl-out', {});
    same(drain($res), 'FAR-BYTES', 'O2: a record GET is followed as before');
    ok($plain->get_root_ctx->{utility}{clean}->($plain->get_root_ctx, $CAPABILITY) =~ /\Q$CAPABILITY\E/,
      'O2: nothing registered');
    ($res, $err) = $fetch->($plain, '/up-out', { method => 'PUT', body => 'UP' });
    same($res->{status}, 307, 'O2: a PUT with a body answers the 307');

    my $streamer = $stream_with->(feature => $feature);
    for my $up ([{ body => 'UP', transfer => { direction => 'write' } }, 'bytes'],
      [{ body => do { my @c = ('U', 'P'); sub { shift @c } }, transfer => { direction => 'write' } }, 'stream'],
      [{ body => 'UP', transfer => { direction => 'read' } }, 'read direction']) {
      my $via = 'stream' eq $up->[1] ? $streamer : $client;
      SKIP: {
        skip("O3 $up->[1]: " . ProjectNameTestRunner::UNKEYED(), 4) unless defined $via;
        $clear->();
        ($res, $err) = $fetch->($via, '/up-out', { method => 'PUT', %{ $up->[0] } });
        $refused->($err, "O3 $up->[1]", qr/an upload never follows/);
        same($wheres->(), ['api'], "O3 $up->[1]: only the API reached");
      }
    }

    $clear->();
    my $listed = $client_with->(feature => { binary => { hosts => ['localhost'] } });
    ($res, $err) = $fetch->($listed, '/up-out', { method => 'PUT', body => 'UP',
      transfer => { direction => 'write' } });
    same([$err, $res->{status}], [undef, 200], 'O4: a listed host takes the upload');
    same($other->{arrived}->()->[0]{body}, 'UP', 'O4: the other got the body');
    $bare->();
    $tally{followed}++;

    SKIP: {
      skip('O5 and O6: ' . ProjectNameTestRunner::UNKEYED(), 8) unless defined $streamer;
      $clear->();
      my @once = ('ON', 'CE');
      ($res, $err) = $fetch->($streamer, '/up-in', { method => 'PUT', body => sub { shift @once },
        transfer => { direction => 'write' } });
      $refused->($err, 'O5', qr/cannot be sent again/);
      same(scalar @{ $api->{arrived}->() }, 1, 'O5: one arrival');

      $clear->();
      my $reopened = 0;
      my $open = sub { my @c = ('RE', 'OPEN'); sub { shift @c } };
      ($res, $err) = $fetch->($streamer, '/up-in', { method => 'PUT', body => $open->(),
        reopen => sub { $reopened++; $open->() }, transfer => { direction => 'write' } });
      same([$err, $res->{status}], [undef, 200], 'O6: followed on its own origin');
      same($reopened, 1, 'O6: reopened once');
      my $arr = $api->{arrived}->();
      same([map { $_->{body} } @$arr], ['REOPEN', 'REOPEN'], 'O6: both carry the body');
      ok($carries->($arr->[1]), 'O6: the same origin kept its credential');
      $tally{followed}++;
    }

    $clear->();
    my $cdn = $client_with->(feature => { binary => { hosts => ['cdn.example.com'] } });
    ($res, $err) = $fetch->($cdn, '/dl-out', $read);
    $refused->($err, 'O7', qr/hosts option/);
    same($wheres->(), ['api'], 'O7: only the API reached');

    my $hop = sub {
      my ($from, $to, $hosts, $up) = @_;
      my $ctx = $client_with->(feature => { binary => { hosts => $hosts || [] } })->get_root_ctx;
      return ProjectNameUtilities::hop_refusal($ctx, { direction => $up ? 'write' : 'read' }, {},
        $from, $to);
    };
    same($hop->('https://a.example.com/x', 'https://b.example.com/y'), undef, 'O8: https to https');
    ok($hop->('https://a.example.com/x', 'http://b.example.com/y'), 'O8: https to http refused');
    ok($hop->('https://a.example.com/x', 'http://a.example.com/y'), 'O8: https to http, same host');
    ok($hop->('https://127.0.0.1/x', 'http://localhost/y'), 'O8: https loopback to http refused');
    ok($hop->('http://a.example.com/x', 'http://b.example.com/y'), 'O8: http to http, not loopback');
    ok($hop->('http://a.example.com/x', 'ftp://b.example.com/y'), 'O8: ftp refused');
    same($hop->('http://127.0.0.1:1/x', 'http://localhost:2/y'), undef, 'O8: loopback to loopback');
    same($hop->('http://a.example.com/x', 'http://b.example.com/y', ['b.example.com']), undef,
      'O8: a listed http host from http');
    ok($hop->('https://a.example.com/x', 'http://b.example.com/y', ['b.example.com']),
      'O8: a listed http host from https refused');
    ok($hop->('https://a.example.com/x', 'https://b.example.com/y', undef, 1),
      'O8: an upload to another https origin refused');
  } if @slots;

  $_->{stop}->() for $api, $other;
  my @lack = ((grep { 'read' eq $_->{way} } @slots) ? () : 'no read slot to follow',
    (grep { 'write' eq $_->{way} } @slots) ? () : 'no write slot to refuse');
  if (!@slots) {
    note('binary: origins skipped, this SDK declares no binary slot');
  }
  elsif (@lack) {
    note('binary: origins has ' . join(' and ', @lack));
  }
  note("binary: origins refused $tally{refused} redirect(s), followed $tally{followed}, "
    . "leaked $tally{leaked} credential(s)");
}


# Connect and idle limits on a file transfer, in place of a deadline on the
# whole exchange; a record request keeps the timeout feature's deadline.
{
  my $head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n";
  my $net = listener('127.0.0.1', 'limits', sub {
    my ($req) = @_;
    my $path = $req->{url} =~ s/\?.*//sr;
    return { noread => 1, steps => [{ hold => 1 }] } if '/stall-upload' eq $path;
    return { steps => [{ data => $head . "Content-Length: 100\r\n\r\n"
      . ('/stall-body' eq $path ? 'abc' : ''), hold => 1 }] } if $path =~ m{\A/stall-(?:headers|body)\z};
    return { steps => [{ data => $head . "Content-Length: 8\r\nConnection: close\r\n\r\n" },
      map { { after => 0.025 * $_, data => 'x' } } 1 .. 8] } if '/trickle' eq $path;
    return { steps => [{ hold => 1 }] };
  });
  my $fetch = sub {
    my ($binary, $path, $def, %extra) = @_;
    my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ base => $net->{base}, auth => { active => 0 },
      feature => { binary => $binary, %extra } }));
    my $ctx = $client->get_root_ctx;
    return $ctx->{utility}{fetcher}->($ctx, $net->{base} . $path, { method => 'GET', %$def });
  };
  my $read = { transfer => { direction => 'read' } };
  my $timeout = sub {
    my ($err, $kind, $ms, $label) = @_;
    same(Scalar::Util::blessed($err) ? $err->code : "$err", 'timeout', "$label: timeout");
    same($err->{timeout}, { kind => $kind, ms => $ms }, "$label: $kind $ms");
  };

  subtest 'limits (L1 to L7)' => sub {
    my ($res, $err) = $fetch->({ connect => 60 }, '/silent', $read);
    $timeout->($err, 'connect', 60, 'L1');

    for my $path ('/stall-headers', '/stall-body') {
      ($res, $err) = $fetch->({ idle => 1000 }, $path, $read);
      same([$err, $res->{status}], [undef, 200], "$path: the headers arrive");
      $timeout->(fails_with(sub { drain($res) }), 'idle', 1000, $path);
    }

    # With retry off: another attempt would find the stream spent.
    my $started = Time::HiRes::time();
    ($res, $err) = $fetch->({ idle => 100 }, '/stall-upload', { method => 'PUT',
      body => sub { 'u' x 65536 }, transfer => { direction => 'write' } }, retry => { active => 0 });
    $timeout->($err, 'idle', 100, 'L4');
    ok(Time::HiRes::time() - $started < 10, 'L4: no drain');

    # Wider than the trickle's gap by more than a loaded machine's stall.
    ($res, $err) = $fetch->({ idle => 1500 }, '/trickle', $read);
    same(drain($res), 'xxxxxxxx', 'L5: a trickle within idle');
    ok(eval { $res->{cancel}->(); 1 }, "L5: an answer read to its end can be let go: $@");

    ($res, $err) = $fetch->({ connect => 1, idle => 1 }, '/trickle', {});
    same(drain($res), 'xxxxxxxx', 'L6: a record request is not a transfer');

    my $generated = ProjectNameConfig::make_config()->{feature};
    return note('L7: this SDK carries no timeout feature')
      unless ref $generated eq 'HASH' && defined $generated->{timeout};
    ($res, $err) = $fetch->({ idle => 1500 }, '/trickle', $read, timeout => { active => 1, ms => 50 });
    same(drain($res), 'xxxxxxxx', 'L7: a transfer under the timeout feature');
    ($res, $err) = $fetch->({ idle => 1000 }, '/stall-body', $read, timeout => { active => 1, ms => 50 });
    $timeout->(fails_with(sub { drain($res) }), 'idle', 1000, 'L7 stall');
    ($res, $err) = $fetch->({}, '/silent', {}, timeout => { active => 1, ms => 50 });
    same(Scalar::Util::blessed($err) ? $err->code : "$err", 'timeout', 'L7: the feature\'s own timeout');
    ok(!defined $err->{timeout}, 'L7: no kind on the feature\'s own');
  };

  $net->{stop}->();
}

# The core read, with the binary feature off, holds a file answer to its
# coding, its type and its length, by the functions the feature uses.
subtest 'codec: core read: H31: the core read refuses a coded answer, another type and a short body' => sub {
  my $acc = accessors($PROBE);
  my @reads;
  for my $ename (sort keys %{ $CONFIG->{entity} }) {
    next unless defined $acc->{$ename};
    my $found = slot_reads($CONFIG->{entity}{$ename}{op} || {});
    push @reads, map { { accessor => $acc->{$ename}, op => $found->{$_}[0], point => $found->{$_}[1] } } sort keys %$found;
  }
  # A load's comes first.
  my ($read) = ((grep { 'load' eq $_->{op} } @reads), @reads);
  return plan skip_all => 'this SDK has no binary read' unless $read;
  my $FILE = 'CORE-' . ('c' x 95);
  my $media = $read->{point}{response}{media};
  my $core = sub {
    my ($status, $headers, $body) = @_;
    my @sent;
    my $sdk = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ base => 'http://api.test', auth => { active => 0 },
      system => { fetch => sub {
      push @sent, $_[1]{headers};
      return ({ status => $status, statusText => 'X', headers => $headers, json => sub { undef },
        stream => ref $body eq 'CODE' ? $body : do { my $b = $body; sub { my $c = $b; $b = undef; $c } } },
        undef);
    } } }));
    my $accessor = $read->{accessor};
    my $ent = $sdk->$accessor();
    $ent->data_set(params($read->{point}));
    $ent->match_set(params($read->{point}));
    my $action = action_of($read->{point});
    return (\@sent, defined $action ? $ent->binary($action) : $ent->binary);
  };
  my $refusal = sub {
    my $ok = eval { $_[0]->(); 1 };
    return $@ unless $ok;
    fail('expected a refusal');
    return ProjectNameError->new('none', 'no refusal');
  };
  my %typed = ('content-type' => $media, 'content-length' => length $FILE);

  my ($sent, $h) = $core->(200, { %typed, 'content-encoding' => 'identity, IDENTITY' }, $FILE);
  is($h->bytes, $FILE, 'identity listed twice is identity');
  is_deeply([ map { $sent->[0]{$_} } grep { 'accept-encoding' eq lc $_ } keys %{ $sent->[0] } ],
    ['identity'], 'the bytes as stored asked for');

  my $coded = $refusal->(sub { ($core->(200, { %typed, 'content-encoding' => 'gzip' }, $FILE))[1]->bytes });
  is($coded->code, 'binary_type_unexpected', 'coded');
  like("$coded", qr/content-encoding gzip/, 'names the coding');

  my $other = $refusal->(sub { ($core->(200, { 'content-type' => 'text/html' }, '<b>x'))[1]->bytes });
  is($other->code, 'binary_type_unexpected', 'another type');

  my $short = $refusal->(sub { ($core->(200, { %typed, 'content-length' => 200 }, $FILE))[1]->bytes });
  is($short->code, 'binary_truncated', 'short');
  like("$short", qr/100 of the 200 bytes/, 'counted');

  my $n = 0;
  my $failed = $refusal->(sub { ($core->(200, \%typed, sub {
    die "socket hang up\n" if $n++;
    return substr($FILE, 0, 40);
  }))[1]->bytes });
  is($failed->code, 'binary_truncated', 'a read that fails');
  unlike("$failed", qr/socket hang up/, 'without the platform text');

  my $status = $refusal->(sub { ($core->(304, \%typed, ''))[1]->bytes });
  is($status->code, 'request_status', 'a 304 is its status');
};

done_testing();
