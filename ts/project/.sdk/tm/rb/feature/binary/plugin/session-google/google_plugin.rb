# ProjectName SDK binary feature: session-google plugin
#
# Google's resumable upload: ranges put to the URL that opening one answers. Its
# status says whether the file is there, and a header how much of it is until then.
require_relative '../../../../utility/media'
require_relative '../../../../utility/transfer'

module ProjectNameBinarySessionGoogle
  REVISION = "google resumable upload"
  PARTIAL = 308
  # Each append but the last is a multiple of this.
  GRAIN = 262144
  RANGE = /\A\s*bytes=0-(\d+)\s*\z/i.freeze

  # How many bytes are held: none where the answer names no range.
  def self.offset_of(headers)
    range = ProjectNameUtilities.header_value(headers, "range")
    return 0 if range.empty?
    last = range[RANGE, 1]&.to_i
    last.nil? || ProjectNameUtilities::MAX_SAFE <= last ? ProjectNameUtilities::UNFIT : last + 1
  end

  def self.told(said)
    return { "offset" => offset_of(said["headers"]), "complete" => false } if PARTIAL == said["status"]
    return {} unless [200, 201].include?(said["status"])
    { "offset" => "offset" == said["phase"] ? said["size"] : nil, "complete" => true }
  end

  def self.asked(method, headers)
    range = ProjectNameUtilities.header_value(headers, "content-range")
    return { "phase" => "abandon" } if "DELETE" == method
    from = range[/\Abytes (\d+)/, 1]
    return { "phase" => "offset" } if from.nil? && !range.end_with?("/0")
    { "phase" => "append", "offset" => from.to_i }
  end

  def self.answer(made)
    return { "status" => 499 } if "abandon" == made["phase"]
    return { "status" => 200, "json" => made["record"] } if made["complete"]
    { "status" => PARTIAL, "headers" => made["offset"].zero? ? {} : { "range" => "bytes=0-#{made["offset"] - 1}" } }
  end
end

ProjectNameBinarySessionGooglePlugin = {
  "name" => "session-google",
  "dialect" => "google",
  "revision" => ProjectNameBinarySessionGoogle::REVISION,
  "link" => {
    "signals" => true,
    "grain" => ProjectNameBinarySessionGoogle::GRAIN,
    "sized" => true,
    "partial" => [ProjectNameBinarySessionGoogle::PARTIAL].freeze,
    "offset" => lambda do |size|
      { "method" => "PUT", "headers" => { "content-length" => "0", "content-range" => "bytes */#{size}" } }
    end,
    "append" => lambda do |offset, length, size, _last|
      range = length.zero? ? "*" : "#{offset}-#{offset + length - 1}"
      { "method" => "PUT", "headers" => { "content-range" => "bytes #{range}/#{size}" } }
    end,
    "abandon" => -> { { "method" => "DELETE", "headers" => { "content-length" => "0" } } },
    "told" => ->(said) { ProjectNameBinarySessionGoogle.told(said) },
    "far" => {
      "asked" => ->(method, headers) { ProjectNameBinarySessionGoogle.asked(method, headers) },
      "answer" => ->(made) { ProjectNameBinarySessionGoogle.answer(made) },
    }.freeze,
  }.freeze,
}.freeze
