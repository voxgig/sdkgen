
import {
  Content,
  File,
  cmp,
  collectDeps,
  pkgDescription,
  authorInfo,
} from '@voxgig/sdkgen'


import type {
  Model,
} from '@voxgig/apidef'

import { minPerl, perlStringLiteral } from './utility_perl'


// Perl package manifest: a minimal ExtUtils::MakeMaker Makefile.PL,
// mirroring the struct perl port. The SDK is pure-Perl with zero non-core
// runtime deps (HTTP::Tiny transport, vendored Voxgig::Struct), so the
// manifest carries metadata only; any model-declared deps become PREREQ_PM.
const Package = cmp(async function Package(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  // CPAN-style distribution name, namespaced to model.origin
  // (e.g. "Voxgig::SDK::Solar" -> dist voxgig-sdk-solar).
  const Name = model.const.Name

  const minperl = minPerl(model, target)

  const deps = collectDeps(model, target.name, target.deps, ctx$.log)
  const prereq = deps
    .map((d: any) => `        '${d.name}' => '${d.version || '0'}',`)
    .join('\n')

  File({ name: 'Makefile.PL' }, () => {
    Content(`use strict;
use warnings;
use ExtUtils::MakeMaker;
use File::Find ();

# CPAN distribution metadata for the ${Name} SDK.
#
# NOTE: \`perl Makefile.PL\` (run by ExtUtils::MakeMaker) GENERATES a file
# named \`Makefile\`, which would clobber this port's hand-written
# \`Makefile\`. Never run it in place - the \`publish\` target in the
# hand-written Makefile copies the dist sources into a throwaway
# \`.release/\` directory and builds there instead.

# The SDK's files find each other by their place in this folder, so every one but
# the main module installs in that same place in a folder of the SDK's own.
my %PM = ('lib/${Name}SDK.pm' => '$(INST_LIB)/${Name}SDK.pm');
File::Find::find({
    no_chdir => 1,
    wanted   => sub {
        (my $path = $_) =~ s{^\\./}{};
        if (-d $_ && $path =~ m{^(?:t|blib|local|\\..+)$}) {
            $File::Find::prune = 1;
        }
        elsif (-f $_ && $path =~ /\\.pm$/) {
            $PM{$path} ||= '$(INST_LIB)/${Name}SDK/' . $path;
        }
    },
}, '.');

WriteMakefile(
    NAME             => '${Name}SDK',
    VERSION_FROM     => 'lib/${Name}SDK.pm',
    PM               => \\%PM,
    ABSTRACT         => ${perlStringLiteral(pkgDescription(model, target.name))},
    AUTHOR           => ${perlStringLiteral(authorInfo(model, target.name).name)},
    LICENSE          => 'mit',
    MIN_PERL_VERSION => '${minperl}',
${prereq ? `    PREREQ_PM        => {\n${prereq}\n    },\n` : ''});
`)
  })
})


export {
  Package
}
