# ProjectName SDK response

require_relative '../utility/struct/voxgig_struct'

class ProjectNameResponse
  attr_accessor :status, :status_text, :headers, :json_func, :body, :err, :unreadable, :stream

  def initialize(resmap = {})
    resmap ||= {}
    s = VoxgigStruct.getprop(resmap, "status")
    @status = s.is_a?(Numeric) ? s.to_i : -1
    st = VoxgigStruct.getprop(resmap, "statusText")
    @status_text = st.is_a?(String) ? st : ""
    @headers = VoxgigStruct.getprop(resmap, "headers")
    jf = VoxgigStruct.getprop(resmap, "json")
    @json_func = jf.is_a?(Proc) ? jf : nil
    @body = VoxgigStruct.getprop(resmap, "body")
    @err = VoxgigStruct.getprop(resmap, "err")
    # Set by a transport that could not read a non-blank body as JSON.
    @unreadable = true == VoxgigStruct.getprop(resmap, "unreadable")
    # A reader of the body, its headers readable before the first byte.
    st = VoxgigStruct.getprop(resmap, "stream")
    st = @body if st.nil? && !@body.is_a?(String) && @body.respond_to?(:read)
    @stream = st
  end
end
