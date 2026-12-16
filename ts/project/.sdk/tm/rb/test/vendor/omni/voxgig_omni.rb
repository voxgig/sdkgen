# VENDORED: @voxgig/omni sdk-20261216-1154-0 (ruby/lib/voxgig_omni.rb)
# Source: https://github.com/voxgig/omni @ f9c0720177a8c52ee5316ea1f1afca81b2d2e097  [tag: sdk-20261216-1154-0]
# License: MIT (c) voxgig - see repository LICENSE. Do not edit: resync from upstream.
# voxgig_omni - shared multi-language test runner.

require_relative 'util'
require_relative 'runner'

module VoxgigOmni
  module_function

  def make_runner(specref, provider = nil)
    Runner.make_runner(specref, provider)
  end
end
