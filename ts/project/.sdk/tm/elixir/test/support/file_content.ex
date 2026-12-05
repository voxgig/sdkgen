# The content a file flow's steps move, by the rule apidef writes beside
# each step's size and seed: k = (seed + 7 * floor(i / 2)) mod n; bytes use
# n = 256 and byte k; text uses n = 96 and character 32 + k, or a line feed
# where k = 95.

defmodule ProjectName.FileContent do
  def content(kind, size, seed) do
    n = if kind == "text", do: 96, else: 256

    for i <- 0..(size - 1)//1, into: <<>> do
      k = rem(seed + 7 * div(i, 2), n)

      cond do
        kind != "text" -> <<k>>
        k == 95 -> "\n"
        true -> <<32 + k>>
      end
    end
  end
end
