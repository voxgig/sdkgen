package KOTLINPACKAGE.sdktest

import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Order
import org.junit.jupiter.api.Test

import KOTLINPACKAGE.core.Config

// Every client reads one config, so a test that wrote into it changed what
// each client after it read. The build orders test classes by @Order, so this
// one runs after every other.
@Order(Int.MAX_VALUE)
class SharedConfigTest {

  @Test
  fun theSuiteLeavesTheSharedConfigAsBuilt() {
    assertTrue(Config.sharedConfig() == Config.makeConfig(),
      "a test changed the config every client shares")
  }
}
