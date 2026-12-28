# ProjectName SDK utility: prepare_query
require_relative 'struct/voxgig_struct'
require_relative 'param'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [Hash]
  PrepareQuery = ->(ctx) {
    point = ctx.point
    reqmatch = ctx.reqmatch || {}
    params = []
    if point
      p = ProjectNameStruct.getprop(point, "params")
      params = p.dup if p.is_a?(Array)
      # A path parameter travels in the path. The generated config lists them
      # as args.params, which prepare_params reads; params is the older list.
      pl = ProjectNameStruct.getpath(point, "args.params")
      if pl.is_a?(Array)
        pl.each do |pd|
          name = ProjectNameStruct.getprop(pd, "name")
          params << name if name.is_a?(String)
        end
      end
      # A header or cookie parameter travels in the headers, which prepare_headers
      # fills, and a field the point's body declares travels in the body, which
      # prepare_body fills, unless a query parameter shares its name: then both
      # are sent.
      ql = ProjectNameStruct.getpath(point, "args.query")
      declared = ql.is_a?(Array) ? ql.map { |qd| ProjectNameStruct.getprop(qd, "name") } : []
      [ProjectNameStruct.getpath(point, "args.header"), ProjectNameStruct.getpath(point, "args.cookie")].each do |hl|
        next unless hl.is_a?(Array)
        hl.each do |hd|
          name = ProjectNameStruct.getprop(hd, "name")
          params << name if name.is_a?(String) && !declared.include?(name)
        end
      end
      fields = ProjectNameStruct.getprop(point, "fields")
      if fields.is_a?(Array)
        fields.each { |name| params << name if name.is_a?(String) && !declared.include?(name) }
      end
    end
    # A query parameter travels under the name the definition gives it, its
    # orig, which the model may have renamed for the caller.
    wire = {}
    if point
      ql = ProjectNameStruct.getpath(point, "args.query")
      if ql.is_a?(Array)
        ql.each do |qd|
          name = ProjectNameStruct.getprop(qd, "name")
          orig = ProjectNameStruct.getprop(qd, "orig")
          wire[name] = orig if name.is_a?(String) && orig.is_a?(String) && !orig.empty?
        end
      end
    end
    out = {}
    items = ProjectNameStruct.items(reqmatch)
    if items
      items.each do |item|
        key, val = item[0], item[1]
        out[wire.fetch(key, key)] = val if !val.nil? && key.is_a?(String) && key != "$action" && !params.include?(key)
      end
    end
    # A create or update passes its query arguments in its data, and the
    # client's params option gives one the call does not.
    ProjectNameUtilities.call_args(ctx, "query").each do |name, orig, val|
      next if params.include?(name)
      val = ProjectNameUtilities.param_default(ctx, name, orig) if val.nil? && out[orig].nil?
      out[orig] = val unless val.nil?
    end
    out
  }
end
