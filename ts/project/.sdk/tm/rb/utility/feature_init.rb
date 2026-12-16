# ProjectName SDK utility: feature_init
require_relative 'struct/voxgig_struct'
require_relative 'option'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @param f [ProjectNameBaseFeature]
  # @return [void]
  FeatureInit = ->(ctx, f) {
    fopts = ProjectNameUtilities.feature_options(ctx, f.get_name)
    f.init(ctx, fopts) if fopts["active"] == true
  }
end
