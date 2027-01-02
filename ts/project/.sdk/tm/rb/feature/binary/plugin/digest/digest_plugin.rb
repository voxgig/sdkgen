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

# A hash that an upload in parts states, by its name in the model. SHA-1 and MD5
# are for an API that asks for one, and verify no file.
class ProjectNameBinaryChecksum
  HASHES = {
    "md5" => Digest::MD5, "sha1" => Digest::SHA1, "sha256" => Digest::SHA256, "sha512" => Digest::SHA512,
  }.freeze

  def initialize(name)
    @hash = HASHES.fetch(name).new
  end

  def update(chunk)
    @hash.update(chunk)
  end

  def digest(hex = false)
    hex ? @hash.hexdigest : @hash.base64digest
  end
end

ProjectNameBinaryDigestPlugin = {
  "name" => "digest",
  "hasher" => ->(algorithm) { ProjectNameBinaryHasher.new(algorithm) },
  "checksum" => ->(name) { ProjectNameBinaryChecksum.new(name) },
}.freeze
