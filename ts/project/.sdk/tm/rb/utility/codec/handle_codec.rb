# ProjectName SDK utility: binary handle
require_relative '../binary'
require_relative '../media'
require_relative '../../core/error'

# An entity's named bytes. Each call is one run of the entity's own
# operation on the slot's point. In core only whole, in-memory bodies move;
# with the binary feature active, every call is the feature's, given
# `{ "entity", "slot", "op", "select", "direction" }`, and `"filed"`, the call
# that would move the bytes directly, where a link does.
#
# A slot, as the entity component derived it from the model, is `{ "action",
# "read"?, "write"?, "max"?, "link"? }`: the action whose points move its bytes
# ("" for the entity's own), the operations that read and write them, the most
# bytes that write takes, and by direction the operation that hands out a link to
# them, `{ "op", "action", "session"? }`, with the upload sessions it can open.
class ProjectNameBinaryHandle
  # @param entity [Object]
  # @param slots [Hash]
  # @param slot [String, nil]
  # @return [void]
  def initialize(entity, slots, slot = nil)
    @entity = entity
    @slot = slot.nil? ? "" : slot.to_s
    @def = slots[@slot]
  end

  # @return [String]
  def name
    @slot
  end

  # The whole body, or one range of it, within maxBuffer.
  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [String]
  def bytes(opts = nil, ctrl = nil)
    call = call_of("read")
    return feature.bytes(call, opts, ctrl) unless feature.nil?
    raise inactive("read a range") if opts.is_a?(Hash) && !(opts["range"] || opts[:range]).nil?
    transfer = { "slot" => @slot, "direction" => "read" }
    @entity.public_send(call["op"], call["select"], (ctrl || {}).merge("transfer" => transfer))
    transfer["bytes"] || "".b
  end

  # Sends a source as the slot's body, or the rest of it to the upload session
  # of the token given as "resume"; answers the entity.
  # @param source [Object]
  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Object]
  def put(source, opts = nil, ctrl = nil)
    call = ProjectNameUtilities.binary_opt(opts, "resume").nil? ? call_of("write", source, opts) : resumed
    return feature.put(call, source, opts, ctrl) unless feature.nil?
    transfer = { "slot" => @slot, "direction" => "write" }
    @entity.public_send(call["op"], call["select"].merge(ProjectNameUtilities::RAW_BODY => source),
      (ctrl || {}).merge("transfer" => transfer))
    @entity
  end

  # Where the slot's bytes move, for a caller that moves them itself: a
  # capability, so a secret. The entity's record is left as it is.
  # @param way [String] "read" or "write"
  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Hash] "url", "headers", and the "method", "session", "fields",
  #   "file", "expires" and "complete" that the link has
  def link(way, opts = nil, ctrl = nil)
    call = linked(way.to_s)
    feature.link(call, opts, ctrl)
  end

  # The body as it arrives, at constant memory: an Enumerable of chunks.
  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Enumerable]
  def stream(opts = nil, ctrl = nil)
    needed("stream").stream(call_of("read"), opts, ctrl)
  end

  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Enumerable]
  def open(opts = nil, ctrl = nil)
    needed("open").stream(call_of("read"), opts, ctrl)
  end

  # The body copied into an IO or a callable; answers the entity.
  # @param sink [IO, #call]
  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Object]
  def pipe(sink, opts = nil, ctrl = nil)
    needed("pipe").pipe(call_of("read"), sink, opts, ctrl)
  end

  # The body written to the caller's path; answers the entity.
  # @param path [String]
  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Object]
  def save(path, opts = nil, ctrl = nil)
    needed("save").save(call_of("read"), path, opts, ctrl)
  end

  # Under the server's name, once made safe; answers the entity.
  # @param dir [String]
  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Object]
  def save_into(dir, opts = nil, ctrl = nil)
    needed("save_into").save_into(call_of("read"), dir, opts, ctrl)
  end

  # What the server said of the last completed transfer of this slot.
  # @return [Hash, nil]
  def info
    slot_known
    feature&.info(@entity, @slot)
  end

  # What resumes this slot's last partial download or session upload: a secret.
  # @return [Hash, nil]
  def token
    slot_known
    found = feature
    found.respond_to?(:token) ? found.token(@entity, @slot) : nil
  end

  private

  # @return [Hash]
  def slot_known
    return @def unless @def.nil?
    raise ProjectNameError.new("Entity \"#{@entity.get_name}\" has no binary slot \"#{@slot}\".",
      code: "binary_slot_unknown")
  end

  # @return [Object, nil]
  def feature
    @entity.get_client._binary
  end

  # @param what [String]
  # @return [Object]
  def needed(what)
    found = feature
    return found unless found.nil?
    raise unlinked("read") if !@def.nil? && @def["read"].nil? && !link_of("read").nil?
    raise inactive(what)
  end

  # @param way [String]
  # @return [Hash, nil] the operation that hands out a link that way
  def link_of(way)
    (@def["link"] || {})[way]
  end

  # @param way [String]
  # @param source [Object]
  # @param opts [Hash, nil]
  # @return [Hash]
  def call_of(way, source = nil, opts = nil)
    slot = slot_known
    return linked(way) if !link_of(way).nil? && (slot[way].nil? || over?(source, opts))
    raise refused(way, ".") if slot[way].nil?
    of(way, slot[way], slot["action"])
  end

  # @return [Hash]
  def resumed
    slot = slot_known
    link = link_of("write")
    if (link || {})["session"].nil? && !(slot["write"] || link).nil?
      raise ProjectNameError.new("The binary slot \"#{@slot}\" of entity \"#{@entity.get_name}\" is not " \
        "written in an upload session, so no token resumes a write of it.", code: "binary_resume_invalid")
    end
    linked("write")
  end

  # More than the direct write takes, which goes by the link where this SDK can.
  # @param source [Object]
  # @param opts [Hash, nil]
  # @return [Boolean]
  def over?(source, opts)
    return false if @def["max"].nil?
    size = ProjectNameUtilities.as_source(source)&.size
    size = ProjectNameUtilities.binary_opt(opts, "size") if size.nil? && !(link_of("write") || {})["session"].nil?
    size.is_a?(Numeric) && @def["max"] < size && links?
  end

  # @return [Boolean]
  def links?
    feature.respond_to?(:source) && !feature.source("link").nil?
  end

  # The call that gets the slot's link, filed as the one it stands for.
  # @param way [String]
  # @return [Hash]
  def linked(way)
    slot = slot_known
    link = link_of(way)
    raise refused(way, " by a link.") if link.nil?
    raise unlinked(way) unless links?
    direct = "read" == way ? "load" : %w[create update patch].include?(link["op"]) ? link["op"] : "update"
    of(way, link["op"], link["action"]).merge("filed" => { "op" => slot[way] || direct, "action" => @slot })
  end

  # @param way [String]
  # @param op [String]
  # @param action [String, nil]
  # @return [Hash]
  def of(way, op, action)
    {
      "entity" => @entity,
      "slot" => @slot,
      "op" => op,
      "select" => action.to_s.empty? ? {} : { "$action" => action },
      "direction" => way,
    }
  end

  # @param way [String]
  # @param why [String]
  # @return [ProjectNameError]
  def refused(way, why)
    ProjectNameError.new("The binary slot \"#{@slot}\" of entity \"#{@entity.get_name}\" cannot be " \
      "#{way == 'read' ? 'read' : 'written'}#{why}", code: "binary_slot_direction")
  end

  # @param way [String]
  # @return [ProjectNameError]
  def unlinked(way)
    ProjectNameError.new("The binary slot \"#{@slot}\" of entity \"#{@entity.get_name}\" is " \
      "#{way == 'read' ? 'read' : 'written'} by a link: that needs the binary feature's indirect plugin, " \
      "which this SDK does not have active.", code: "binary_feature_inactive")
  end

  # @param what [String]
  # @return [ProjectNameError]
  def inactive(what)
    ProjectNameError.new("The binary slot \"#{@slot}\" of entity \"#{@entity.get_name}\" cannot " \
      "#{what} without the binary feature; in core it answers bytes and put.",
      code: "binary_feature_inactive")
  end
end
