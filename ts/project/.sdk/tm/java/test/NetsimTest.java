package JAVAPACKAGE.sdktest;

// Network-behaviour simulation over the offline mock transport. The `test`
// feature accepts an optional `net` config so unit tests can exercise slow,
// failing and offline conditions without a live server. These checks drive
// the transport through direct(), which needs no entity, so they run for
// every generated SDK regardless of its API shape. Mirrors
// tm/go/test/netsim_test.go.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import static JAVAPACKAGE.sdktest.FeatureHarness.fhMap;

import java.util.Map;

import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.ProjectNameSDK;

public class NetsimTest {

  // A project may start retry for every client, whose next attempt would succeed.
  private static Map<String, Object> once() {
    return RunnerSupport.atPath(fhMap("feature", fhMap("retry", fhMap("active", false))));
  }

  @Test
  public void offlineSimulationFailsRequest() {
    ProjectNameSDK client = ProjectNameSDK.testSDK(fhMap(
        "net", fhMap("offline", true)), null);
    Map<String, Object> res = client.direct(fhMap("path", "/ping"));
    assertEquals(false, res.get("ok"), "offline network must fail the call: " + res);
  }

  @Test
  public void aSimulatedFailureSurfacesItsStatus() {
    ProjectNameSDK client = ProjectNameSDK.testSDK(fhMap(
        "net", fhMap("fail", fhMap("times", 1, "status", 503))), once());
    Map<String, Object> res = client.direct(fhMap("path", "/ping"));
    assertEquals(false, res.get("ok"), "expected failed call: " + res);
    assertEquals(503, res.get("status"), "expected simulated 503");
  }

  @Test
  public void mockOffersNoText() {
    for (ProjectNameSDK client : new ProjectNameSDK[] {
        ProjectNameSDK.testSDK(),
        ProjectNameSDK.testSDK(fhMap("net", fhMap("fail", fhMap("times", 1, "status", 503))), once())}) {
      Map<String, Object> res = client.direct(fhMap("path", "/ping"));
      assertTrue(!res.containsKey("text"), "a test-mode result has no text: " + res);
    }
  }

  @Test
  public void latencySimulationDelaysRequest() {
    int delay = 60;
    ProjectNameSDK client = ProjectNameSDK.testSDK(fhMap(
        "net", fhMap("latency", fhMap("min", delay, "max", delay))), null);
    long start = System.currentTimeMillis();
    client.direct(fhMap("path", "/ping"));
    long elapsed = System.currentTimeMillis() - start;
    // Generous lower bound to stay robust on slow CI.
    assertTrue(elapsed >= delay - 25,
        "expected >= " + (delay - 25) + "ms latency, got " + elapsed + "ms");
  }

  @Test
  public void plainTestSdkWorksWithoutNet() {
    ProjectNameSDK client = ProjectNameSDK.testSDK();
    assertNotNull(client, "expected a client");
  }
}
