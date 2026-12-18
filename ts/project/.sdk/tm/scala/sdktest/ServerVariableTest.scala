// A templated base URL takes each {name} from the server.variable option. A
// missing or empty value fails construction; test mode fills in test-<name>.

import java.util.{Map => JMap}

import SCALAPACKAGE.core.{ProjectNameSDK, SdkError}

object SdkServerTestMain {

  // A variable no API declares, so the API's own server defaults cannot fill it.
  private val BASE = "https://api.example.test/bot{zzvar}"

  private def om(kv: (String, Object)*): JMap[String, Object] = SdkTestSupport.om(kv*)

  private def build(kv: (String, Object)*): ProjectNameSDK =
    new ProjectNameSDK(SdkTestSupport.atPath(om(
      (Seq("base" -> BASE, "auth" -> om("active" -> SdkTestSupport.B(false))) ++ kv)*)))

  private def variable(value: JMap[String, Object]): (String, Object) =
    "server" -> om("variable" -> value)

  def main(args: Array[String]): Unit = {
    val rep = new SdkTestReport()

    rep.scope("server.missing") {
      for (server <- List(om(), om("zzvar" -> ""))) {
        val err =
          try { build(variable(server)); null }
          catch { case e: SdkError => e }
        rep.check("server.missing.fails", err != null,
          "construction should fail without a value for zzvar: " + server)
        if (err != null) {
          rep.eq("server.missing.code", "server_var_required", err.code)
          val passed = SdkTestSupport.pathOf("server.variable").split("\\.")
            .foldRight("{ zzvar: '...' }")((key, inner) => "{ " + key + ": " + inner + " }")
          rep.check("server.missing.message",
            err.msg.contains("the server variable 'zzvar' is required") && err.msg.contains(BASE) &&
              err.msg.contains("pass " + passed + " in the SDK options"), err.msg)
        }
      }
    }

    // The refusal quotes the base URL, which can carry a credential.
    rep.scope("server.cleaned") {
      val secret = "ZZSECRET9"
      val err =
        try {
          build("base" -> ("https://zzuser:" + secret + "@api.example.test/bot{zzvar}"),
            "clean" -> om("values" -> SdkTestSupport.jl(secret)))
          null
        }
        catch { case e: SdkError => e }
      rep.check("server.cleaned.fails", err != null, "construction should fail without a value for zzvar")
      if (err != null) {
        rep.eq("server.cleaned.code", "server_var_required", err.code)
        rep.check("server.cleaned.message",
          err.msg.contains("the server variable 'zzvar' is required") && !err.msg.contains(secret), err.msg)
      }
    }

    rep.scope("server.filled") {
      val client = build(variable(om("zzvar" -> "T1")))
      rep.eq("server.filled", "https://api.example.test/botT1", SdkTestSupport.atHome(client.optionsMap()).get("base"))
    }

    rep.scope("server.testmode") {
      val client = build("test" -> om("active" -> SdkTestSupport.B(true)))
      rep.eq("server.testmode.option", "https://api.example.test/bottest-zzvar",
        SdkTestSupport.atHome(client.optionsMap()).get("base"))
      val mock = ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(om("base" -> BASE)))
      rep.eq("server.testmode.feature", "https://api.example.test/bottest-zzvar",
        SdkTestSupport.atHome(mock.optionsMap()).get("base"))
    }

    rep.finish("SERVER")
  }
}
