# ProjectName SDK construction test
#
# make_options over a config that declares a credential and two servers: a
# client without the credential is refused unless exempt, and a server is
# chosen by name.

require "minitest/autorun"
require_relative "../ProjectName_sdk"

class ConstructionTest < Minitest::Test
  CONFIG = {
    "main" => { "name" => "Probe" },
    "options" => {
      "base" => "https://{region}.api.example.test",
      "server" => { "region" => "eu" },
    },
    "servers" => [
      { "name" => "production", "url" => "https://{region}.api.example.test",
        "variables" => { "region" => "eu" } },
      { "name" => "sandbox", "url" => "https://sandbox.example.test" },
    ],
    "credential" => ["apikey", "secret"],
  }.freeze

  def construct(options)
    client = ProjectNameSDK.test(nil, nil)
    utility = client.get_utility
    ctx = utility.make_context.call({ "options" => options, "config" => CONFIG }, nil)
    ctx.client = client
    ctx.utility = utility
    utility.make_options.call(ctx)
  end

  def refused(options, code, *words)
    err = assert_raises(ProjectNameError) { construct(options) }
    assert_equal code, err.code, err.message
    words.each { |word| assert_includes err.message, word }
  end

  def test_construction_refuses_a_client_with_no_credential
    refused({}, "auth_required", "apikey and secret options", "\"auth\" => nil")
    refused({ "apikey" => "k1" }, "auth_required", "the secret option")
    refused({ "apikey" => "k1", "secret" => "" }, "auth_required", "the secret option")
    refused({ "feature" => { "secrets" => { "active" => false } } }, "auth_required")
  end

  def test_construction_exemptions
    [
      { "apikey" => "k1", "secret" => "s1" },
      { "auth" => nil },
      { "test" => { "active" => true } },
      { "feature" => { "test" => { "active" => true } } },
      { "feature" => { "secrets" => { "active" => true } } },
    ].each { |options| assert_kind_of Hash, construct(options) }
  end

  def test_construction_names_a_server
    [
      [{ "server" => "sandbox" }, "https://sandbox.example.test"],
      [{ "server" => "production" }, "https://eu.api.example.test"],
      [{ "server" => "sandbox", "base" => "http://localhost:9000" }, "http://localhost:9000"],
      [{}, "https://eu.api.example.test"],
      [{ "server" => { "region" => "us" } }, "https://us.api.example.test"],
    ].each do |options, base|
      assert_equal base, construct(options.merge("auth" => nil))["base"], options.inspect
    end
    refused({ "auth" => nil, "server" => "prod" }, "server_unknown", "'prod'", "production, sandbox")
    refused({ "auth" => nil, "server" => "prod", "test" => { "active" => true } }, "server_unknown")
  end
end
