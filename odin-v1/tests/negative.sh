#!/usr/bin/env bash
set -euo pipefail
dir=$(mktemp -d .raven/test.XXXXXX)
trap 'rm -rf "$dir"' EXIT
expect_failure() {
  local pattern=$1
  shift
  if "$@" >"$dir/log" 2>&1; then
    echo "Unexpected success: $*" >&2
    exit 1
  fi
  grep -E "$pattern" "$dir/log" || { cat "$dir/log"; exit 1; }
}
trace=$dir/fixture.itf.json
cat > "$trace" <<'JSON'
{"states":[{"op":"init","value":0,"amount":0},{"op":"add","amount":{"#bigint":"5"},"value":5},{"op":"add","amount":4,"value":9},{"op":"add","amount":3,"value":10},{"op":"reset","amount":0,"value":0}]}
JSON
.raven/replay "$trace"
sed 's/"value":10/"value":12/' "$trace" > "$dir/bad.json"
expect_failure 'step 3 action add' .raven/replay "$dir/bad.json"
node quint-odin/shrink.mjs "$dir/bad.json" "$dir/short.json"
node -e "if (require(process.argv[1]).states.length !== 4) process.exit(1)" "$PWD/$dir/short.json"
expect_failure "step 3 action add" .raven/replay "$dir/short.json"
sed 's/"add"/"unknown"/' "$trace" > "$dir/bad.json"
expect_failure 'step 1 action unknown' .raven/replay "$dir/bad.json"
sed 's/"5"/"18446744073709551621"/' "$trace" > "$dir/bad.json"
expect_failure 'step 1 action add' .raven/replay "$dir/bad.json"
echo '{"states":[]}' > "$dir/bad.json"
expect_failure 'missing states' .raven/replay "$dir/bad.json"
echo 'theorem unfinished : False := by sorry' > "$dir/Bad.lean"
expect_failure 'sorry' scripts/raven-lean prove "$dir/Bad.lean"
sed 's/value <= 10/value < 0/' specs/counter.qnt > "$dir/counter.qnt"
expect_failure 'violation|invariant' scripts/raven-quint simulate "$dir/counter.qnt" safe 1 2 42
