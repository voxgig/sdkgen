# ProjectName SDK binary feature: digest plugin
require 'digest'

# A hash fed chunk by chunk, read once as base64. MD5 is not one.
class ProjectNameBinaryHasher
  def initialize(algorithm)
    @hash = algorithm == "sha-512" ? Digest::SHA512.new : Digest::SHA256.new
  end

  def update(chunk)
    @hash.update(chunk)
  end

  def digest
    [@hash.digest].pack("m0")
  end
end

ProjectNameBinaryDigestPlugin = {
  "name" => "digest",
  "hasher" => ->(algorithm) { ProjectNameBinaryHasher.new(algorithm) },
}.freeze
