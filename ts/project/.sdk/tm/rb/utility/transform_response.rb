# ProjectName SDK utility: transform_response
require_relative 'struct/voxgig_struct'
require_relative '../core/helpers'
require_relative 'result_body'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [Object]
  TransformResponse = ->(ctx) {
    spec = ctx.spec
    result = ctx.result
    point = ctx.point
    spec.step = "resform" if spec
    return nil if result.nil? || !result.ok
    return result.resdata = result.body if ProjectNameUtilities.event_record?(ctx)
    transform = ProjectNameHelpers.to_map(ProjectNameStruct.getprop(point, "transform"))
    return nil unless transform
    resform = ProjectNameStruct.getprop(transform, "res")
    return nil unless resform
    resdata = ProjectNameStruct.transform({
      "ok" => result.ok, "status" => result.status, "statusText" => result.status_text,
      "headers" => result.headers, "body" => result.body, "err" => result.err,
      "resdata" => result.resdata, "resmatch" => result.resmatch,
    }, resform)
    result.resdata = resdata
    resdata
  }
end
