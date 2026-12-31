#!/bin/bash
# special.sh <target>: a whole project of awkward entity names, and its own suite.
t=$1; p="$RUNNER_TEMP/special"; log="$p.txt"
node build/diag/full.js .. "$p" $t build/diag/${2:-special.aontu} all || exit 1
cd "$p/$t"
if [ $t = elixir ]; then export MIX_ENV=test; cmd="mix test --no-color"; else cmd="make test"; fi
timeout ${LIMIT:-1500} $cmd > "$log" 2>&1; echo "exit $?"
echo "== $t special: errors"
sed -E "s#$p/##g; s/\x1b\[[0-9;]*m//g" "$log" | grep -E "^e: |[Ee]rror|not ok|FAIL|Failed|failed|\*\* \(|mismatch|expected" | grep -vE "0 (failed|failures|errors)|warning CS|, 0 err" | sort | uniq -c | sort -rn | head -60 | cut -c1-260
echo "== last lines"; tail -n 25 "$log" | cut -c1-240
