package JAVAPACKAGE.utility;

import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;

// An exception the caller's own fetcher threw, which the SDK error keeps as
// its cause: the caller wrote that code, so it is not cleaned.
public final class CallerFetchError extends RuntimeException {

  CallerFetchError(RuntimeException err) {
    super(err.getMessage(), err, false, false);
  }

  static Utility.FetcherFn owned(Utility.FetcherFn fn) {
    return (ctx, fullurl, fetchdef) -> {
      try {
        return fn.fetch(ctx, fullurl, fetchdef);
      }
      catch (SdkError err) {
        throw err;
      }
      catch (RuntimeException err) {
        throw new CallerFetchError(err);
      }
    };
  }

  // The caller's exception, wherever the chain holds it, kept only when its
  // printed trace holds nothing clean would mask: a cause reaches every log.
  public static Throwable of(JAVAPACKAGE.core.Context ctx, Throwable err) {
    for (Throwable at = err; null != at; at = at.getCause() == at ? null : at.getCause()) {
      if (at instanceof CallerFetchError) {
        java.io.StringWriter trace = new java.io.StringWriter();
        at.getCause().printStackTrace(new java.io.PrintWriter(trace));
        String text = trace.toString();
        return text.equals(Clean.clean(ctx, text)) ? at.getCause() : null;
      }
    }
    return null;
  }
}
