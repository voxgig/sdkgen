# The content rule a file flow's steps share with apidef, which pins the same
# rows in its own content fixture: bytes as hex, text as a JSON string.

defmodule ProjectName.FileContentTest do
  use ExUnit.Case, async: true

  alias ProjectName.FileContent

  @rows [
    {"bytes", 8, 0, "000007070e0e1515"},
    {"bytes", 6, 250, "fafa01010808"},
    {"bytes", 1, 9, "09"},
    {"bytes", 0, 3, ""},
    {"text", 6, 0, ~S("  ''..")},
    {"text", 4, 94, ~S("~~%%")},
    {"text", 3, 95, ~S("\n\n&")}
  ]

  for {kind, size, seed, expected} <- @rows do
    test "#{kind} #{size} #{seed}" do
      got = FileContent.content(unquote(kind), unquote(size), unquote(seed))

      assert unquote(expected) ==
               if(unquote(kind) == "bytes", do: Base.encode16(got, case: :lower), else: Voxgig.Struct.jsonify(got))
    end
  end

  test "a full write holds each pair the rule promises" do
    bytes = FileContent.content("bytes", 512, 1)
    for pair <- [<<0, 0>>, <<255, 255>>, "\r\r", "\n\n", ~S(""), "--"], do: assert(:binary.match(bytes, pair) != :nomatch)
    text = FileContent.content("text", 192, 1)
    for pair <- ["\n\n", ~S(""), "--"], do: assert(String.contains?(text, pair), inspect(pair))
  end
end
