#!/usr/bin/env bash
#
# Reproduces every aontu verdict quoted in ../compatibility-and-migration.md.
#
#   docs/design/compatibility/experiments.sh
#
# It writes small models into a temporary directory, runs the aontu CLI over
# them, and compares each verdict with the one the report states. It exits
# non-zero when any differs, so the report's tables cannot drift from the tool.
#
# The CLI is $AONTU when set, else the one installed under ts/node_modules,
# else `aontu` on the PATH. Every model seals each record with its own close(),
# so the verdicts hold on aontu 0.76.3 as on later builds; the last section
# reports which of the two the CLI in use is.

set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../../.." && pwd)"

if [ -n "${AONTU:-}" ]; then
  aontu="$AONTU"
elif [ -x "$root/ts/node_modules/.bin/aontu" ]; then
  aontu="$root/ts/node_modules/.bin/aontu"
else
  aontu="aontu"
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work" || exit 2

fails=0
total=0

# check <label> <expected-verdict> <aontu breaking args...>
check() {
  local label="$1" want="$2"
  shift 2
  local got
  got="$($aontu breaking "$@" 2>&1 | sed -n 's/^verdict: //p' | head -1)"
  total=$((total + 1))
  if [ "$got" = "$want" ]; then
    printf '  ok    %-58s %s\n' "$label" "$got"
  else
    printf '  FAIL  %-58s got %s, want %s\n' "$label" "${got:-<none>}" "$want"
    fails=$((fails + 1))
  fi
}

# expect <label> <expected-text> <actual-text>
expect() {
  total=$((total + 1))
  if [ "$2" = "$3" ]; then
    printf '  ok    %-58s %s\n' "$1" "$3"
  else
    printf '  FAIL  %-58s got %s, want %s\n' "$1" "${3:-<none>}" "$2"
    fails=$((fails + 1))
  fi
}

echo "aontu: $($aontu --version 2>&1 | head -1)"


echo
echo "1. The model as DATA: one optional field added"

cat > raw-v1.aontu <<'EOF'
main: kit: entity: planet: {
  name: 'planet'
  fields: [
    { name: 'id', type: '`$STRING`', req: true }
    { name: 'name', type: '`$STRING`', req: true }
    { name: 'kind', type: '`$STRING`', req: false }
  ]
}
EOF

cat > raw-v2.aontu <<'EOF'
main: kit: entity: planet: {
  name: 'planet'
  fields: [
    { name: 'id', type: '`$STRING`', req: true }
    { name: 'name', type: '`$STRING`', req: true }
    { name: 'kind', type: '`$STRING`', req: false }
    { name: 'diameter', type: '`$NUMBER`', req: false }
  ]
}
EOF

check "data form, backward (a harmless change reads as a break)" breaking \
  --against raw-v1.aontu --mode backward raw-v2.aontu
check "data form, forward" compatible \
  --against raw-v1.aontu --mode forward raw-v2.aontu


echo
echo "2. The surface PROJECTION: requests gated backward, responses forward"

# surface <file> <list-args> <create-args> <response-extra> [<kind>] [<name>]
surface() {
  local kind="${5-, kind?: string}" name="${6-, name: string}"
  cat > "$1" <<EOF
in: close({
  planet: close({
    load: close({ id: string })
    list: close({ kind?: string $2 })
    create: close({ name: string, kind?: string $3 })
  })
})
out: close({
  planet: close({
    load: open({ id: string $name $kind $4 })
    list: open({ id: string $name $kind $4 })
    create: open({ id: string $name $kind $4 })
  })
})
EOF
}

# gate <label> <file> <expected in·backward> <expected out·forward>
gate() {
  check "$1: requests" "$3" --against s0.aontu --at in --mode backward "$2"
  check "$1: responses" "$4" --against s0.aontu --at out --mode forward "$2"
}

surface s0.aontu "" "" ""
surface sa.aontu ", limit?: integer" "" ", diameter?: number"
surface sb.aontu "" ", mass: number" ""
surface sc.aontu "" "" "" ", kind?: string" ""
surface sd.aontu "" "" "" ", kind: string"
surface se.aontu "" "" "" ", kind?: number"
surface sf.aontu "" "" "" ", kind?: string | null"
sed 's/list: close({ kind?: string  })/list: close({ })/' s0.aontu > sg.aontu
surface so.aontu "" "" "" ""

gate "A optional argument and optional response field added" sa.aontu compatible compatible
gate "B required argument added" sb.aontu breaking compatible
gate "C required response field removed" sc.aontu compatible breaking
gate "D response field made required" sd.aontu compatible compatible
gate "E response field retyped" se.aontu compatible breaking
gate "F response field widened to admit null" sf.aontu compatible breaking
gate "G optional argument removed" sg.aontu breaking compatible

