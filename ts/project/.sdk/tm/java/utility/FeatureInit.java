package JAVAPACKAGE.utility;

import java.util.Map;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Feature;

final class FeatureInit {

  private FeatureInit() {}

  static void featureInit(Context ctx, Feature f) {
    Map<String, Object> fopts = Option.featureOptions(ctx, f.getName());
    if (Boolean.TRUE.equals(fopts.get("active"))) {
      f.init(ctx, fopts);
    }
  }
}
