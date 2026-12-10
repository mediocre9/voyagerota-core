#!/usr/bin/env bash
# boots the api, workers and crons against a fresh database and redis, fails if any of them dies....
set -uo pipefail

# the dev logger prints through chalk.visible, which is silent without colors....
export FORCE_COLOR=1

mkdir -p logs/smoke
fail() {
  echo "::error::$1"
  for f in logs/smoke/*.log; do echo "----- $f"; tail -n 60 "$f"; done
  kill "${pids[@]}" 2>/dev/null
  exit 1
}

# same commands as the start:* scripts, run directly so kill reaches node and not npm....
pids=()
node --import tsx src/server.ts > logs/smoke/api.log 2>&1 &
pids+=($!)

# the api only listens after the models are synced, so a 200 here means the schema was built....
for _ in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w "%{http_code}" "http://localhost:${PORT}/health")
  [ "$code" = "200" ] && break
  kill -0 "${pids[0]}" 2>/dev/null || fail "voyager-api exited before it was ready"
  sleep 1
done
[ "$code" = "200" ] || fail "voyager-api did not answer /health within 60 seconds"
echo "voyager-api is up"

# the models file only logs a failed sync and carries on, so check for the success line too....
grep -q "Models Synced!" logs/smoke/api.log || fail "voyager-api started without syncing the database"
echo "database schema synced"

# a device call without a token must be refused, not crash the server....
code=$(curl -s -o /dev/null -w "%{http_code}" "http://localhost:${PORT}/internal/api/v2/releases/latest")
[ "$code" = "401" ] || fail "device api answered $code without a token, expected 401"
echo "device api refuses a missing token"

node --import tsx src/workers.ts > logs/smoke/workers.log 2>&1 &
pids+=($!)
node --import tsx src/crons.ts > logs/smoke/crons.log 2>&1 &
pids+=($!)

sleep 20
names=(voyager-api voyager-workers voyager-crons)
for i in "${!pids[@]}"; do
  kill -0 "${pids[$i]}" 2>/dev/null || fail "${names[$i]} exited during the first 20 seconds"
  grep -q "Models Synced!" "logs/smoke/${names[$i]#voyager-}.log" || fail "${names[$i]} did not sync the database"
  echo "${names[$i]} is still running"
done

kill "${pids[@]}" 2>/dev/null
echo "smoke test passed"
