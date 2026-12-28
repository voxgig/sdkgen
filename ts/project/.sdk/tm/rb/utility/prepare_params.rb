# ProjectName SDK utility: prepare_params
require_relative 'struct/voxgig_struct'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [Hash]
  PrepareParams = ->(ctx) {
    utility = ctx.utility
    point = ctx.point
    params = []
    if point
      args = ProjectNameStruct.getprop(point, "args")
      if args.is_a?(Hash)
        p = ProjectNameStruct.getprop(args, "params")
        params = p if p.is_a?(Array)
      end
    end
    out = {}
    params.each do |pd|
      next unless pd.is_a?(Hash) && pd["name"].is_a?(String) && !pd["name"].empty?
      val = utility.param.call(ctx, pd)
      out[pd["name"]] = val unless val.nil?
    end
    out
  }
end
