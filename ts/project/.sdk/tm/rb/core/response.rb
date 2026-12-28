# ProjectName SDK response

require_relative '../utility/struct/voxgig_struct'
require_relative '../utility/media'

class ProjectNameResponse
  attr_accessor :status, :status_text, :headers, :json_func, :json_only, :body, :err, :unreadable, :stream

  def initialize(resmap = {})
    resmap ||= {}
    s = ProjectNameStruct.getprop(resmap, "status")
    @status = s.is_a?(Numeric) ? s.to_i : -1
    st = ProjectNameStruct.getprop(resmap, "statusText")
    @status_text = st.is_a?(String) ? st : ""
    @headers = ProjectNameStruct.getprop(resmap, "headers")
    jf = ProjectNameStruct.getprop(resmap, "json")
    @json_func = jf.is_a?(Proc) ? jf : nil
    @body = ProjectNameStruct.getprop(resmap, "body")
    # An answer that names no body is read by its json alone, and stays an HTTP
    # failure where that raises.
    @json_only = @body.nil? && ProjectNameUtilities.body?(resmap)
    @json_func = quiet(@json_func) if @json_only && @json_func && 400 <= @status
    @err = ProjectNameStruct.getprop(resmap, "err")
    # Set by a transport that could not read a non-blank body as JSON.
    @unreadable = true == ProjectNameStruct.getprop(resmap, "unreadable")
    # A reader of the body, its headers readable before the first byte.
    st = ProjectNameStruct.getprop(resmap, "stream")
    st = @body if st.nil? && !@body.is_a?(String) && @body.respond_to?(:read)
    @stream = st
  end

  private

  def quiet(json_func)
    -> {
      begin
        json_func.call
      rescue StandardError
        nil
      end
    }
  end
end
