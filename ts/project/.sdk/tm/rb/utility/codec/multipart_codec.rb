# ProjectName SDK utility: multipart codec
require 'securerandom'
require_relative '../binary'

module ProjectNameUtilities
  MULTIPART_MEDIA = "multipart/form-data"
  OCTET_MEDIA = "application/octet-stream"
  CRLF = "\r\n"

  # @param _ctx [ProjectNameContext, nil]
  # @return [String]
  MultipartBoundary = ->(_ctx) { SecureRandom.hex(16) }

  # Inside a quoted header parameter nothing may end the quote or the line.
  # @param text [String]
  # @return [String]
  def self.multipart_quoted(text)
    text.gsub(/[\\"\r\n]/, "\\" => "%5C", "\"" => "%22", "\r" => "%0D", "\n" => "%0A")
  end

  # A local path never leaves: only its last segment, and nothing for an empty one.
  # @param name [Object]
  # @return [String, nil]
  def self.base_name(name)
    return nil unless name.is_a?(String)
    base = name.split(/[\\\/]/, -1).last.to_s
    base.empty? ? nil : base
  end

  # @param ctx [ProjectNameContext]
  # @param name [String]
  # @param field [Hash]
  # @param value [Object]
  # @return [Array(Hash, nil), Array(nil, ProjectNameError)]
  def self.file_part(ctx, name, field, value)
    content = value
    filename = nil
    type = nil

    if source?(value)
      content = value.is_a?(ProjectNameBinarySource) ? value.data : value
      filename = base_name(value.name)
      type = value.type
    end

    if read_once?(content)
      return ctx.make_error("binary_feature_inactive",
        "The multipart field \"#{name}\" holds a stream, which needs the binary feature: " \
        "pass bytes, a Blob or a source.")
    end

    {
      "name" => name,
      "filename" => filename,
      "type" => type || field["media"] || OCTET_MEDIA,
      "content" => source?(content) || bytes?(content) ? content : to_bytes(item_text(content)),
    }
  end

  # @param name [String]
  # @param field [Hash]
  # @param value [Object]
  # @return [Hash]
  def self.text_part(name, field, value)
    {
      "name" => name,
      "type" => field["media"],
      "content" => bytes?(value) ? value : to_bytes(item_text(value)),
    }
  end

  # @param ctx [ProjectNameContext]
  # @param data [Hash, nil]
  # @param lifted [Hash]
  # @return [Array(Hash, nil), Array(nil, ProjectNameError)]
  EncodeMultipart = ->(ctx, data, lifted) {
    body = ProjectNameStruct.getprop(ctx.point, "body")
    boundary = ctx.utility.multipart_boundary.call(ctx).to_s
    chunks = []

    ProjectNameUtilities.body_items(body, data, lifted).each do |item|
      part = if item["binary"]
               ProjectNameUtilities.file_part(ctx, item["name"], item["field"], item["value"])
             else
               ProjectNameUtilities.text_part(item["name"], item["field"], item["value"])
             end
      return part if part.is_a?(ProjectNameError)

      if part["type"].is_a?(String) && part["type"].match?(/[\r\n]/)
        return ctx.make_error("binary_source_refused",
          "The media type of the multipart field \"#{item['name']}\" contains a line break.")
      end

      head = "--#{boundary}#{CRLF}Content-Disposition: form-data; name=\"" +
        ProjectNameUtilities.multipart_quoted(part["name"]) + "\"" +
        (part["filename"].nil? ? "" : "; filename=\"" +
          ProjectNameUtilities.multipart_quoted(part["filename"]) + "\"") + CRLF +
        (part["type"].nil? ? "" : "Content-Type: #{part['type']}#{CRLF}") + CRLF
      content = part["content"]
      chunks << ProjectNameUtilities.to_bytes(head) << (content.is_a?(String) ? content.b : content) << CRLF.b
    end

    chunks << "--#{boundary}--#{CRLF}".b

    media = ProjectNameStruct.getprop(body, "media")
    declared = media.is_a?(String) ? media.split(";").first.to_s.strip : ""
    type = (declared.empty? ? MULTIPART_MEDIA : declared) + "; boundary=" + boundary
    if chunks.any? { |chunk| ProjectNameUtilities.source?(chunk) }
      return { "type" => type, "body" => ProjectNameBodyPlan.new(chunks, type) }
    end
    { "type" => type, "body" => chunks.join.b }
  }
end
