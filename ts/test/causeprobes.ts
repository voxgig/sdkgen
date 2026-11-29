// An error a caller-supplied fetcher returns, against what the SDK error keeps
// of it: the caller's own error is its cause, typed as the caller made it; the
// SDK's own transport failure is a cleaned message with no cause.

const CAUSE_LINE = /cause-probe: caller (true|false), own (true|false)/

function causeOutcome(out: string): { caller: boolean, own: boolean } | null {
  const m = CAUSE_LINE.exec(out)
  return null == m ? null : { caller: 'true' === m[1], own: 'true' === m[2] }
}


const GO_PROBE = String.raw`package sdktest

import (
	"errors"
	"fmt"
	"os"
	"testing"

	sdk "GOMODULE"
)

type refused struct{ why string }

func (r *refused) Error() string { return "refused: " + r.why }

func TestCauseProbe(t *testing.T) {
	client := newClient(map[string]any{
		"base": "http://cause.test",
		"utility": map[string]any{"fetcher": sdk.FetcherFunc(
			func(_ *sdk.Context, _ string, _ map[string]any) (any, error) {
				return nil, &refused{"changed"}
			})},
	})
	_, err := client.Cat(nil).Load(map[string]any{"id": "c01"}, nil)
	var r *refused
	caller := errors.As(err, &r) && "changed" == r.why

	own := newClient(map[string]any{"base": os.Getenv("CAUSE_REFUSED")})
	_, oerr := own.Cat(nil).Load(map[string]any{"id": "c01"}, nil)
	var se *sdk.DemoError
	kept := nil == oerr || !errors.As(oerr, &se) || nil != errors.Unwrap(oerr)

	fmt.Printf("cause-probe: caller %v, own %v\n", caller, kept)
}
`


const JAVA_PROBE = String.raw`
import java.util.*;
import voxgig.demosdk.core.*;

public class CauseProbe {
  static class Refused extends RuntimeException {
    final String why;
    Refused(String why) { super("refused: " + why); this.why = why; }
  }

  static Throwable fail(DemoSDK client) {
    try {
      client.cat(null).load(new LinkedHashMap<>(Map.of("id", "c01")), null);
      return null;
    }
    catch (Throwable e) {
      return e;
    }
  }

  public static void main(String[] args) {
    Utility.FetcherFn fetcher = (ctx, url, fetchdef) -> { throw new Refused("changed"); };
    Map<String, Object> opts = new LinkedHashMap<>();
    opts.put("base", "http://cause.test");
    opts.put("utility", new LinkedHashMap<>(Map.of("fetcher", fetcher)));
    Throwable err = fail(new DemoSDK(opts));
    boolean caller = err instanceof SdkError && err.getCause() instanceof Refused
      && "changed".equals(((Refused) err.getCause()).why);

    Throwable own = fail(new DemoSDK(new LinkedHashMap<>(Map.of("base", System.getenv("CAUSE_REFUSED")))));
    boolean kept = !(own instanceof SdkError) || null != own.getCause();

    System.out.println("cause-probe: caller " + caller + ", own " + kept);
  }
}
`


const KOTLIN_PROBE = String.raw`package voxgig.demosdk.sdktest

import org.junit.jupiter.api.Test

import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.core.FetcherFn
import voxgig.demosdk.core.SdkError

class CauseProbe {

  class Refused(val why: String) : RuntimeException("refused: " + why)

  private fun fail(client: DemoSDK): Throwable? =
    try {
      client.cat(null).load(linkedMapOf<String, Any?>("id" to "c01"), null)
      null
    } catch (e: Throwable) {
      e
    }

  @Test
  fun causeProbe() {
    val fetcher: FetcherFn = { _, _, _ -> throw Refused("changed") }
    val err = fail(DemoSDK(linkedMapOf<String, Any?>("base" to "http://cause.test",
      "utility" to linkedMapOf<String, Any?>("fetcher" to fetcher))))
    val caller = err is SdkError && (err.cause as? Refused)?.why == "changed"

    val own = fail(DemoSDK(linkedMapOf<String, Any?>("base" to System.getenv("CAUSE_REFUSED"))))
    val kept = own !is SdkError || null != own.cause

    println("cause-probe: caller " + caller + ", own " + kept)
  }
}
`


