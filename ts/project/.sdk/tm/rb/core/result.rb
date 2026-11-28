# ProjectName SDK result

require_relative '../utility/struct/voxgig_struct'

class ProjectNameResult
  attr_accessor :ok, :status, :status_text, :headers, :body, :text, :err, :resdata, :resmatch,
                :paging, :streaming, :stream

  def initialize(resmap = {})
    resmap ||= {}
    @ok = ProjectNameStruct.getprop(resmap, "ok") == true
    s = ProjectNameStruct.getprop(resmap, "status")
    @status = s.is_a?(Numeric) ? s.to_i : -1
    st = ProjectNameStruct.getprop(resmap, "statusText")
    @status_text = st.is_a?(String) ? st : ""
    h = ProjectNameStruct.getprop(resmap, "headers")
    @headers = h.is_a?(Hash) ? h : {}
    @body = ProjectNameStruct.getprop(resmap, "body")
    # The body verbatim, where the transport read it as text.
    @text = ProjectNameStruct.getprop(resmap, "text")
    @err = ProjectNameStruct.getprop(resmap, "err")
    @resdata = ProjectNameStruct.getprop(resmap, "resdata")
    rm = ProjectNameStruct.getprop(resmap, "resmatch")
    @resmatch = rm.is_a?(Hash) ? rm : nil
  end
end
