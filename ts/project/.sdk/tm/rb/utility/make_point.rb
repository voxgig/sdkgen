# ProjectName SDK utility: make_point
require_relative 'struct/voxgig_struct'
require_relative '../core/helpers'
require_relative '../core/error'
require_relative 'param'
require_relative 'prepare_method'
require_relative 'op_key'
require_relative 'binary'
require_relative 'option'
module ProjectNameUtilities
  # The path parameters of a point that neither the call nor the entity gives
  # a value for, looked up as prepare_params looks them up.
  # @param ctx [ProjectNameContext]
  # @param point [Hash]
  # @return [Array<String>]
  def self.unfilled_params(ctx, point)
    parts = ProjectNameStruct.getprop(point, "parts")
    return [] unless parts.is_a?(Array)
    parts.each_with_object([]) do |part, missing|
      found = part.to_s.match(/\A\{([^{}\/]+)\}\z/)
      missing << found[1] if found && param_value(ctx, point, found[1]).nil?
    end
  end

  # A handle's call chooses only among the points that move its file.
  # @param ctx [ProjectNameContext]
  # @return [Array<Hash>]
  def self.eligible(ctx)
    transfer = through_handle?(ctx) ? ctx.ctrl.transfer : {}
    return ctx.op.points if transfer["direction"].nil? || !transfer["session"].nil?
    side = transfer["direction"] == "read" ? "response" : "body"
    ctx.op.points.select do |point|
      moved = ProjectNameStruct.getprop(point, side)
      ProjectNameStruct.getprop(moved, "kind") == "raw" && ProjectNameStruct.getprop(moved, "binary") == true
    end
  end

  # @param point [Hash]
  # @return [Array<String>]
  def self.path_params(point)
    params = ProjectNameStruct.getpath(point, "args.params")
    (params.is_a?(Array) ? params : []).map { |pd| ProjectNameStruct.getprop(pd, "name") }
      .select { |name| name.is_a?(String) }
  end

  # Whether the call or its entity holds a select.exist key of a point: one of
  # the point's path parameters wherever param() would find it, any other key
  # in the call's argument, the entity's selector or what a handle's call takes.
  # @return [Boolean]
  def self.point_key_present(ctx, reqselector, selector, point, key)
    return !param_value(ctx, point, key).nil? if path_params(point).include?(key)
    !ProjectNameStruct.getprop(reqselector, key).nil? || !ProjectNameStruct.getprop(selector, key).nil? ||
      %w[query header cookie].any? do |kind|
        declared_args(point, kind).any? do |arg|
          key == ProjectNameStruct.getprop(arg, "name") && !handle_arg(ctx, point, kind, arg).nil?
        end
      end
  end

  # Whether the call gives what another point asks for beyond all this one does.
  # @return [Boolean]
  def self.point_outdone(ctx, reqselector, point)
    others = ProjectNameStruct.getpath(point, "select.unless")
    return false unless others.is_a?(Array)
    others.any? { |names| names.all? { |name| point_key_present(ctx, reqselector, nil, point, name) } }
  end

  # How many of a point's path parameters the call's own argument names, under
  # the parameter's name or the point's alias for it.
  # @return [Integer]
  def self.point_named(reqselector, point)
    path_params(point).count do |name|
      akey = param_alias(point, name)
      !ProjectNameStruct.getprop(reqselector, name).nil? ||
        (akey && "" != akey && !ProjectNameStruct.getprop(reqselector, akey).nil?)
    end
  end

  # Once the point is known, a body of bytes it answers is refused and the
  # sources its binary fields carry are lifted out of the data.
  # @param ctx [ProjectNameContext]
  # @return [Array(Hash, nil), Array(nil, ProjectNameError)]
  MakePoint = ->(ctx) {
    point, err = ProjectNameUtilities::SelectPoint.call(ctx)
    return nil, err if err
    err = ProjectNameUtilities.bytes_refused(ctx) || ProjectNameUtilities.lift_sources(ctx)
    return nil, err if err
    return point, nil
  }

  # @param ctx [ProjectNameContext]
  # @return [Array(Hash, nil), Array(nil, ProjectNameError)]
  SelectPoint = ->(ctx) {
    if ctx.out["point"]
      preset = ctx.out["point"]
      # A feature may short-circuit endpoint resolution by placing an error
      # in ctx.out["point"] (e.g. an rbac denial): surface it as the error
      # tuple slot so the operation fails before any network use.
      return nil, preset if preset.is_a?(ProjectNameError)
      ctx.point = preset
      return ctx.point, nil
    end

    op = ctx.op

    allow_op = ProjectNameUtilities.option(ctx, DERIVED["allowop"])
    unless ProjectNameUtilities.op_keys(ctx).any? { |key| ProjectNameUtilities.allows(allow_op, key) }
      action = ProjectNameUtilities.op_action(ctx)
      return nil, ctx.make_error("point_op_allow",
        "Operation \"#{op.name}#{action.nil? ? '' : ':' + action}\" not allowed by SDK option " \
        "#{OPTION["allow.op"]["path"]} value: \"#{ProjectNameUtilities.listed(ProjectNameUtilities.option(ctx, OPTION["allow.op"]))}\"")
    end

    if op.points.empty?
      return nil, ctx.make_error("point_no_points",
        "Operation \"#{op.name}\" has no endpoint definitions.")
    end
    points = ProjectNameUtilities.eligible(ctx)

    reqselector = op.input == "data" ? ctx.reqdata : ctx.reqmatch
    selector = op.input == "data" ? ctx.data : ctx.match

    # A lone point still needs the call's action to agree with its own; the
    # selection below refuses a mismatch either way.
    if op.points.length == 1 &&
        ProjectNameStruct.getprop(reqselector, "$action") ==
          ProjectNameStruct.getprop(ProjectNameStruct.getprop(op.points[0], "select"), "$action")
      ctx.point = op.points[0]
    else
      # Of the points the call satisfies, the one whose path it names most
      # closely; the first of equals.
      point = nil
      best = -1
      points.each do |p|
        select_def = ProjectNameHelpers.to_map(ProjectNameStruct.getprop(p, "select"))
        found = true

        if selector && select_def
          exist = ProjectNameStruct.getprop(select_def, "exist")
          if exist.is_a?(Array)
            exist.each do |ek|
              unless ProjectNameUtilities.point_key_present(ctx, reqselector, selector, p, ek.to_s)
                found = false
                break
              end
            end
          end
        end

        if found
          req_action = ProjectNameStruct.getprop(reqselector, "$action")
          select_action = ProjectNameStruct.getprop(select_def, "$action")
          found = false if req_action != select_action
        end

        if found && !ProjectNameUtilities.point_outdone(ctx, reqselector, p)
          score = ProjectNameUtilities.point_named(reqselector, p)
          if best < score
            point = p
            best = score
          end
        end
      end
      matched = -1 < best

      # select.exist can list more than the params needed to pick a point, so
      # nothing matches — fall back to the entity's own route rather than
      # whichever point came last.
      unless matched
        # A request naming an action reaches here only because that action's
        # own point failed its exist test, so it is unbuildable whatever we
        # pick. Refuse it BEFORE choosing a fallback: the guard below
        # compares the chosen point's $action and would wave the request
        # through whenever the fallback lands on the action point itself.
        req_action = reqselector ? ProjectNameStruct.getprop(reqselector, "$action") : nil
        if req_action
          acting = points.select { |cand|
            req_action == ProjectNameStruct.getprop(ProjectNameStruct.getprop(cand, "select"), "$action")
          }
          if acting.empty?
            return nil, ctx.make_error("point_action_invalid",
              "Operation \"#{op.name}\" action \"#{ProjectNameStruct.stringify(req_action)}\" is not valid.")
          end
          missing = []
          acting.each do |cand|
            exist = ProjectNameStruct.getprop(ProjectNameStruct.getprop(cand, "select"), "exist")
            (exist.is_a?(Array) ? exist : []).each do |ek|
              key = ek.to_s
              next if ProjectNameUtilities.point_key_present(ctx, reqselector, selector, cand, key)
              missing << key unless missing.include?(key)
            end
          end
          return nil, ctx.make_error("point_no_match",
            "Operation \"#{op.name}\" action \"#{ProjectNameStruct.stringify(req_action)}\" has no " \
            "endpoint whose required fields are all given (missing: #{missing.join(', ')}).")
        end

        # A terminal parameter marks a record route (/boards/{id}); a
        # cross-reference ends in the relationship's name
        # (/posts/{id}/author). Failing that, the shallower path wins.
        parts_len = ->(p) {
          parts = ProjectNameStruct.getprop(p, "parts")
          parts.is_a?(Array) ? parts.length : 0
        }
        terminal_param = ->(p) {
          parts = ProjectNameStruct.getprop(p, "parts")
          parts.is_a?(Array) && parts.length > 0 && parts[-1].to_s.start_with?("{")
        }
        own_point = ->(points) {
          best = points[0]
          points.each do |p|
            if terminal_param.call(p) != terminal_param.call(best)
              best = p if terminal_param.call(p)
            elsif parts_len.call(p) < parts_len.call(best)
              best = p
            end
          end
          best
        }

        # A call without an action falls back to a point without one, as
        # generation does, and only to a route the call can fill.
        plain = points.select { |p|
          ProjectNameStruct.getprop(ProjectNameHelpers.to_map(ProjectNameStruct.getprop(p, "select")), "$action").nil?
        }
        if plain.empty?
          return nil, ctx.make_error("point_action_required",
            "Operation \"#{op.name}\" has only action endpoints; pass $action to choose one.")
        end

        fillable = plain.select { |p| ProjectNameUtilities.unfilled_params(ctx, p).empty? }

        if fillable.empty?
          missing = ProjectNameUtilities.unfilled_params(ctx, own_point.call(plain)).join(", ")
          return nil, ctx.make_error("point_no_match",
            "Operation \"#{op.name}\" has no endpoint whose path parameters are all given (missing: #{missing}).")
        end

        point = own_point.call(fillable)
      end

      if reqselector
        req_action = ProjectNameStruct.getprop(reqselector, "$action")
        if req_action && point
          point_select = ProjectNameHelpers.to_map(ProjectNameStruct.getprop(point, "select"))
          point_action = ProjectNameStruct.getprop(point_select, "$action")
          if req_action != point_action
            return nil, ctx.make_error("point_action_invalid",
              "Operation \"#{op.name}\" action \"#{ProjectNameStruct.stringify(req_action)}\" is not valid.")
          end
        end
      end

      ctx.point = point
    end

    return ctx.point, nil
  }
end