check "A again under full: the wrong gate refuses growth" breaking \
  --against s0.aontu --at in --mode full sa.aontu


echo
echo "3. A rename, keyed by NAME and keyed by WIRE IDENTITY"

sed 's/^  planet: close({/  world: close({/' s0.aontu > sr.aontu
check "keyed by name: a rename is a removal and an addition" breaking \
  --against s0.aontu --at in --mode backward sr.aontu
codes="$($aontu breaking --against s0.aontu --at in --mode backward --format json sr.aontu |
  node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
    console.log(JSON.parse(s).findings.map(f=>f.code+"@"+f.path).sort().join(" "))})')"
expect "  its findings name neither as the other" \
  'compat_narrowed@$.planet compat_required_added@$.world' "$codes"

cat > n1.aontu <<'EOF'
name: close({
  "GET /api/planet/{id}": { entity: "planet", op: "load" }
  "GET /api/planet":      { entity: "planet", op: "list" }
  "POST /api/planet":     { entity: "planet", op: "create" }
})
EOF

sed 's/"planet"/"world"/' n1.aontu > n2.aontu
pairs="$($aontu breaking --against n1.aontu --at name --mode backward --format json n2.aontu |
  node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
    const f=JSON.parse(s).findings
    console.log(f.length+" "+[...new Set(f.map(x=>x.actual+"->"+x.expected))].join(" "))})')"
expect "keyed by wire identity: each finding carries both names" \
  '3 "planet"->"world"' "$pairs"


echo
echo "4. Deprecate, then remove"

cat > d1.aontu <<'EOF'
in: { planet: { list: close({ kind?: string, type?: string }) } }
EOF

cat > d2.aontu <<'EOF'
in: { planet: { list: close({ kind?: string, type?: deprecate(string, {
  msg: "renamed", use: "$.in.planet.list.kind", since: "2.0.0" }) }) } }
EOF

cat > d3.aontu <<'EOF'
in: { planet: { list: close({ kind?: string }) } }
EOF

check "marking is compatible" compatible \
  --against d1.aontu --mode backward d2.aontu
check "removing what was marked, no waiver" breaking \
  --against d2.aontu --mode backward d3.aontu
check "removing what was marked, with the waiver" compatible \
  --against d2.aontu --mode backward --allow-deprecated-removal d3.aontu
check "removing what was never marked, with the waiver" breaking \
  --against d1.aontu --mode backward --allow-deprecated-removal d3.aontu
check "LIMIT: the waiver is lost under --at" breaking \
  --against d2.aontu --at in --mode backward --allow-deprecated-removal d3.aontu


echo
echo "5. A catalogue lock as a layer of ranked defaults"

cat > base-guide.aontu <<'EOF'
name: {
  "GET /api/planet/{id}":      { entity: **"world" | string, op: **"load" | string }
  "GET /api/planet":           { entity: **"world" | string, op: **"list" | string }
  "GET /api/planet/{id}/ring": { entity: **"ring"  | string, op: **"list" | string }
}
EOF

cat > guide.lock.aontu <<'EOF'
name: {
  "GET /api/planet/{id}": { entity: *"planet" | string, op: *"load" | string }
  "GET /api/planet":      { entity: *"planet" | string, op: *"list" | string }
}
EOF

printf '@"./base-guide.aontu"\n' > heuristic.aontu
printf '@"./base-guide.aontu"\n@"./guide.lock.aontu"\n' > locked.aontu
printf '@"./base-guide.aontu"\n@"./guide.lock.aontu"\nname: "GET /api/planet": entity: "globe"\n' > corrected.aontu

# names <file>: the entity each wire operation resolves to, in key order.
names() {
  $aontu "$1" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
    const n=JSON.parse(s).name
    console.log(Object.keys(n).sort().map(k=>n[k].entity).join(" "))})'
}

expect "the heuristic alone" "world world ring" "$(names heuristic.aontu)"
expect "the lock over the heuristic" "planet planet ring" "$(names locked.aontu)"
expect "a correction over the lock" "globe planet ring" "$(names corrected.aontu)"



echo
echo "6. A ledger laid out by ROLE and keyed by WIRE OPERATION"

