# ProjectName SDK binary feature: session-graph plugin
#
# Microsoft Graph's upload session: ranges put to the URL that
# createUploadSession answers, which says in JSON what it still expects.
require_relative '../../../../utility/media'
require_relative '../../../../utility/transfer'

module ProjectNameBinarySessionGraph
  REVISION = "microsoft graph 1.0"
  # Each append but the last is a multiple of this, and each is under 60 MiB.
  GRAIN = 327680
  MOST = 191 * GRAIN
  RANGE = /\A\s*(\d+)\s*-\s*\d*\s*\z/.freeze

  # The lowest start of the ranges a session expects: its list need not name
  # each of them. UNFIT where the answer holds no list that can be read.
  def self.offset_of(record, size)
    ranges = record.is_a?(Hash) ? record["nextExpectedRanges"] : nil
    return ProjectNameUtilities::UNFIT unless ranges.is_a?(Array)
    starts = ranges.map { |range| range.to_s[RANGE, 1]&.to_i }
    return ProjectNameUtilities::UNFIT unless starts.all? { |at| !at.nil? && at <= ProjectNameUtilities::MAX_SAFE }
    starts.empty? ? size : starts.min
  end

  # An offset read never completes an upload: the URL is gone once one is.
  def self.told(said)
    phase, status, record = said.values_at("phase", "status", "record")
    return { "complete" => true } if "append" == phase && [200, 201].include?(status)
    return {} unless status.between?(200, 299)
    {
      "offset" => offset_of(record, said["size"]), "complete" => false,
      "expires" => record.is_a?(Hash) ? record["expirationDateTime"] : nil,
    }
  end
end

ProjectNameBinarySessionGraphPlugin = {
  "name" => "session-graph",
  "dialect" => "graph",
  "revision" => ProjectNameBinarySessionGraph::REVISION,
  "link" => {
    "signals" => true,
    "grain" => ProjectNameBinarySessionGraph::GRAIN,
    "most" => ProjectNameBinarySessionGraph::MOST,
    "empty" => false,
    "sized" => true,
    "bodied" => true,
    "offset" => ->(_size) { { "method" => "GET", "headers" => {} } },
    "append" => lambda do |offset, length, size, _last|
      { "method" => "PUT", "headers" => { "content-range" => "bytes #{offset}-#{offset + length - 1}/#{size}" } }
    end,
    "abandon" => -> { { "method" => "DELETE", "headers" => {} } },
    "told" => ->(said) { ProjectNameBinarySessionGraph.told(said) },
    "far" => {
      "asked" => lambda do |method, headers|
        next { "phase" => "offset" } if "GET" == method
        next { "phase" => "abandon" } if "DELETE" == method
        { "phase" => "append", "offset" => ProjectNameUtilities.header_value(headers, "content-range")[/\d+/].to_i }
      end,
      "answer" => lambda do |made|
        next { "status" => 204 } if "abandon" == made["phase"]
        append = "append" == made["phase"]
        next append ? { "status" => 201, "json" => made["record"] } : { "status" => 404 } if made["complete"]
        {
          "status" => append ? 202 : 200,
          "json" => { "expirationDateTime" => made["expires"], "nextExpectedRanges" => ["#{made["offset"]}-"] },
        }
      end,
    }.freeze,
  }.freeze,
}.freeze
