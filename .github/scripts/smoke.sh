#!/usr/bin/env bash
# boots the api, workers and crons against a fresh database and redis, fails if any of them dies....
set -uo pipefail

# the dev logger prints through chalk.visible, which is silent without colors....
export FORCE_COLOR=1

mkdir -p logs/smoke
pids=()
passed=()

# whatever happens, never leave node processes behind....
trap 'kill "${pids[@]}" 2>/dev/null' EXIT

summary() {
  [ -n "${GITHUB_STEP_SUMMARY:-}" ] || return 0
  {
    echo "### Boot smoke test"
    for line in "${passed[@]}"; do echo "- ✅ $line"; done
    [ -n "${1:-}" ] && echo "- ❌ $1"
  } >> "$GITHUB_STEP_SUMMARY"
}

ok() {
  echo "$1"
  passed+=("$1")
}

fail() {
  echo "::error::$1"
  summary "$1"
  for f in logs/smoke/*.log; do echo "----- $f"; tail -n 60 "$f"; done
  exit 1
}

expect() {
  local code
  code=$(curl -s -o /dev/null -w "%{http_code}" "http://localhost:${PORT}$1")
  [ "$code" = "$2" ] || fail "$1 answered $code, expected $2"
  ok "$3"
}

# same commands as the start:* scripts, run directly so kill reaches node and not npm....
node --import tsx src/server.ts > logs/smoke/api.log 2>&1 &
pids+=($!)

# the api only listens after the models are synced....
for _ in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w "%{http_code}" "http://localhost:${PORT}/health")
  [ "$code" = "200" ] && break
  kill -0 "${pids[0]}" 2>/dev/null || fail "voyager-api exited before it was ready"
  sleep 1
done
[ "$code" = "200" ] || fail "voyager-api did not answer /health within 60 seconds"
ok "voyager-api answers /health"

# the models file only logs a failed sync and carries on, so check for the success line too....
grep -q "Models Synced!" logs/smoke/api.log || fail "voyager-api started without syncing the database"
ok "database schema synced"

# calls without credentials must be refused, not crash the server....
expect "/internal/api/v2/releases/latest" 401 "device api refuses a missing token"
expect "/api/v1/workspace/projects" 401 "dashboard api refuses a missing session"
expect "/no-such-route" 404 "unknown routes answer 404"

node --import tsx src/workers.ts > logs/smoke/workers.log 2>&1 &
pids+=($!)
node --import tsx src/crons.ts > logs/smoke/crons.log 2>&1 &
pids+=($!)

sleep 20
names=(voyager-api voyager-workers voyager-crons)
for i in "${!pids[@]}"; do
  kill -0 "${pids[$i]}" 2>/dev/null || fail "${names[$i]} exited during the first 20 seconds"
  grep -q "Models Synced!" "logs/smoke/${names[$i]#voyager-}.log" || fail "${names[$i]} did not sync the database"
  ok "${names[$i]} is running"
done

# the process handlers swallow crashes and keep running, so look for them in the logs....
if grep -aE "UNHANDLED|Redis Failed" logs/smoke/*.log; then
  fail "a service logged an unhandled error or lost redis"
fi
ok "no unhandled errors in the logs"

summary
echo "smoke test passed"
