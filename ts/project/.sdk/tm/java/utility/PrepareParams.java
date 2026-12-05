package JAVAPACKAGE.utility;

import java.util.LinkedHashMap;
import java.util.Map;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.ParamDef;
import JAVAPACKAGE.core.Utility;

final class PrepareParams {

  private PrepareParams() {}

  static Map<String, Object> prepareParams(Context ctx) {
    Utility utility = ctx.utility;

    Map<String, Object> out = new LinkedHashMap<>();
    for (ParamDef pd : ParamDef.list(ctx.point)) {
      Object val = utility.param.apply(ctx, pd);
      if (val != null && pd.name() != null && !"".equals(pd.name())) {
        out.put(pd.name(), val);
      }
    }

    return out;
  }
}
