// The content rule a file flow's steps share with apidef, which pins the same
// rows in its own content fixture: bytes as hex, text as a JSON string.

using System.Text.Json;

using Xunit;

namespace ProjectNameSdk.Test;

public class FileContentTest
{
    private static readonly JsonSerializerOptions Relaxed = new()
    {
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    [Theory]
    [InlineData("bytes", 8, 0, "000007070e0e1515")]
    [InlineData("bytes", 6, 250, "fafa01010808")]
    [InlineData("bytes", 1, 9, "09")]
    [InlineData("bytes", 0, 3, "")]
    [InlineData("text", 6, 0, "\"  ''..\"")]
    [InlineData("text", 4, 94, "\"~~%%\"")]
    [InlineData("text", 3, 95, "\"\\n\\n&\"")]
    public void FollowsTheRule(string content, int size, int seed, string expected)
    {
        var got = TestRunner.FileContent(content, size, seed);
        Assert.Equal(expected, "bytes" == content
            ? Convert.ToHexString((byte[])got).ToLowerInvariant()
            : JsonSerializer.Serialize((string)got, Relaxed));
    }

    [Fact]
    public void AFullWriteHoldsEachPairTheRulePromises()
    {
        var hex = Convert.ToHexString((byte[])TestRunner.FileContent("bytes", 512, 1)).ToLowerInvariant();
        var pairs = Enumerable.Range(0, hex.Length / 2).Select(i => hex.Substring(i * 2, 2)).ToList();
        foreach (var pair in new[] { "00", "ff", "0d", "0a", "22", "2d" })
        {
            Assert.True(Enumerable.Range(0, pairs.Count - 1).Any(i => pairs[i] == pair && pairs[i + 1] == pair), pair);
        }
        var text = (string)TestRunner.FileContent("text", 192, 1);
        foreach (var pair in new[] { "\n\n", "\"\"", "--" })
        {
            Assert.Contains(pair, text);
        }
    }
}
