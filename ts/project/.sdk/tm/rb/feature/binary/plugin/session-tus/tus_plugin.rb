# ProjectName SDK binary feature: session-tus plugin
#
# tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
# request, appends with Upload-Offset, and reads the offset back from the
# answer. No extension is asked for.
require_relative '../../../../utility/transfer'

module ProjectNameBinarySessionTus
  VERSION = "1.0.0"
  APPEND_TYPE = "application/offset+octet-stream"

  # Each offset or size: digits only, nil when absent, UNFIT past a safe integer.
  def self.offset_of(headers)
    ProjectNameUtilities.header_integer(headers, "upload-offset")
  end

  def self.size_of(headers)
    ProjectNameUtilities.header_integer(headers, "upload-length")
  end

  def self.offset_headers
    { "tus-resumable" => VERSION }
  end

  def self.append_headers(offset)
    { "tus-resumable" => VERSION, "upload-offset" => offset.to_s, "content-type" => APPEND_TYPE }
  end

  def self.asked(method, headers)
    return { "phase" => "append", "offset" => offset_of(headers) } if "PATCH" == method
    { "phase" => "HEAD" == method ? "offset" : "abandon" }
  end

  def self.answer(made)
    headers = offset_headers
    headers["upload-offset"] = made["offset"].to_s unless "abandon" == made["phase"]
    headers["upload-length"] = made["size"].to_s if "offset" == made["phase"] && !made["size"].nil?
    { "status" => "offset" == made["phase"] ? 200 : 204, "headers" => headers }
  end
end

ProjectNameBinarySessionTusPlugin = {
  "name" => "session-tus",
  "dialect" => "tus",
  "revision" => "tus 1.0.0",
  "offset_headers" => -> { ProjectNameBinarySessionTus.offset_headers },
  "append_headers" => ->(offset, _length, _last) { ProjectNameBinarySessionTus.append_headers(offset) },
  "offset_of" => ->(headers) { ProjectNameBinarySessionTus.offset_of(headers) },
  "size_of" => ->(headers) { ProjectNameBinarySessionTus.size_of(headers) },
  "link" => {
    "signals" => false,
    "offset" => ->(_size) { { "method" => "HEAD", "headers" => ProjectNameBinarySessionTus.offset_headers } },
    "append" => lambda do |offset, _length, _size, _last|
      { "method" => "PATCH", "headers" => ProjectNameBinarySessionTus.append_headers(offset) }
    end,
    "abandon" => -> { { "method" => "DELETE", "headers" => ProjectNameBinarySessionTus.offset_headers } },
    "told" => lambda do |said|
      {
        "offset" => ProjectNameBinarySessionTus.offset_of(said["headers"]),
        "size" => ProjectNameBinarySessionTus.size_of(said["headers"]),
      }
    end,
    "far" => {
      "asked" => ->(method, headers) { ProjectNameBinarySessionTus.asked(method, headers) },
      "answer" => ->(made) { ProjectNameBinarySessionTus.answer(made) },
    }.freeze,
  }.freeze,
}.freeze
