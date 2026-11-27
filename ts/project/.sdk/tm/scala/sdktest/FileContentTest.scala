// The content rule of the file flows, against apidef's rows.

object FileContentTest {

  private def hex(b: Array[Byte]): String = b.map(x => "%02x".format(x & 0xff)).mkString

  private def pairs(b: Array[Byte]): Set[Int] =
    (0 until b.length - 1).filter(i => b(i) == b(i + 1)).map(i => b(i) & 0xff).toSet

  def run(rep: SdkTestReport): Unit = rep.scope("file.content") {
    def bytes(size: Int, seed: Int): Array[Byte] =
      SdkTestSupport.fileContent("bytes", size, seed).asInstanceOf[Array[Byte]]
    def text(size: Int, seed: Int): String = SdkTestSupport.fileContent("text", size, seed).asInstanceOf[String]

    rep.eq("file.content.bytes.8.0", "000007070e0e1515", hex(bytes(8, 0)))
    rep.eq("file.content.bytes.6.250", "fafa01010808", hex(bytes(6, 250)))
    rep.eq("file.content.bytes.1.9", "09", hex(bytes(1, 9)))
    rep.eq("file.content.bytes.0.3", "", hex(bytes(0, 3)))
    rep.eq("file.content.text.6.0", "  ''..", text(6, 0))
    rep.eq("file.content.text.4.94", "~~%%", text(4, 94))
    rep.eq("file.content.text.3.95", "\n\n&", text(3, 95))

    val full = pairs(bytes(512, 1))
    for (b <- Seq(0x00, 0xff, 0x0d, 0x0a, 0x22, 0x2d)) {
      rep.check("file.content.bytes.pair." + b, full.contains(b), "no pair of " + b + " in 512 bytes from seed 1")
    }
    val t = text(192, 1)
    for (p <- Seq("\n\n", "\"\"", "--")) {
      rep.check("file.content.text.pair", t.contains(p), "no pair " + p + " in 192 characters from seed 1")
    }
  }
}
