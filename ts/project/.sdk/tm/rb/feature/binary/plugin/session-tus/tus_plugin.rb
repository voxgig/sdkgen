# ProjectName SDK binary feature: session-tus plugin
#
# tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
# request, appends with Upload-Offset, and reads the offset back from the
# answer. No extension is asked for.
require_relative '../../../../utility/transfer_utility'

module ProjectNameBinarySessionTus
  VERSION = "1.0.0"
  APPEND_TYPE = "application/offset+octet-stream"
end

# Each offset or size: digits only, nil when absent, UNFIT past a safe integer.
ProjectNameBinarySessionTusPlugin = {
  "name" => "session-tus",
  "dialect" => "tus",
  "revision" => "tus 1.0.0",
  "offset_headers" => -> { { "tus-resumable" => ProjectNameBinarySessionTus::VERSION } },
  "append_headers" => lambda do |offset, _length, _last|
    {
      "tus-resumable" => ProjectNameBinarySessionTus::VERSION,
      "upload-offset" => offset.to_s,
      "content-type" => ProjectNameBinarySessionTus::APPEND_TYPE,
    }
  end,
  "offset_of" => ->(headers) { ProjectNameUtilities.header_integer(headers, "upload-offset") },
  "size_of" => ->(headers) { ProjectNameUtilities.header_integer(headers, "upload-length") },
}.freeze
