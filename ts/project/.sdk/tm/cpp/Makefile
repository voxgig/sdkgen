# ProjectName SDK (C++) — build & test.
#
# `make lib` compiles the pipeline utilities (utility/*.cpp, one source per
# utility, declared by the headers beside them), the generated API
# configuration (core/config.cpp) and any gated feature payload into
# libsdk.a. The rest of the runtime (core/, entity/, feature/) is inline in
# its headers. Each test/*.cpp is an executable linking libsdk.a; `make
# test` builds and runs them all, failing if any test binary exits non-zero.
# The generated entity and direct tests are the exception: they build in
# groups (see test/entities.mk below).

CXX ?= g++
CXXFLAGS ?= -std=c++17 -O0 -g -Wall -Wextra -Wno-unused-parameter -pthread

# A test is one translation unit over the whole inline runtime, and on
# Windows an object file holds too few sections for the largest of them
# unless the assembler is asked for the big format. A test takes the compiler's
# runtime in, since Git's shell has an older libstdc++ of its own first on PATH.
ifeq ($(OS),Windows_NT)
CXXFLAGS += -Wa,-mbig-obj
LDFLAGS += -static
endif

# ---- gated feature payloads (model/feature/<name>.aontu plugin groups) --------
#
# A gated feature's vendored payload sits two levels under feature/
# (feature/<name>/<lib>/*.cpp), as .cpp/.hpp pairs compiled into libsdk.a
# beside the utilities. What of it is built is decided by a GENERATED make
# fragment, feature/<name>/kinds.mk, that the feature's Config component
# emits beside its generated wiring file only when the model activates the
# feature for this target. The fragment appends the payload sources to
# FEATURE_SRCS, the feature's suite to FEATURE_TEST_SRCS, and - only when a
# plugin group is active - the plugin layer and the external libraries it
# brings to FEATURE_LIBS. Nothing here names a feature: a tree whose model
# never activated one has no fragment, carries its payload as inert source,
# and links libstdc++ alone, and a project's `target add` trims it outright.
# `ldd` on any test binary shows which case this tree is. Every quoted
# include inside a payload is either same-directory or an explicit sibling
# path written at vendoring time (ts/vendor/routes.json), so NO -I is needed
# and a payload's types.hpp or value.hpp can never shadow core/types.hpp.
FEATURE_SRCS :=
FEATURE_TEST_SRCS :=
FEATURE_LIBS :=
-include $(wildcard feature/*/kinds.mk)

# A feature whose payload is one level down (feature/<name>/*.cpp) is built
# whenever its source is present; `target add` trims it with the feature.
LIB_SRCS := $(sort $(wildcard core/*.cpp utility/*.cpp feature/*/*.cpp) $(FEATURE_SRCS))
LIB_OBJS := $(LIB_SRCS:.cpp=.o)
LDLIBS := $(FEATURE_LIBS)

# Each test compiles the inline runtime and every entity header, so one
# program per entity test makes the build grow with the square of the entity
# count. The generated fragment test/entities.mk names the entity and direct
# tests and the group programs (test/entities_<k>_test.cpp) that include
# them; `make test` builds the groups, and any one test still builds alone as
# test/<name>.out.
ENTITY_GROUP_SRCS :=
GROUPED_TEST_SRCS :=
-include test/entities.mk

TEST_SRCS := $(filter-out $(GROUPED_TEST_SRCS),\
  $(sort $(wildcard test/*.cpp test/feature/*/*.cpp) $(FEATURE_TEST_SRCS)))
TEST_BINS := $(TEST_SRCS:.cpp=.out)
TEST_OBJS := $(TEST_SRCS:.cpp=.o)

