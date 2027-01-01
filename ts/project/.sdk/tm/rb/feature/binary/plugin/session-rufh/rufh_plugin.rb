# ProjectName SDK binary feature: session-rufh plugin
#
# "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16
# (interop version 11): appends carry Upload-Offset and Upload-Complete, the
# last one true, and a server's Upload-Limit max-append-size bounds each.
require_relative '../../../../utility/transfer'

module ProjectNameBinarySessionRufh
  REVISION = "draft-ietf-httpbis-resumable-upload-16"
  INTEROP_VERSION = "11"
  APPEND_TYPE = "application/partial-upload"

  # A header's value without the parameters a structured field may carry.
  def self.bare_item(headers, name)
    ProjectNameUtilities.header_value(headers, name)[/\A[^;]*/].strip
  end

  def self.integer_of(headers, name)
    ProjectNameUtilities.header_integer({ name => bare_item(headers, name) }, name)
  end

  # Upload-Complete is a structured boolean; anything else says nothing.
  def self.complete_of(headers)
    text = bare_item(headers, "upload-complete")
    text == "?1" ? true : text == "?0" ? false : nil
  end

  # Upload-Limit is a structured dictionary; only max-append-size bounds an append.
  def self.limit_of(headers)
    ProjectNameUtilities.header_value(headers, "upload-limit").split(",").each do |item|
      m = item.match(/\A\s*max-append-size\s*=\s*(\d+)\s*(?:;.*)?\z/)
      next if m.nil?
      n = m[1].to_i
      return n if 0 < n && n <= ProjectNameUtilities::MAX_SAFE
    end
    nil
  end

  # Each offset or size: digits only, nil when absent, UNFIT past a safe integer.
  def self.offset_of(headers)
    integer_of(headers, "upload-offset")
  end

  def self.size_of(headers)
    integer_of(headers, "upload-length")
  end

  def self.offset_headers
    { "upload-draft-interop-version" => INTEROP_VERSION }
  end

  def self.append_headers(offset, last)
    {
      "upload-draft-interop-version" => INTEROP_VERSION,
      "upload-offset" => offset.to_s,
      "upload-complete" => last ? "?1" : "?0",
      "content-type" => APPEND_TYPE,
    }
  end

  def self.told(said)
    headers = said["headers"]
    {
      "offset" => offset_of(headers), "size" => size_of(headers), "limit" => limit_of(headers),
      "complete" => complete_of(headers),
    }
  end

  def self.asked(method, headers)
    return { "phase" => "append", "offset" => offset_of(headers) } if "PATCH" == method
    { "phase" => "HEAD" == method ? "offset" : "abandon" }
  end

  def self.answer(made)
    headers = offset_headers
    unless "abandon" == made["phase"]
      headers.merge!("upload-offset" => made["offset"].to_s, "upload-complete" => made["complete"] ? "?1" : "?0")
    end
    headers["upload-length"] = made["size"].to_s if "offset" == made["phase"] && !made["size"].nil?
    { "status" => "append" == made["phase"] && made["complete"] ? 200 : 204, "headers" => headers }
  end
end

ProjectNameBinarySessionRufhPlugin = {
  "name" => "session-rufh",
  "dialect" => "ietf",
  "revision" => ProjectNameBinarySessionRufh::REVISION,
  "offset_headers" => -> { ProjectNameBinarySessionRufh.offset_headers },
  "append_headers" => ->(offset, _length, last) { ProjectNameBinarySessionRufh.append_headers(offset, last) },
  "offset_of" => ->(headers) { ProjectNameBinarySessionRufh.offset_of(headers) },
  "size_of" => ->(headers) { ProjectNameBinarySessionRufh.size_of(headers) },
  "limit_of" => ->(headers) { ProjectNameBinarySessionRufh.limit_of(headers) },
  "complete_of" => ->(headers) { ProjectNameBinarySessionRufh.complete_of(headers) },
  "link" => {
    "signals" => true,
    "offset" => ->(_size) { { "method" => "HEAD", "headers" => ProjectNameBinarySessionRufh.offset_headers } },
    "append" => lambda do |offset, _length, _size, last|
      { "method" => "PATCH", "headers" => ProjectNameBinarySessionRufh.append_headers(offset, last) }
    end,
    "abandon" => -> { { "method" => "DELETE", "headers" => ProjectNameBinarySessionRufh.offset_headers } },
    "told" => ->(said) { ProjectNameBinarySessionRufh.told(said) },
    "far" => {
      "asked" => ->(method, headers) { ProjectNameBinarySessionRufh.asked(method, headers) },
      "answer" => ->(made) { ProjectNameBinarySessionRufh.answer(made) },
    }.freeze,
  }.freeze,
}.freeze