const CSHARP_PROBE = String.raw`
using DemoSdk;

public class Refused : Exception
{
    public readonly string Why;
    public Refused(string why) : base("refused: " + why) { Why = why; }
}

public static class CauseProbe
{
    static Exception? Fail(DemoSDK client)
    {
        try
        {
            client.Cat().Load(new Dictionary<string, object?> { ["id"] = "c01" });
            return null;
        }
        catch (Exception e)
        {
            return e;
        }
    }

    public static void Main()
    {
        FetcherFunc fetcher = (ctx, url, fetchdef) => throw new Refused("changed");
        var err = Fail(new DemoSDK(new Dictionary<string, object?>
        {
            ["base"] = "http://cause.test",
            ["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher },
        }));
        var caller = err is DemoError && err.InnerException is Refused r && "changed" == r.Why;

        var own = Fail(new DemoSDK(new Dictionary<string, object?>
        {
            ["base"] = Environment.GetEnvironmentVariable("CAUSE_REFUSED"),
        }));
        var kept = own is not DemoError || null != own.InnerException;

        Console.WriteLine("cause-probe: caller " + (caller ? "true" : "false") + ", own " + (kept ? "true" : "false"));
    }
}
`


const SCALA_PROBE = String.raw`
import java.util.{LinkedHashMap, Map => JMap}
import voxgig.demosdk.core.{Context, DemoSDK, SdkError}

class Refused(val why: String) extends RuntimeException("refused: " + why)

object CauseProbeMain {
  def fail(client: DemoSDK): Throwable =
    try { client.cat(null).load(new LinkedHashMap[String, Object](JMap.of("id", "c01")), null); null }
    catch { case e: Throwable => e }

  def main(args: Array[String]): Unit = {
    val fetcher: (Context, String, JMap[String, Object]) => Object = (_, _, _) => throw new Refused("changed")
    val opts = new LinkedHashMap[String, Object]()
    opts.put("base", "http://cause.test")
    val util = new LinkedHashMap[String, Object]()
    util.put("fetcher", fetcher)
    opts.put("utility", util)
    val caller = fail(new DemoSDK(opts)) match {
      case e: SdkError => e.getCause match { case r: Refused => "changed" == r.why; case _ => false }
      case _ => false
    }

    val own = fail(new DemoSDK(new LinkedHashMap[String, Object](JMap.of("base", System.getenv("CAUSE_REFUSED")))))
    val kept = own match { case e: SdkError => null != e.getCause; case _ => true }

    println("cause-probe: caller " + caller + ", own " + kept)
  }
}
`


const RUST_PROBE = String.raw`
use std::rc::Rc;

use demo_sdk::core::helpers::jo;
use demo_sdk::{DemoEntity, DemoError, DemoSDK, Value};

#[derive(Debug)]
struct Refused {
    why: String,
}

impl std::fmt::Display for Refused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "refused: {}", self.why)
    }
}

impl std::error::Error for Refused {}

fn fail(client: &Rc<DemoSDK>) -> Option<DemoError> {
    client.cat(Value::Noval).load(jo(vec![("id", Value::str("c01"))]), Value::Noval).err()
}

#[test]
fn cause_probe() {
    let client = DemoSDK::new(jo(vec![("base", Value::str("http://cause.test"))])).unwrap();
    *client.get_root_ctx().util().fetcher.borrow_mut() = Rc::new(|_ctx, _url, _fetchdef| {
        Err(DemoError::with_cause("refused", "refused: changed", Refused { why: "changed".into() }))
    });
    let err = fail(&client);
    let caller = err.as_ref()
        .and_then(|e| std::error::Error::source(e))
        .and_then(|s| s.downcast_ref::<Refused>())
        .map_or(false, |r| "changed" == r.why);

    let own_client = DemoSDK::new(jo(vec![(
        "base",
        Value::str(std::env::var("CAUSE_REFUSED").unwrap()),
    )]))
    .unwrap();
    let own = fail(&own_client);
    let kept = own.as_ref().map_or(true, |e| std::error::Error::source(e).is_some());

    println!("cause-probe: caller {}, own {}", caller, kept);
}
`


const CAUSE_PROBES: Record<string, string> = {
  rust: RUST_PROBE,
  scala: SCALA_PROBE,
  csharp: CSHARP_PROBE,
  kotlin: KOTLIN_PROBE,
  go: GO_PROBE,
  java: JAVA_PROBE,
}


export {
  CAUSE_PROBES,
  causeOutcome,
}
