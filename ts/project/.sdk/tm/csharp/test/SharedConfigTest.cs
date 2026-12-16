// ProjectName SDK: the shared config after every other test class.

using System.Text.Json;

using Xunit;
using Xunit.Abstractions;
using Xunit.Sdk;

using ProjectNameSdk;

[assembly: TestCollectionOrderer("ProjectNameSdk.Test.SharedConfigLast", "ProjectNameSDKTest")]

namespace ProjectNameSdk.Test;

// Every client reads one config, so a test that wrote into it changed what
// each client after it read.
[Collection(SharedConfigLast.Name)]
public class SharedConfigTest
{
    [Fact]
    public void TheSuiteLeavesTheSharedConfigAsBuilt()
    {
        Assert.True(JsonSerializer.Serialize(SdkConfig.SharedConfig()) ==
            JsonSerializer.Serialize(SdkConfig.MakeConfig()),
            "a test changed the config every client shares");
    }
}

// The default order of the test collections, with SharedConfigTest's last.
public class SharedConfigLast : ITestCollectionOrderer
{
    public const string Name = "SharedConfigLast";

    private readonly ITestCollectionOrderer inner = new DefaultTestCollectionOrderer();

    public IEnumerable<ITestCollection> OrderTestCollections(IEnumerable<ITestCollection> collections)
    {
        var ordered = inner.OrderTestCollections(collections).ToList();
        return ordered.Where((c) => Name != c.DisplayName)
            .Concat(ordered.Where((c) => Name == c.DisplayName));
    }
}
