# ProjectName SDK utility: transform_response
require_relative 'struct/voxgig_struct'
require_relative '../core/helpers'
require_relative 'result_body'
module ProjectNameUtilities
  FORM_PATH = /\A`([^`$.]+(?:\.[^`$.]+)*)`\z/

  # The path of a transform that is one plain path: it reads a value and shapes
  # none, so its reader takes the value as it stands.
  # @param form [Object]
  # @return [String, nil]
  def self.form_path(form)
    form.is_a?(String) ? form[FORM_PATH, 1] : nil
  end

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
    source = {
      "ok" => result.ok, "status" => result.status, "statusText" => result.status_text,
      "headers" => result.headers, "body" => result.body, "err" => result.err,
      "resdata" => result.resdata, "resmatch" => result.resmatch,
    }
    path = ProjectNameUtilities.form_path(resform)
    result.resdata = path.nil? ? ProjectNameStruct.transform(source, resform) : ProjectNameStruct.getpath(source, path)
  }
end
