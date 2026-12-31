# ProjectName SDK utility: binary handle
require_relative '../media'
require_relative '../../core/error'

# An entity's named bytes. Each call is one run of the entity's own
# operation on the slot's point. In core only whole, in-memory bodies move;
# with the binary feature active, every call is the feature's, given
# `{ "entity", "slot", "op", "select", "direction" }`. A slot, as the entity
# component derived it from the model, is the action whose points move its
# bytes ("" for the entity's own) and the operations that read and write
# them: `{ "action", "read"?, "write"?, "omit"? }`. A read that is no load
# sends the entity's match as its data, less the names in `omit`.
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
    call = call_of("read", opts)
    return feature.bytes(call, opts, ctrl) unless feature.nil?
    raise inactive("read a range") if opts.is_a?(Hash) && !(opts["range"] || opts[:range]).nil?
    transfer = { "slot" => @slot, "direction" => "read" }
    @entity.public_send(call["op"], call["select"], (ctrl || {}).merge("transfer" => transfer))
    transfer["bytes"] || "".b
  end

  # Sends a source as the slot's body; answers the entity.
  # @param source [Object]
  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Object]
  def put(source, opts = nil, ctrl = nil)
    call = call_of("write")
    return feature.put(call, source, opts, ctrl) unless feature.nil?
    transfer = { "slot" => @slot, "direction" => "write" }
    @entity.public_send(call["op"], call["select"].merge(ProjectNameUtilities::RAW_BODY => source),
      (ctrl || {}).merge("transfer" => transfer))
    @entity
  end

  # The body as it arrives, at constant memory: an Enumerable of chunks.
  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Enumerable]
  def stream(opts = nil, ctrl = nil)
    needed("stream").stream(call_of("read", opts), opts, ctrl)
  end

  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Enumerable]
  def open(opts = nil, ctrl = nil)
    needed("open").stream(call_of("read", opts), opts, ctrl)
  end

  # The body copied into an IO or a callable; answers the entity.
  # @param sink [IO, #call]
  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Object]
  def pipe(sink, opts = nil, ctrl = nil)
    needed("pipe").pipe(call_of("read", opts), sink, opts, ctrl)
  end

  # The body written to the caller's path; answers the entity.
  # @param path [String]
  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Object]
  def save(path, opts = nil, ctrl = nil)
    needed("save").save(call_of("read", opts), path, opts, ctrl)
  end

  # Under the server's name, once made safe; answers the entity.
  # @param dir [String]
  # @param opts [Hash, nil]
  # @param ctrl [Hash, nil]
  # @return [Object]
  def save_into(dir, opts = nil, ctrl = nil)
    needed("save_into").save_into(call_of("read", opts), dir, opts, ctrl)
  end

  # What the server said of the last completed transfer of this slot.
  # @return [Hash, nil]
  def info
    slot_known
    feature&.info(@entity, @slot)
  end

  # The resume token of this slot's last download kept partial, if any.
  # @return [String, nil]
  def token
    slot_known
    found = feature
    found.respond_to?(:token) ? found.token(@entity, @slot) : nil
  end

  private

  # @return [void]
  def slot_known
    return unless @def.nil?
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
    raise inactive(what) if found.nil?
    found
  end

  # @param way [String]
  # @param opts [Hash, nil]
  # @return [Hash]
  def call_of(way, opts = nil)
    slot = direction(way)
    op = slot[way]
    select = {}
    if way == "read" && op != "load"
      whole(op, opts)
      select = data_of(op, slot["omit"] || [], ProjectNameUtilities.binary_opt(opts, "args"))
    end
    select["$action"] = slot["action"] unless slot["action"].to_s.empty?
    { "entity" => @entity, "slot" => @slot, "op" => op, "select" => select, "direction" => way }
  end

  # The data of a read that sends some: the entity's match as it holds it, its
  # files among them, and over it what this one call adds.
  # @param op [String]
  # @param omit [Array<String>]
  # @param args [Object]
  # @return [Hash]
  def data_of(op, omit, args)
    added = ProjectNameUtilities.record(args)
    if added.nil? && !args.nil?
      raise ProjectNameError.new("The args option holds names with their values: the fields that " \
        "the operation \"#{op}\" takes.", code: "request_args_invalid")
    end
    held = ProjectNameUtilities.text_keys(@entity.instance_variable_get(:@_match)) || {}
    held.reject { |name, _| omit.include?(name) }.merge(added || {}).reject { |name, _| name == "$action" }
  end

  # Only a GET answers part of a file: any other read is asked for all of it.
  # @param op [String]
  # @param opts [Hash, nil]
  # @return [void]
  def whole(op, opts)
    given = ->(name) { ProjectNameUtilities.binary_opt(opts, name) }
    [["binary_range_invalid", "range", !given.call("range").nil?],
     ["binary_resume_invalid", "resume token", !given.call("resume").nil?],
     ["binary_resume_invalid", "keepPartial", given.call("keepPartial") == true]].each do |code, what, asked|
      next unless asked
      raise ProjectNameError.new("The binary slot \"#{@slot}\" of entity \"#{@entity.get_name}\" takes " \
        "no #{what}: its operation \"#{op}\" reads the file in one piece.", code: code)
    end
  end

  # @param way [String]
  # @return [Hash]
  def direction(way)
    if @def.nil?
      raise ProjectNameError.new("Entity \"#{@entity.get_name}\" has no binary slot \"#{@slot}\".",
        code: "binary_slot_unknown")
    end
    if @def[way].nil?
      raise ProjectNameError.new("The binary slot \"#{@slot}\" of entity \"#{@entity.get_name}\" " \
        "cannot be #{way == 'read' ? 'read' : 'written'}.", code: "binary_slot_direction")
    end
    @def
  end

  # @param what [String]
  # @return [ProjectNameError]
  def inactive(what)
    ProjectNameError.new("The binary slot \"#{@slot}\" of entity \"#{@entity.get_name}\" cannot " \
      "#{what} without the binary feature; in core it answers bytes and put.",
      code: "binary_feature_inactive")
  end
end
