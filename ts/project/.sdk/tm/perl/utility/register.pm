# ProjectName SDK utility registration

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }

require(Cwd::abs_path("$__dir/../core/utility_type.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/clean.pm"));
require(Cwd::abs_path("$__dir/done.pm"));
require(Cwd::abs_path("$__dir/make_error.pm"));
require(Cwd::abs_path("$__dir/feature_add.pm"));
require(Cwd::abs_path("$__dir/feature_hook.pm"));
require(Cwd::abs_path("$__dir/feature_init.pm"));
require(Cwd::abs_path("$__dir/fetcher.pm"));
require(Cwd::abs_path("$__dir/make_fetch_def.pm"));
require(Cwd::abs_path("$__dir/make_context.pm"));
require(Cwd::abs_path("$__dir/make_options.pm"));
require(Cwd::abs_path("$__dir/make_request.pm"));
require(Cwd::abs_path("$__dir/make_response.pm"));
require(Cwd::abs_path("$__dir/make_result.pm"));
require(Cwd::abs_path("$__dir/make_point.pm"));
require(Cwd::abs_path("$__dir/make_spec.pm"));
require(Cwd::abs_path("$__dir/make_url.pm"));
require(Cwd::abs_path("$__dir/param.pm"));
require(Cwd::abs_path("$__dir/plain.pm"));
require(Cwd::abs_path("$__dir/prepare_auth.pm"));
require(Cwd::abs_path("$__dir/prepare_body.pm"));
require(Cwd::abs_path("$__dir/prepare_headers.pm"));
require(Cwd::abs_path("$__dir/prepare_method.pm"));
require(Cwd::abs_path("$__dir/prepare_params.pm"));
require(Cwd::abs_path("$__dir/prepare_path.pm"));
require(Cwd::abs_path("$__dir/prepare_query.pm"));
require(Cwd::abs_path("$__dir/graphql.pm"));
require(Cwd::abs_path("$__dir/result_basic.pm"));
require(Cwd::abs_path("$__dir/result_body.pm"));
require(Cwd::abs_path("$__dir/result_headers.pm"));
require(Cwd::abs_path("$__dir/transform_request.pm"));
require(Cwd::abs_path("$__dir/transform_response.pm"));
require(Cwd::abs_path("$__dir/codec/index.pm"));

$ProjectNameUtility::REGISTRAR = sub {
  my ($u) = @_;
  for my $k (keys %ProjectNameUtilities::REGISTRY) {
    $u->{$k} = $ProjectNameUtilities::REGISTRY{$k};
  }
  # The body codecs this SDK was generated with; see codec/index.pm.
  $u->{codec} = { %ProjectNameUtilities::CODEC };
  $u->{multipart_boundary} = $ProjectNameUtilities::CODEC{multipart_boundary}
    if exists $ProjectNameUtilities::CODEC{multipart_boundary};
  # The vendored struct utility, reachable as $utility->{struct}{<fn>}.
  $u->{struct} = ProjectNameHelpers::struct_facade();
};

1;
