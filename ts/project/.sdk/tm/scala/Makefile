.PHONY: test build lint clean corpus smoke

# Compile the whole SDK (runtime + test runners + the vendored omni corpus
# engine under sdktest/vendor/omni) via scala-cli, which compiles every
# .scala file under the project directory, so the vendored tree needs no
# build-file entry of its own. No recipe starts scala-cli's compile server
# (--server=false), so nothing stays running after one ends. Without its
# server scala-cli compiles no .java file, so javac compiles the SDK's Java
# sources first and scala-cli reads them as classes.
JAVAC ?= javac
JAVA_SOURCES = utility/Json.java utility/struct/Struct.java
javac = $(JAVAC) -d out/java $(JAVA_SOURCES)
scalac = scala-cli compile . --server=false $(addprefix --exclude ,$(JAVA_SOURCES)) -cp out/java

build:
	$(javac)
	$(scalac)

# The recipes that run mains compile once, then run each main in a JVM of
# its own, one at a time. SCALA_TEST_JVM holds that JVM's options (a larger
# heap: make test SCALA_TEST_JVM=-Xmx2g), JAVA the java it runs.
JAVA ?= java
SCALA_TEST_JVM ?= -Xmx1g -XX:+UseSerialGC
classpath = $(eval CP := $(shell $(javac) && $(scalac) --print-class-path || echo FAILED))$(if $(filter FAILED,$(CP)),$(error the SDK did not compile))
main = $(JAVA) $(SCALA_TEST_JVM) -cp "$(CP)"

# Run, in order: the omni SMOKE test (the vendored corpus engine must be able
# to FAIL a bad entry, or every corpus run below is vacuously green), the
# runtime test suite, the generated per-entity entity/direct tests, the
# secrets feature suite, the shared struct corpus and the primary-utility
# corpus. Any one reporting a failure exits non-zero.
#
# Main classes are NAMED here rather than globbed, so a per-feature suite has
# to be listed. SecretsTestMain drives the feature through the `extend` seam
# and so runs in every scala SDK, model-activated or not. SdkCleanTestMain is
# the canary sweep: no credential leaves the SDK in any form. SdkServerTestMain
# checks how a templated base URL takes its server variables.
# SdkConstructionTestMain builds a client without its credential.
# SdkConcurrencyTestMain races first requests on one client. SdkOriginTestMain
# keeps the API's credentials on the API's origins. SdkCodecTestMain
# sends and reads every non-JSON body against a local listener, and ships
# only where the model has such a body. SdkBinaryTestMain moves every binary
# slot through the binary feature, and ships only with that feature, as do the
# suites of its links, of the upload sessions there and of its uploads in parts,
# and the shared cases of those.
test:
	$(classpath)
	$(main) OmniSmoke
	$(main) SdkTestMain
	$(main) SdkEntityTestMain
	$(main) SdkCleanTestMain
	$(main) SdkServerTestMain
	$(main) SdkConstructionTestMain
	$(main) SdkConcurrencyTestMain
	$(main) SdkOriginTestMain
	$(main) SecretsTestMain
	$(main) HmacTestMain
ifneq ($(wildcard sdktest/CodecTest.scala),)
	$(main) SdkCodecTestMain
endif
ifneq ($(wildcard sdktest/feature/binary/BinaryTest.scala),)
	$(main) SdkBinaryTestMain
	$(main) SdkLinkTestMain
	$(main) SdkLinkSessionTestMain
	$(main) SdkPartsSessionTestMain
endif
	$(main) Runner SDKREL/.sdk/test/test.json
	$(main) PrimaryCorpusMain SDKREL/.sdk/test/test.json
ifneq ($(wildcard sdktest/feature/binary/LinkCorpusTest.scala),)
	$(main) SdkLinkCorpusTestMain SDKREL/.sdk/test/test.json
	$(main) SdkPartsCorpusTestMain SDKREL/.sdk/test/test.json
endif

# The vendored omni engine alone: proves the corpus runner can still fail.
smoke:
	$(classpath)
	$(main) OmniSmoke

corpus:
	$(classpath)
	$(main) Runner SDKREL/.sdk/test/test.json
	$(main) PrimaryCorpusMain SDKREL/.sdk/test/test.json
ifneq ($(wildcard sdktest/feature/binary/LinkCorpusTest.scala),)
	$(main) SdkLinkCorpusTestMain SDKREL/.sdk/test/test.json
	$(main) SdkPartsCorpusTestMain SDKREL/.sdk/test/test.json
endif

# "Lint": a clean compile means the code type-checks.
lint:
	$(javac)
	$(scalac)

clean:
	rm -rf .scala-build .bsp out