# ledger <file> [name=value ...]: the ledger of one generation. A variation
# overrides one of the locals: entity, field, args, out, kind, kindname,
# more (further name entries), create, mark (the mark on a name entry).
ledger() {
  local file="$1"
  shift
  local entity=planet field=name args='' out='' kind=', kind?: string'
  local mark='?' more='' create='' kindname='unset'
  if [ $# -gt 0 ]; then local "$@"; fi
  if [ "$kindname" = 'unset' ]; then kindname=", kind$mark: \"kind\""; fi
  local load='"GET /api/planet/{id}"' list='"GET /api/planet"' post='"POST /api/planet"'
  local fields="id$mark: \"id\", display_name$mark: \"$field\" $kindname $more"
  local names="entity: \"$entity\", field: close({ $fields })"
  {
    echo 'name: close({'
    echo "  $load?: close({ op: \"load\", $names })"
    echo "  $list?: close({ op: \"list\", $names })"
    if [ -n "$create" ]; then echo "  $post?: close({ op: \"create\", $names })"; fi
    echo '})'
    echo 'in: close({'
    echo "  $load?: close({ id: string })"
    echo "  $list?: close({ kind?: string $args })"
    if [ -n "$create" ]; then echo "  $post?: close({ display_name: string })"; fi
    echo '})'
    echo 'out: open({'
    echo "  $load?: open({ id: string, display_name: string $kind $out })"
    echo "  $list?: open({ id: string, display_name: string $kind $out })"
    if [ -n "$create" ]; then echo "  $post?: open({ id: string, display_name: string $kind $out })"; fi
    echo '})'
  } > "$file"
}

# gate3 <label> <file> <names> <requests> <responses>
gate3() {
  check "$1: names" "$3" --against g0.aontu --at name --mode backward "$2"
  check "$1: requests" "$4" --against g0.aontu --at in --mode backward "$2"
  check "$1: responses" "$5" --against g0.aontu --at out --mode forward "$2"
}

ledger g0.aontu
ledger ga.aontu create=yes
ledger gn.aontu entity=world
ledger gf.aontu field=title
ledger gg.aontu args=', limit?: integer' out=', mass?: number' more=', mass?: "mass"'
ledger gt.aontu kind=', kind?: number'
ledger gd.aontu kind= kindname=
grep -v '"GET /api/planet"?:' g0.aontu > gr.aontu

gate3 "an operation added" ga.aontu compatible compatible compatible
gate3 "the entity renamed" gn.aontu breaking compatible compatible
gate3 "a public field renamed" gf.aontu breaking compatible compatible
gate3 "an optional argument and response field added" gg.aontu compatible compatible compatible
gate3 "a response field retyped" gt.aontu compatible compatible breaking
check "an optional response field dropped: names" breaking \
  --against g0.aontu --at name --mode backward gd.aontu
check "an optional response field dropped: requests" compatible \
  --against g0.aontu --at in --mode backward gd.aontu
check "an operation removed: names" breaking \
  --against g0.aontu --at name --mode backward gr.aontu
check "an operation removed: requests" breaking \
  --against g0.aontu --at in --mode backward gr.aontu

renamed="$($aontu breaking --against g0.aontu --at name --mode backward --format json gf.aontu |
  node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
    const f=JSON.parse(s).findings
    console.log([...new Set(f.map(x=>x.path.split(".").pop()+" "+x.actual+"->"+x.expected))].join(" "))})')"
expect "  the field finding names the wire field and both public names" \
  'display_name "name"->"title"' "$renamed"

# The name entries are optional, as the operations are, so that a new one is
# growth. Written as required, the same field addition is refused.
ledger h0.aontu mark=
ledger hg.aontu mark= args=', limit?: integer' out=', mass?: number' more=', mass: "mass"'
check "PITFALL: required name entries refuse the same growth" breaking \
  --against h0.aontu --at name --mode backward hg.aontu

echo
echo "7. Which aontu is this? Two verdicts that 0.76.3 and later builds give differently"

# verdict <aontu breaking args...>
verdict() {
  $aontu breaking "$@" 2>&1 | sed -n 's/^verdict: //p' | head -1
}

printf 'in: close({ planet: { list: { kind?: string, type?: string } } })\n' > i1.aontu
printf 'in: close({ planet: { list: { kind?: string } } })\n' > i3.aontu
inherited="$(verdict --against i1.aontu --mode backward i3.aontu)"
if [ "$inherited" = "breaking" ]; then
  echo "  info  a seal inherited from a close() above is honoured: a key removed"
  echo "        from such a record is breaking"
else
  echo "  info  a seal inherited from a close() above is IGNORED, as in 0.76.3:"
  echo "        a key removed from such a record reads '$inherited'."
  echo "        Seal each record with its own close() until the fix is released."
fi

optional="$(verdict --against s0.aontu --at out --mode forward so.aontu)"
if [ "$optional" = "breaking" ]; then
  echo "  info  an OPTIONAL response field removed from an open record is breaking"
else
  echo "  info  an OPTIONAL response field removed from an open record is MISSED,"
  echo "        as in 0.76.3: it reads '$optional'. A required one is caught (2C)."
fi

echo
if [ "$fails" -eq 0 ]; then
  echo "all $total checks agree with the report"
  exit 0
fi
echo "$fails of $total checks differ from the report"
exit 1
