# ProjectName SDK binary feature, digest plugin: SHA-256 and SHA-512, fed
# chunk by chunk and read once as base64. MD5 is not one.

defmodule ProjectName.Feature.Binary.Plugin.Digest do
  @algorithms %{"sha-256" => :sha256, "sha-512" => :sha512}

  def plugin, do: %{name: "digest", hasher: &hasher/1}

  def hasher(algorithm) do
    %{
      state: :crypto.hash_init(Map.fetch!(@algorithms, algorithm)),
      update: fn h, chunk -> %{h | state: :crypto.hash_update(h.state, chunk)} end,
      final: fn h -> Base.encode64(:crypto.hash_final(h.state)) end
    }
  end
end
