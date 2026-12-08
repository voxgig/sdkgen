# ProjectName SDK utility: result_basic

defmodule ProjectName.ResultBasic do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Utility}

  @spec result_basic_impl(Utility.vmap()) :: Utility.vmap() | nil
  def result_basic_impl(ctx) do
    response = S.getprop(ctx, "response")
    result = S.getprop(ctx, "result")

    if result != nil and response != nil do
      status = S.getprop(response, "status")
      S.setprop(result, "status", status)
      S.setprop(result, "status_text", S.getprop(response, "status_text"))

      cond do
        is_integer(status) and status >= 400 ->
          msg =
            "request: " <> Integer.to_string(status) <> ": " <> H.or_(S.getprop(result, "status_text"), "") <>
              credential_hint(ctx, status)

          re = S.getprop(result, "err")

          if re != nil do
            prevmsg = err_msg(re)
            S.setprop(result, "err", Context.make_error(ctx, "request_status", prevmsg <> ": " <> msg))
          else
            S.setprop(result, "err", Context.make_error(ctx, "request_status", msg))
          end

        S.getprop(response, "err") != nil ->
          S.setprop(result, "err", S.getprop(response, "err"))

        true ->
          :ok
      end
    end

    result
  end

  # A 401 or 403 to a request the auth step marked as sent without a
  # credential says so, and names the options that set one. No mark, no hint.
  defp credential_hint(ctx, status) do
    mark = S.getprop(S.getprop(ctx, "out"), "credential")
    needs = S.getprop(mark, "needs")
    count = if S.islist(needs), do: S.size(needs), else: 0
    names = if count > 0, do: Enum.map(0..(count - 1), &S.getelem(needs, &1)), else: []

    cond do
      status not in [401, 403] or S.getprop(mark, "sent") != false or names == [] ->
        ""

      S.getprop(mark, "off") == true ->
        ": no credential was sent: auth is switched off for this client"

      true ->
        ": no credential was sent: set the " <> Enum.join(names, " and ") <> " option" <>
          if(count > 1, do: "s", else: "") <> " to send one"
    end
  end

  def err_msg(e) do
    cond do
      match?(%ProjectName.Error{}, e) -> e.msg
      is_exception(e) -> Exception.message(e)
      is_binary(e) -> e
      true -> S.stringify(e)
    end
  end
end
