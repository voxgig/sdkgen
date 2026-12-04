// ProjectName SDK utility: prepareParams.

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static Dictionary<string, object?> PrepareParamsUtil(Context ctx)
    {
        var utility = ctx.Utility!;

        var prepared = new Dictionary<string, object?>();
        foreach (var pd in ParamDef.List(ctx.Point))
        {
            var val = utility.Param(ctx, pd);
            if (val != null && !string.IsNullOrEmpty(pd.Name))
            {
                prepared[pd.Name] = val;
            }
        }

        return prepared;
    }
}