# REBUILD WHEN A HEADER CHANGES. An object and a test binary depend on far
# more than their own .cpp — but a pattern rule names only that .cpp, so make
# happily reused a stale .out after every change to core/, feature/, entity/
# or utility/. A real fix to the mock transport read as "still failing"
# through several rebuilds because the binary under test predated it. Listing
# the headers is cheap and makes `make test` mean what it says.
# test/ is listed too: the corpus suites are driven by test/*.hpp (the omni
# resolver and the retained runner support) and by the vendored omni headers
# under test/vendor/omni/, none of which the pattern rule below names either.
# feature/*/ and feature/*/*/ cover a gated feature's vendored headers, and
# feature/*/*/*/ a feature's plugins.
SDK_HDRS := $(wildcard core/*.hpp entity/*.hpp feature/*.hpp \
                       feature/*/*.hpp feature/*/*/*.hpp feature/*/*/*/*.hpp \
                       utility/*.hpp utility/*/*.hpp *.hpp \
                       test/*.hpp test/vendor/omni/*.hpp)

.PHONY: lib build test clean publish ldlibs FORCE

lib: libsdk.a

build: libsdk.a $(TEST_BINS)

# What a program linking libsdk.a links beside it, as `make -s ldlibs`
# prints it.
ldlibs:
	@echo $(LDLIBS)

test: build
	@fail=0; \
	for b in $(TEST_BINS); do \
	  echo "===== $$b ====="; \
	  if ! ./$$b; then fail=1; fi; \
	done; \
	if [ $$fail -ne 0 ]; then echo "SOME TESTS FAILED"; exit 1; fi; \
	echo "ALL TESTS PASSED"

# The compiler and flags the objects were built with, rewritten only when
# they change, so a build with other flags (a sanitizer, say) rebuilds them
# rather than linking objects compiled for another. The run that changes them
# remakes every object, the library and the tests whatever their timestamps
# say: where make reads timestamps to the second (Windows), an object finished
# in the same second the record was rewritten read as current, and a plain
# link took a sanitized object.
FLAGS_RECORD := $(CXX) $(CXXFLAGS)
FLAGS_STAMP := build/cxxflags
ifneq "$(shell cat $(FLAGS_STAMP) 2>/dev/null)" "$(FLAGS_RECORD)"
FLAGS_CHANGED := FORCE
endif
$(FLAGS_STAMP): FORCE
	@mkdir -p $(dir $@)
	@if [ "$$(cat $@ 2>/dev/null)" != "$(FLAGS_RECORD)" ]; then echo "$(FLAGS_RECORD)" > $@; fi

FORCE:

# A test's object is kept beside its binary, so a change to the library
# relinks the tests rather than compiling them again.
.SECONDARY: $(TEST_OBJS)

%.o: %.cpp $(SDK_HDRS) $(FLAGS_STAMP) $(FLAGS_CHANGED)
	$(CXX) $(CXXFLAGS) -c $< -o $@

# A group's object includes its tests' sources, which the rule above does not
# name.
$(ENTITY_GROUP_SRCS:.cpp=.o): $(GROUPED_TEST_SRCS)

# `ar r` REPLACES a member by basename on an archive it finds and KEEPS every
# other one, so a stale member from a removed source would outlive it; one
# cold `ar rcs` keeps exactly the current members (upstream sekreto's own
# Makefile deletes first for the same reason).
libsdk.a: $(LIB_OBJS) $(FLAGS_CHANGED)
	@rm -f $@
	ar rcs $@ $(LIB_OBJS)

test/%.out: test/%.o libsdk.a $(FLAGS_CHANGED)
	$(CXX) $(CXXFLAGS) $(LDFLAGS) $< -o $@ libsdk.a $(LDLIBS)

clean:
	rm -f test/*.out test/*/*/*.out test/*.o test/*/*/*.o $(LIB_OBJS) libsdk.a
	rm -rf build

# --- Release: the git tag (no registry) ------------------------------------
VERSION = $(shell cat VERSION 2>/dev/null || echo 0.0.1)
TAG := RELEASETAG
publish:
	@echo "C++ SDK; no registry: $(if $(TAG),publishing is the git tag $(TAG),the model cuts no release tag)."
