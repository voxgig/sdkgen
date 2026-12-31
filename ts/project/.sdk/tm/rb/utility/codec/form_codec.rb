# ProjectName SDK utility: form codec
require_relative '../binary'

module ProjectNameUtilities
  FORM_MEDIA = "application/x-www-form-urlencoded"

  # application/x-www-form-urlencoded byte serialisation: alphanumerics and
  # `*-._` as they are, a space as `+`, every other byte as %HH.
  # @param bytes [String]
  # @return [String]
  def self.form_escape(bytes)
    out = +""
    bytes.each_byte do |byte|
      if (0x30..0x39).cover?(byte) || (0x41..0x5a).cover?(byte) || (0x61..0x7a).cover?(byte) ||
          byte == 0x2a || byte == 0x2d || byte == 0x2e || byte == 0x5f
        out << byte.chr
      elsif byte == 0x20
        out << "+"
      else
        out << format("%%%02X", byte)
      end
    end
    out
  end

  # @param ctx [ProjectNameContext]
  # @param name [String]
  # @param value [Object]
  # @return [Array(String, nil), Array(nil, ProjectNameError)]
  def self.form_value(ctx, name, value)
    content = value.is_a?(ProjectNameBinarySource) ? value.data : value
    if read_once?(content) || source?(content)
      return ctx.make_error("binary_source_refused",
        "The form field \"#{name}\" holds a file or a stream, which a form body cannot carry: pass its bytes.")
    end
    bytes?(content) ? content : to_bytes(item_text(content))
  end

  # @param ctx [ProjectNameContext]
  # @param data [Hash, nil]
  # @param lifted [Hash]
  # @return [Array(Hash, nil), Array(nil, ProjectNameError)]
  EncodeForm = ->(ctx, data, lifted) {
    body = ProjectNameStruct.getprop(ctx.point, "body")
    pairs = []

    ProjectNameUtilities.body_items(body, data, lifted).each do |item|
      value = ProjectNameUtilities.form_value(ctx, item["name"], item["value"])
      return value if value.is_a?(ProjectNameError)
      pairs << ProjectNameUtilities.form_escape(ProjectNameUtilities.to_bytes(item["name"])) + "=" +
        ProjectNameUtilities.form_escape(value)
    end

    media = ProjectNameStruct.getprop(body, "media")
    { "type" => media.is_a?(String) && !media.empty? ? media : FORM_MEDIA, "body" => pairs.join("&") }
  }
end
