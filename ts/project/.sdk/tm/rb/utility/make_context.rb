# ProjectName SDK utility: make_context
require_relative '../core/context'
module ProjectNameUtilities
  # @param ctxmap [Hash]
  # @param basectx [ProjectNameContext, nil]
  # @return [ProjectNameContext]
  MakeContext = ->(ctxmap, basectx) {
    ProjectNameContext.new(ctxmap, basectx)
  }
end
