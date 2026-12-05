package KOTLINPACKAGE.sdktest

// The content rule a file flow's steps share with apidef, which pins the same
// rows in its own content fixture: bytes as hex, text as a JSON string.

import java.util.HexFormat

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

import KOTLINPACKAGE.utility.struct.Struct

class FileContentTest {

  private val rows = listOf(
    listOf("bytes", 8, 0, "000007070e0e1515"),
    listOf("bytes", 6, 250, "fafa01010808"),
    listOf("bytes", 1, 9, "09"),
    listOf("bytes", 0, 3, ""),
    listOf("text", 6, 0, "\"  ''..\""),
    listOf("text", 4, 94, "\"~~%%\""),
    listOf("text", 3, 95, "\"\\n\\n&\""),
  )

  @Test
  fun followsTheRule() {
    for ((content, size, seed, expected) in rows) {
      val got = RunnerSupport.fileContent(content as String, size as Int, seed as Int)
      val shown = if ("bytes" == content) HexFormat.of().formatHex(got as ByteArray) else Struct.jsonify(got)
      assertEquals(expected, shown, "$content $size $seed")
    }
  }

  @Test
  fun aFullWriteHoldsEachPairTheRulePromises() {
    val hex = HexFormat.of().formatHex(RunnerSupport.fileContent("bytes", 512, 1) as ByteArray)
    for (pair in listOf("00", "ff", "0d", "0a", "22", "2d")) {
      assertTrue((0..hex.length - 4 step 2).any { hex.substring(it, it + 4) == pair + pair }, pair)
    }
    val text = RunnerSupport.fileContent("text", 192, 1) as String
    for (pair in listOf("\n\n", "\"\"", "--")) {
      assertTrue(text.contains(pair), pair)
    }
    println("filecontent: ran " + rows.size + " row(s), 0 failed")
  }
}
