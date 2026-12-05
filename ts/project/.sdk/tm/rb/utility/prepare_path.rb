# ProjectName SDK utility: prepare_path
require_relative 'struct/voxgig_struct'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [String]
  PreparePath = ->(ctx) {
    point = ctx.point
    parts = []
    if point
      p = ProjectNameStruct.getprop(point, "parts")
      parts = p if p.is_a?(Array)
    end
    ProjectNameStruct.join(parts, "/", true)
  }
end
