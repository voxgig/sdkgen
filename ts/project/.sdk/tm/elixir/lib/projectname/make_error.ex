# ProjectName SDK utility: make_error

defmodule ProjectName.MakeError do
  alias Voxgig.Struct, as: S
  alias ProjectName.{Clean, Context, Operation, Result, Utility}

  @spec make_error_impl(Utility.vmap() | nil, term()) :: term()
  def make_error_impl(ctx, err) do
    ctx = if ctx == nil, do: Context.new(nil, nil), else: ctx
    op = S.getprop(ctx, "op") || Operation.new(nil)
    opname0 = S.getprop(op, "name")
    opname = if opname0 == "" or opname0 == "_" or opname0 == nil, do: "unknown operation", else: opname0

    result = S.getprop(ctx, "result") || Result.new(nil)
    S.setprop(result, "ok", false)

    err = if err == nil, do: S.getprop(result, "err"), else: err
    err = if err == nil, do: Context.make_error(ctx, "unknown", "unknown error"), else: err

    errmsg =
      cond do
        match?(%ProjectName.Error{}, err) -> err.msg
        is_exception(err) -> Exception.message(err)
        # S.ismap, not is_map: a struct value is a {:vmap, id} TUPLE, so
        # is_map/1 is false for every heap map and this branch could never
        # fire for one. And the neutral contract spells it "message" — "msg"
        # is this port's own internal name. Between them, an error map reached
        # the stringify fallback and the SDK reported
        # "foo: {message:zed}" where every other target reports "foo: zed".
        S.ismap(err) ->
          m = S.getprop(err, "message") || S.getprop(err, "msg")
          if is_binary(m) and m != "", do: m, else: "unknown error"

        is_map(err) and not is_struct(err) and S.getprop(err, "msg") != nil -> S.getprop(err, "msg")
        is_binary(err) -> err
        true -> S.stringify(err)
      end

    msg = "ProjectNameSDK: " <> opname <> ": " <> (errmsg || "")
    msg = Utility.clean(ctx, msg)

    S.setprop(result, "err", nil)
    spec = S.getprop(ctx, "spec")

    Clean.clean_explain(ctx)
    ctrl = S.getprop(ctx, "ctrl")
    explain = S.getprop(ctrl, "explain")
    if explain != nil, do: S.setprop(explain, "err", S.jm(["message", msg]))

    # Cleaned COPIES of the result and spec, never the live nodes; the ctx
    # stays on the struct for a debugger and out of its Inspect form.
    sdk_err = %ProjectName.Error{
      code: "",
      msg: msg,
      sdk: "ProjectName",
      ctx: ctx,
      result: Utility.clean(ctx, result),
      spec: Utility.clean(ctx, spec)
    }

    # A hook's own error supplies the code as well as the message.
    sdk_err =
      if match?(%ProjectName.Error{}, err) do
        %{sdk_err | code: if(is_binary(err.code), do: Utility.clean(ctx, err.code), else: err.code),
          timeout: err.timeout, cause: err.cause,
          resume: if(err.resume == nil, do: nil, else: ProjectName.Transfer.plain(Utility.clean(ctx, err.resume)))}
      else
        sdk_err
      end

    S.setprop(ctrl, "err", sdk_err)

    # Fire PreUnexpected so features hooked on it close/record error paths that
    # never reach PreDone (e.g. a PrePoint short-circuit). Fires after ctrl.err
    # is set so hooks can read the error; features guard against
    # double-recording when PreDone already fired.
    if S.getprop(ctx, "utility") != nil do
      S.setprop(ctx, "unexpected_fired", true)
      Utility.feature_hook(ctx, "PreUnexpected")
    end

    if S.getprop(ctrl, "throw_err") == false do
      S.getprop(result, "resdata")
    else
      raise sdk_err
    end
  end
end
