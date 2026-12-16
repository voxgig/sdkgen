package JAVAPACKAGE.sdktest;

import static org.junit.jupiter.api.Assertions.assertTrue;

import org.junit.jupiter.api.Order;
import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Config;

// Every client reads one config, so a test that wrote into it changed what
// each client after it read. The pom orders test classes by @Order, so this
// one runs after every other.
@Order(Integer.MAX_VALUE)
public class SharedConfigTest {

  @Test
  void theSuiteLeavesTheSharedConfigAsBuilt() {
    assertTrue(Config.sharedConfig().equals(Config.makeConfig()),
        "a test changed the config every client shares");
  }
}
