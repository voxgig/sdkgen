package KOTLINPACKAGE.utility.codec

import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.io.Reader

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.Schema
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.Sources
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.struct.Struct

/** The bounded reader of a raw response body. */
object RawCodec {

  private const val DEFAULT_MAX = 16777216L

  private const val RAW_BODY = "\$body"

  fun maxBuffer(ctx: Context): Long {
    for (v in listOf(Option.option(ctx, Option.OPTION["limit.buffer"]),
      Option.walk(Schema.optspec, Option.path("limit.buffer")))) {
      if (v is Number) {
        val n = v.toDouble()
        if (n.isFinite() && 0 <= n) return n.toLong()
      }
    }
    return DEFAULT_MAX
  }

  private fun cancel(body: Any?) {
    if (body is Closeable) {
      try {
        body.close()
      } catch (e: IOException) {
        // Nothing more is read from it either way.
      }
    }
  }

  private fun tooLarge(ctx: Context, code: String, max: Long, declared: Long?): SdkError =
    ctx.makeError(code, "response: body " + (if (declared == null) "is longer than"
    else "of $declared bytes exceeds") + " " + Option.path("limit.buffer") + " ($max bytes)")

  // The whole body, refused past the bound: by its declared length before a
  // byte is read, else by the count as it arrives.
  // A file's body (`file`) is held to its declared length too, and a read
  // that fails is a truncated transfer.
  fun readBounded(ctx: Context, response: Response?, max: Long, code: String,
    file: Boolean = false): ByteArray {
    val body = response?.body
    val stated = Transfer.headerInteger(response?.headers, "content-length")
    val declared = if (stated < 0) null else stated

    if (Transfer.UNFIT == stated || (declared != null && max < declared)) {
      cancel(body)
      throw tooLarge(ctx, code, max, declared)
    }

    val out = ByteArrayOutputStream()
    val take = { chunk: ByteArray, n: Int ->
      if (max < out.size().toLong() + n) throw tooLarge(ctx, code, max, null)
      out.write(chunk, 0, n)
      if (file) Transfer.lengthFailure(ctx, out.size().toLong(), declared, false)?.let { throw it }
    }
    val read = { input: InputStream, chunk: ByteArray ->
      if (!file) input.read(chunk) else try {
        input.read(chunk)
      } catch (e: Exception) {
        throw Transfer.bodyFailure(ctx, e, out.size().toLong(), declared)
      }
    }

    when (body) {
      is InputStream -> try {
        val chunk = ByteArray(8192)
        var n = read(body, chunk)
        while (0 <= n) {
          take(chunk, n)
          n = read(body, chunk)
        }
      } finally {
        cancel(body)
      }
      is Reader -> try {
        val chunk = CharArray(8192)
        var n = body.read(chunk)
        while (0 <= n) {
          val bytes = String(chunk, 0, n).toByteArray(Charsets.UTF_8)
          take(bytes, bytes.size)
          n = body.read(chunk)
        }
      } finally {
        cancel(body)
      }
      null -> {}
      else -> {
        val bytes = if (Sources.isBytes(body)) Sources.toBytes(body)
        else body.toString().toByteArray(Charsets.UTF_8)
        take(bytes, bytes.size)
      }
    }
    if (file) Transfer.lengthFailure(ctx, out.size().toLong(), declared, true)?.let { throw it }
    return out.toByteArray()
  }

  // A raw success body: text into the record under `$body`, and as the result's
  // text; bytes only into a binary handle's read, never into the record.
  fun readRaw(ctx: Context) {
    val response = ctx.response
    val result = ctx.result!!
    val transfer = ctx.ctrl.transfer
    val max = maxBuffer(ctx)

    if (true == Struct.getprop(Struct.getprop(ctx.point, "response", null), "binary", null)) {
      result.body = null
      @Suppress("UNCHECKED_CAST")
      val receive = transfer?.get("receive") as? (Context, Response?) -> Unit
      if (receive != null) {
        receive(ctx, response)
      } else if (transfer != null && "read" == transfer["direction"]) {
        // A file is a 200's body; any other answer is its status's error.
        val status = response?.status ?: -1
        if (200 != status) {
          cancel(response?.body)
          val failed = ctx.makeError("request_status", "request: $status: " + (response?.statusText ?: ""))
          failed.status = status
          throw failed
        }
        try {
          Transfer.answeredFile(ctx, response!!.headers, true)
        } catch (e: RuntimeException) {
          cancel(response!!.body)
          throw e
        }
        transfer["bytes"] = readBounded(ctx, response, max, "binary_too_large", true)
      } else {
        cancel(response?.body)
      }
      return
    }

    val bytes = readBounded(ctx, response, max, "response_too_large")
    val text = String(bytes, Charsets.UTF_8)
    result.body = linkedMapOf<String, Any?>(RAW_BODY to text)
    result.text = text
  }
}
