# ProjectName SDK test: the file flow content rule

require "minitest/autorun"
require "json"
require_relative "../ProjectName_sdk"
require_relative "runner"

# The rule a file flow's steps share with apidef, which pins the same rows in
# its own content fixture: bytes as hex, text as a JSON string.
class FileContentTest < Minitest::Test
  ROWS = [
    ["bytes", 8, 0, "000007070e0e1515"],
    ["bytes", 6, 250, "fafa01010808"],
    ["bytes", 1, 9, "09"],
    ["bytes", 0, 3, ""],
    ["text", 6, 0, "\"  ''..\""],
    ["text", 4, 94, "\"~~%%\""],
    ["text", 3, 95, "\"\\n\\n&\""],
  ].freeze

  ROWS.each_with_index do |(content, size, seed, expected), i|
    define_method("test_row_#{i}_#{content}_#{size}_#{seed}") do
      got = Runner.file_content(content, size, seed)
      assert_equal expected, content == "bytes" ? got.unpack1("H*") : JSON.generate(got)
    end
  end

  def test_a_full_write_holds_each_pair_the_rule_promises
    bytes = Runner.file_content("bytes", 512, 1)
    assert_equal Encoding::BINARY, bytes.encoding
    ["\x00\x00", "\xff\xff", "\r\r", "\n\n", "\"\"", "--"].each do |pair|
      assert_includes bytes, pair.b, pair.inspect
    end
    text = Runner.file_content("text", 192, 1)
    ["\n\n", "\"\"", "--"].each { |pair| assert_includes text, pair, pair.inspect }
  end
end
