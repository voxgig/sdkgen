package JAVAPACKAGE.utility.codec;

import java.util.LinkedHashMap;
import java.util.Map;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.Media;
import JAVAPACKAGE.utility.ResultBody;
import JAVAPACKAGE.utility.Transfer;
import JAVAPACKAGE.utility.struct.Struct;

/** The reader of a raw response body. */
@SuppressWarnings({"unchecked"})
public final class RawCodec {

  private RawCodec() {}

  // A raw success body: text into the record under `$body`, and as the result's
  // text; bytes only into a binary handle's read, never into the record.
  public static void readRaw(Context ctx) {
    Response response = ctx.response;
    Result result = ctx.result;
    Map<String, Object> transfer = ctx.ctrl == null ? null : ctx.ctrl.transfer;

    if (Boolean.TRUE.equals(Struct.getprop(Struct.getprop(ctx.point, "response"), "binary"))) {
      result.body = null;
      Object receive = transfer == null ? null : transfer.get("receive");
      if (receive instanceof java.util.function.BiConsumer) {
        ((java.util.function.BiConsumer<Context, Response>) receive).accept(ctx, response);
      }
      else if (transfer != null && "read".equals(transfer.get("direction"))) {
        // A file is a 200's body; any other answer is its status's error.
        int status = response == null ? -1 : response.status;
        if (200 != status) {
          ResultBody.cancel(response == null ? null : response.body);
          SdkError failed = ctx.makeError("request_status", "request: " + status + ": "
              + (response == null || response.statusText == null ? "" : response.statusText));
          failed.status = status;
          throw failed;
        }
        try {
          Transfer.answeredFile(ctx, response.headers, true);
        }
        catch (RuntimeException err) {
          ResultBody.cancel(response.body);
          throw err;
        }
        transfer.put("bytes", ResultBody.readBounded(ctx, response, Media.maxBuffer(ctx),
            "binary_too_large", true));
      }
      else {
        ResultBody.cancel(response == null ? null : response.body);
      }
      return;
    }

    result.text = ResultBody.readText(ctx, response);
    result.body = new LinkedHashMap<String, Object>(Map.of(Media.RAW_BODY, result.text));
  }
}
