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
end

# Each offset or size: digits only, nil when absent, UNFIT past a safe integer.
ProjectNameBinarySessionRufhPlugin = {
  "name" => "session-rufh",
  "dialect" => "ietf",
  "revision" => ProjectNameBinarySessionRufh::REVISION,
  "offset_headers" => -> { { "upload-draft-interop-version" => ProjectNameBinarySessionRufh::INTEROP_VERSION } },
  "append_headers" => lambda do |offset, _length, last|
    {
      "upload-draft-interop-version" => ProjectNameBinarySessionRufh::INTEROP_VERSION,
      "upload-offset" => offset.to_s,
      "upload-complete" => last ? "?1" : "?0",
      "content-type" => ProjectNameBinarySessionRufh::APPEND_TYPE,
    }
  end,
  "offset_of" => ->(headers) { ProjectNameBinarySessionRufh.integer_of(headers, "upload-offset") },
  "size_of" => ->(headers) { ProjectNameBinarySessionRufh.integer_of(headers, "upload-length") },
  "limit_of" => ->(headers) { ProjectNameBinarySessionRufh.limit_of(headers) },
  "complete_of" => ->(headers) { ProjectNameBinarySessionRufh.complete_of(headers) },
}.freeze
