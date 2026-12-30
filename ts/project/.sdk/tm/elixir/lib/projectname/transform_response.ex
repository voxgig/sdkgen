# ProjectName SDK utility: transform_response

defmodule ProjectName.TransformResponse do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.Utility

  @spec transform_response_impl(Utility.vmap()) :: term()
  def transform_response_impl(ctx) do
    spec = S.getprop(ctx, "spec")
    result = S.getprop(ctx, "result")
    point = S.getprop(ctx, "point")
    if spec != nil, do: S.setprop(spec, "step", "resform")

    if S.getprop(result, "ok") == true and ProjectName.ResultBody.event_record?(ctx) do
      S.setprop(result, "resdata", S.getprop(result, "body"))
      S.getprop(result, "body")
    else
      transformed(result, point)
    end
  end

  defp transformed(result, point) do
    if result == nil or S.getprop(result, "ok") != true do
      nil
    else
      transform = H.to_map(S.getprop(point, "transform"))

      if transform == nil do
        nil
      else
        resform = S.getprop(transform, "res")

        if resform == nil do
          nil
        else
          answer =
            S.jm([
              "ok", S.getprop(result, "ok"),
              "status", S.getprop(result, "status"),
              "statusText", S.getprop(result, "status_text"),
              "headers", S.getprop(result, "headers"),
              "body", S.getprop(result, "body"),
              "err", S.getprop(result, "err"),
              "resdata", S.getprop(result, "resdata"),
              "resmatch", S.getprop(result, "resmatch")
            ])

          path = ProjectName.TransformRequest.form_path(resform)
          resdata = if path == nil, do: S.transform(answer, resform), else: S.getpath(answer, path)

          S.setprop(result, "resdata", resdata)
          resdata
        end
      end
    end
  end
end
