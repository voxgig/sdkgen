# ProjectName SDK utility: op_key
require_relative 'struct/voxgig_struct'
module ProjectNameUtilities
  # The custom action a call names: `$action` in its own request argument,
  # never in a response.
  # @param ctx [ProjectNameContext]
  # @return [String, nil]
  def self.op_action(ctx)
    op = ctx&.op
    req = op && op.input == "data" ? ctx.reqdata : ctx&.reqmatch
    action = req.is_a?(Hash) ? ProjectNameStruct.getprop(req, "$action") : nil
    action.is_a?(String) && !action.empty? ? action : nil
  end

  # @param ctx [ProjectNameContext]
  # @return [Hash] the operation's "op" and "action"
  def self.op_called(ctx)
    { "op" => op_key_part(ctx&.op&.name) || "_", "action" => op_action(ctx) }
  end

  # A file that a link moves is filed as its slot's own operation.
  # @param ctx [ProjectNameContext]
  # @return [Hash]
  def self.op_filed(ctx)
    transfer = ctx.respond_to?(:transfer) ? ctx.transfer : nil
    filed = transfer.is_a?(Hash) ? transfer["filed"] : nil
    op = filed.is_a?(Hash) ? op_key_part(filed["op"]) : nil
    op.nil? ? op_called(ctx) : { "op" => op, "action" => op_key_part(filed["action"]) }
  end

  # @param ctx [ProjectNameContext]
  # @return [Array<Hash>]
  def self.ops_held(ctx)
    [op_called(ctx), op_filed(ctx)]
  end

  # The keys an operation is looked up and filed by, most specific first:
  # `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
  # @param ctx [ProjectNameContext]
  # @param filed [Hash]
  # @return [Array<String>]
  def self.op_keys(ctx, filed = op_called(ctx))
    entity = op_key_part(ctx&.op&.entity)
    if entity.nil? && ctx&.entity.respond_to?(:get_name)
      entity = op_key_part(ctx.entity.get_name)
    end
    op, action = filed.values_at("op", "action")
    base = "#{entity || '_'}.#{op}"
    action.nil? ? [base, op, "*"] : ["#{base}:#{action}", base, op, "*"]
  end

  # The key a call is filed under where a consumer reads it: the first key,
  # with the action cleaned as the `action` field of a record, so a
  # sensitive key name masks it as well as a registered value.
  # @param ctx [ProjectNameContext]
  # @return [String]
  def self.op_file_key(ctx)
    filed = op_filed(ctx)
    keys = op_keys(ctx, filed)
    action = filed["action"]
    return keys[0] if action.nil?
    clean = ctx.utility.respond_to?(:clean) ? ctx.utility.clean : nil
    out = clean.respond_to?(:call) ? clean.call(ctx, { "action" => action }) : nil
    cleaned = out.is_a?(Hash) ? out["action"] : nil
    "#{keys[1]}:#{cleaned.is_a?(String) ? cleaned : action}"
  end

  # @param val [Object]
  # @return [String, nil]
  def self.op_key_part(val)
    val.is_a?(String) && !val.empty? ? val : nil
  end
end
