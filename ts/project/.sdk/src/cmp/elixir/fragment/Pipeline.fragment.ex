# ProjectName SDK operation pipeline
#
# run_op drives one operation through the stages, firing feature hooks
# between them (the generator replaces each marker line with a
# Utility.feature_hook/2 call). An early error is delivered
# through make_error, which either raises the SDK error (default) — caught
# by the rescue clause so PreUnexpected still fires — or returns bare
# resdata when throw_err is disabled, delivered via the :sdk_ret throw.

defmodule ProjectName.Pipeline do
  alias Voxgig.Struct, as: S
  alias ProjectName.Utility

  # Elixir alone keeps a struct heap, and nothing collects it: every call
  # runs in a struct scope (Voxgig.Struct.scope/1), which frees the rows it
  # allocated that neither its result nor its writes into older nodes reach.
  # A stream read after the call is reached through what it captures. The
  # process key turns this off, as the heap test's control.
  def scoped(fun) do
    if Process.get({__MODULE__, :unscoped}) == true, do: fun.(), else: S.scope(fun)
  end

  def run_op(ctx, post_done) do
    out = S.getprop(ctx, "out")

    try do
      # #PrePoint-Hook

      {point, err} = Utility.make_point(ctx)
      S.setprop(out, "point", point)
      if err != nil, do: throw({:sdk_ret, Utility.make_error(ctx, err)})

      # #PreSpec-Hook

      {spec, err} = Utility.make_spec(ctx)
      S.setprop(out, "spec", spec)
      if err != nil, do: throw({:sdk_ret, Utility.make_error(ctx, err)})

      # #PreRequest-Hook

      {req, err} = Utility.make_request(ctx)
      S.setprop(out, "request", req)
      if err != nil, do: throw({:sdk_ret, Utility.make_error(ctx, err)})

      # #PreResponse-Hook

      {resp, err} = Utility.make_response(ctx)
      S.setprop(out, "response", resp)
      if err != nil, do: throw({:sdk_ret, Utility.make_error(ctx, err)})

      # #PreResult-Hook

      {result, err} = Utility.make_result(ctx)
      S.setprop(out, "result", result)
      if err != nil, do: throw({:sdk_ret, Utility.make_error(ctx, err)})

      S.setprop(ctx, "done_fired", true)
      # #PreDone-Hook

      post_done.()

      Utility.done(ctx)
    rescue
      e -> unexpected(ctx, e, __STACKTRACE__)
    catch
      {:sdk_ret, v} -> v
    after
      # A refusal, a failed step or a raise left before PreDone.
      if S.getprop(ctx, "done_fired") != true do
        late_done(ctx)
      end
    end
  end

  # PreDone on an exit that left before it. What the hook raises leaves
  # cleaned, in place of the error already on its way out.
  defp late_done(ctx) do
    Utility.feature_hook(ctx, "PreDone")
  rescue
    e ->
      if S.getprop(S.getprop(ctx, "ctrl"), "throw_err") != false do
        reraise(Utility.clean_exception(ctx, e), __STACKTRACE__)
      end
  end

  # The catch path every entity call leaves through: an error a hook raised
  # never passed through make_error. Nil when the caller switched throwing off.
  def unexpected(ctx, e, st) do
    # What a hook raises here must not escape the cleaning below.
    {e, st} =
      try do
        # Once per operation: make_error fires it for its own error.
        if S.getprop(ctx, "unexpected_fired") != true do
          # #PreUnexpected-Hook
        end

        {e, st}
      rescue
        hookerr -> {hookerr, __STACKTRACE__}
      end

    Utility.clean_explain(ctx)

    if S.getprop(S.getprop(ctx, "ctrl"), "throw_err") == false do
      nil
    else
      reraise(Utility.clean_exception(ctx, e), st)
    end
  end
end
