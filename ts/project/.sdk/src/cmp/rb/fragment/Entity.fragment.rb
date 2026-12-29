# ProjectName SDK EntityName entity

require_relative '../utility/struct/voxgig_struct'
require_relative '../core/helpers'
# #BinaryRequire

module ProjectName
  class EntyClass
    # `active` is the one entity option; any other member of the accessor's
    # argument starts the match, so `client.Moon({ "planet_id" => ... })` names the parent.
    def initialize(client, entarg = nil)
      entopts = {}
      match = {}
      (ProjectNameUtilities.held_map(entarg) || {}).each do |k, v|
        if "active" == k.to_s
          entopts["active"] = v
        else
          match[k] = v
        end
      end
      if entopts["active"].nil?
        entopts["active"] = true
      elsif entopts["active"] == false
        # keep false
      else
        entopts["active"] = true
      end

      @_name = "entityname"
      @_client = client
      # The client's own utility, as every context of the client holds it.
      @_utility = client.get_root_ctx.utility
      @_entopts = entopts
      @_data = {}
      @_deleted = false
      @_match = ProjectNameHelpers.to_map(ProjectNameStruct.clone(match)) || {}

      @_entctx = @_utility.make_context.call({
        "entity" => self,
        "entopts" => entopts,
      }, client.get_root_ctx)

      @_utility.feature_hook.call(@_entctx, "PostConstructEntity")
    end

    def get_name
      @_name
    end

    def get_client
      @_client
    end

    # #BinarySlot

    # #SessionDriver

    # The entity serialises and prints as its data (clean honours `to_h`),
    # never as the client it holds or the match it absorbed: a query
    # credential comes back in resmatch.
    def to_h
      ProjectNameStruct.clone(ProjectNameUtilities.held_map(@_data) || {})
    end

    def to_s
      "EntityName " + ProjectNameStruct.jsonify(@_data)
    end

    def inspect
      to_s
    end

    # Every operation resolves to the entity; a remove additionally marks it
    # deleted. The instance KEEPS the data it held — a caller can still read
    # what was deleted — but it is no longer a live record.
    def mark_deleted
      @_deleted = true
    end

    def deleted
      true == @_deleted
    end


    def make
      opts = @_entopts.dup
      EntyClass.new(@_client, opts)
    end

    def data_set(args)
      stray = ProjectNameUtilities.source_at(args, "", 0, [])
      unless stray.nil?
        raise ProjectNameError.new("A binary source was passed to data() in \"#{stray}\": a record never " \
          "holds one. Send it with the operation that declares the field, or with " \
          "entity.binary(slot).put.", code: "binary_source_refused")
      end
      unless args.nil?
        @_data = ProjectNameStruct.clone(args)
        @_utility.feature_hook.call(@_entctx, "SetData")
      end
    end

    # @return [EntityName, Hash] the current EntityName data
    def data_get
      @_utility.feature_hook.call(@_entctx, "GetData")
      ProjectNameStruct.clone(@_data)
    end

    def match_set(args)
      if args
        @_match = ProjectNameStruct.clone(ProjectNameUtilities.held_map(args) || {})
        @_utility.feature_hook.call(@_entctx, "SetMatch")
      end
    end

    # @return [Hash] the current match filter (EntityName fields, and path parameters of its routes)
    def match_get
      @_utility.feature_hook.call(@_entctx, "GetMatch")
      ProjectNameStruct.clone(@_match)
    end

    # Run `action` through the full pipeline and return an Enumerator
    # over result items, so the `streaming` feature's incremental output, when
    # that feature is active, is reachable from a generated entity (a normal op
    # call materialises the whole result). `callopts` parameterises the call:
    #   - inbound (download): the Enumerator yields items/chunks (from the
    #     streaming feature when active, else the materialised items);
    #   - `ctrl` (pipeline control) and `signal` (cancellation) honoured.
    def stream(action, args = nil, callopts = nil)
      utility = @_utility
      callopts = ProjectNameUtilities.text_keys(callopts || {})
      signal = callopts["signal"]

      ctrl = callopts["ctrl"].is_a?(Hash) ? callopts["ctrl"].dup : {}
      ctrl["stream"] = callopts

      ctxmap = {
        "opname" => action,
        "ctrl" => ctrl,
        "match" => @_match,
        "data" => @_data,
      }
      args.each { |k, v| ctxmap[k.to_s] = v } if args.is_a?(Hash)

      ctx = utility.make_context.call(ctxmap, @_entctx)

      aborted = lambda do
        return false if signal.nil?
        return !!signal.call if signal.respond_to?(:call)
        return !!signal.aborted if signal.respond_to?(:aborted)
        false
      end

      # The pipeline runs as the caller iterates, so its errors leave through
      # the same catch path as an operation's. The caller's block runs on this
      # stack too, and what it raises is left alone.
      Enumerator.new do |yielder|
        inblock = false
        give = lambda do |item|
          inblock = true
          yielder << item
          inblock = false
        end
        predone = false
        begin
          catch(:stream_stop) do
            failed = _stream_steps(ctx)
            if failed.nil?
              predone = true
              utility.feature_hook.call(ctx, "PreDone")
            end
            result = ctx.result

            # Inbound: prefer the streaming feature's incremental Enumerator;
            # else fall back to the materialised items so stream always yields.
            stream_enum = failed.nil? && result ? result.stream : nil
            if stream_enum
              # done does not run on this path, so its record is cleaned here.
              utility.clean_explain.call(ctx)
              stream_enum.each do |item|
                throw :stream_stop if aborted.call
                give.call(item)
              end
            else
              # A failed step leaves through make_error, as an operation's does.
              data = failed.nil? ? utility.done.call(ctx) : utility.make_error.call(ctx, failed)
              items = data.is_a?(Array) ? data : (data.nil? ? [] : [data])
              items.each do |item|
                throw :stream_stop if aborted.call
                give.call(item)
              end
            end
          end
        rescue StandardError => operr
          raise if inblock
          ctx.ctrl.err = operr

          # What a hook raises here must not escape the cleaning below.
          begin
            utility.feature_hook.call(ctx, "PreUnexpected") unless ctx.unexpected_fired
          rescue StandardError => hookerr
            operr = hookerr
            ctx.ctrl.err = operr
          end

          e = _unexpected(ctx, operr)
          raise e, cause: nil unless e.nil?
        ensure
          _late_done(ctx) unless predone
        end
      end
    end

    # The steps before PreDone, with their hooks; the first that fails hands
    # back its error.
    private def _stream_steps(ctx)
      utility = @_utility

      utility.feature_hook.call(ctx, "PrePoint")
      point, err = utility.make_point.call(ctx)
      ctx.out["point"] = point
      return err if err

      utility.feature_hook.call(ctx, "PreSpec")
      spec, err = utility.make_spec.call(ctx)
      ctx.out["spec"] = spec
      return err if err

      utility.feature_hook.call(ctx, "PreRequest")
      resp, err = utility.make_request.call(ctx)
      ctx.out["request"] = resp
      return err if err

      utility.feature_hook.call(ctx, "PreResponse")
      resp2, err = utility.make_response.call(ctx)
      ctx.out["response"] = resp2
      return err if err

      utility.feature_hook.call(ctx, "PreResult")
      result, err = utility.make_result.call(ctx)
      ctx.out["result"] = result
      return err if err

      nil
    end

    # #LoadOp

    # #ListOp

    # #CreateOp

    # #UpdateOp

    # #PatchOp

    # #RemoveOp

    private

    def _run_op(ctx, &post_done)
      utility = @_utility
      predone = false

      begin
        # #PrePoint-Hook

        point, err = utility.make_point.call(ctx)
        ctx.out["point"] = point
        return utility.make_error.call(ctx, err) if err

        # #PreSpec-Hook

        spec, err = utility.make_spec.call(ctx)
        ctx.out["spec"] = spec
        return utility.make_error.call(ctx, err) if err

        # #PreRequest-Hook

        resp, err = utility.make_request.call(ctx)
        ctx.out["request"] = resp
        return utility.make_error.call(ctx, err) if err

        # #PreResponse-Hook

        resp2, err = utility.make_response.call(ctx)
        ctx.out["response"] = resp2
        return utility.make_error.call(ctx, err) if err

        # #PreResult-Hook

        result, err = utility.make_result.call(ctx)
        ctx.out["result"] = result
        return utility.make_error.call(ctx, err) if err

        predone = true
        # #PreDone-Hook

        post_done.call

        out = utility.done.call(ctx)

      # An operation resolves to the ENTITY, not the raw data. Entities are
      # stateful: post_done has just absorbed resdata/resmatch into this
      # instance, and the caller reaches the record through data(). Two
      # structural exceptions: `list` resolves to the ARRAY of entity
      # instances make_result built, and a failed op with throwing disabled
      # hands back the error payload unchanged. A remove additionally marks
      # the entity deleted; it KEEPS its data, so a caller can still read
      # what was removed.
        opname = ctx.op&.name

        if ctx.result && ctx.result.ok && opname != "list"
          mark_deleted if opname == "remove"
          return self
        end

        out
      rescue StandardError => operr
        ctx.ctrl.err = operr

        # What a hook raises here must not escape the cleaning below.
        begin
          # Once per operation: make_error fires it for its own error.
          unless ctx.unexpected_fired
            # #PreUnexpected-Hook
          end
        rescue StandardError => hookerr
          operr = hookerr
          ctx.ctrl.err = operr
        end

        e = _unexpected(ctx, operr)
        # Not a cause: the raw error would print beneath the cleaned one.
        raise e, cause: nil unless e.nil?
        nil
      ensure
        # A refusal, a failed step or a raise left before PreDone.
        _late_done(ctx) unless predone
      end
    end

    # PreDone on an exit that left before it. What the hook raises leaves
    # cleaned, in place of the error already on its way out.
    def _late_done(ctx)
      @_utility.feature_hook.call(ctx, "PreDone")
    rescue StandardError => hookerr
      ctx.ctrl.err = hookerr
      e = _unexpected(ctx, hookerr)
      raise e, cause: nil unless e.nil?
    end

    # An exception the pipeline did not build still leaves through the
    # caller: it is cleaned, and so is the explain record it interrupted.
    # Answers nil when throwing is disabled, as the pipeline's own errors do.
    def _unexpected(ctx, err)
      clean = @_utility.clean
      if ctx.ctrl.explain.is_a?(Hash)
        @_utility.clean_explain.call(ctx)
        cleanerr = clean.call(ctx, { "message" => err.message.to_s, "class" => err.class.name })
        if ctx.ctrl.explain["err"].nil?
          ctx.ctrl.explain["err"] = cleanerr
        elsif ctx.ctrl.explain["err"]["message"] != cleanerr["message"]
          ctx.ctrl.explain["unexpected"] = cleanerr
        end
      end
      return nil if ctx.ctrl.throw_err == false
      clean.call(ctx, err)
    end
  end
end
