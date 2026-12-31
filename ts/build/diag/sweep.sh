#!/bin/bash
# sweep.sh <target> <names file> <from> <count>: generates, builds the library and the tests, and prints each distinct error.
t=$1; o="$RUNNER_TEMP/sweep-$(basename $2 .names)-$3"; log="$o.txt"
node build/diag/sweep.js $t "$o" build/diag/$2 $3 $4 || exit 1
cd "$o"
run() { echo "\$ $*"; timeout ${LIMIT:-1000} "$@" >> "$log" 2>&1; echo "exit $?"; }
case $t in
  go) run go build -gcflags=-e ./...; run go vet ./... ;;
  rust) run cargo check --tests --message-format short ;;
  java) run mvn -q test-compile ;;
  kotlin) run gradle --no-daemon -q compileTestKotlin ;;
  scala) run make build ;;
  csharp) run dotnet build --disable-build-servers -v q -clp:NoSummary test/*.csproj ;;
  swift) run swift build --build-tests ;;
  zig) run zig build test --summary all ;;
  c) run make -k -j4 libsdk.a ;;
  cpp) run make -k -j4 libsdk.a ;;
  ocaml) run make -k test-sdk ;;
  elixir) MIX_ENV=test run mix compile; MIX_ENV=test run mix test --exclude all ;;
  clojure) run clojure -M:test-compile ;;
  php) run bash -c 'find . -name "*.php" -not -path "./vendor/*" -print0 | xargs -0 -n1 -P4 php -l | grep -v "^No syntax"; php -r "require \"demo_sdk.php\"; new DemoSDK([\"base\" => \"http://x\"]); echo \"loads\n\";"' ;;
  py) run python3 -c 'import demo_sdk; c = demo_sdk.DemoSDK.test(); print([type(getattr(c, n)()).__name__ for n in ("Direct", "Mode") if hasattr(c, n)])'; run python3 -m compileall -q demo_sdk test ;;
  rb) run ruby -w -e 'require "./Demo_sdk"; c = DemoSDK.test; p c.class' ;;
  perl) run perl -w -Ilib -e 'use DemoSDK; my $c = DemoSDK->test; print ref($c), "\n"' ;;
  lua) run lua5.4 -e 'package.path = "./?.lua;" .. package.path; local s = require("demo_sdk"); print(type(s.test()))' ;;
  ts) run npx tsc --build src test ;;
  js) run node -e 'const m = require("./src/DemoSDK.js"); console.log(typeof m.DemoSDK.test())' ;;
esac
echo "== $t $2 $3: distinct errors"
sed -E "s#$o/##g; s/\x1b\[[0-9;]*m//g" "$log" | grep -vE 'struct_corpus|CannotReadSpec|FileNotFound|^ *[0-9]+ +(cc|g\+\+|ocamlc|c\+\+) |warning CS|deprecated' | grep -E '^e: |error|Error|cannot|duplicate|redeclar|redefin|already|conflict|ambiguous|not found|Duplicate|Cannot|Conflict' | sort | uniq -c | sort -rn | head -${SHOW:-120} | cut -c1-260
echo "== last lines"; tail -n 12 "$log" | cut -c1-260
