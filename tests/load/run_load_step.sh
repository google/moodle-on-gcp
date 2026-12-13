#!/bin/bash
# Copyright 2026 Google LLC
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
set -euo pipefail

# Execute one Cloud Run Job k6 load-test step while sampling GKE, PHP-FPM,
# MySQL, and Memorystore Valkey/Redis telemetry and auditing DB write deltas.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PROJECT_ID="${PROJECT_ID:?PROJECT_ID is required}"
REGION="${REGION:-us-central1}"
JOB_NAME="${JOB_NAME:-moodle-k6-runner}"
RESULTS_BUCKET="${RESULTS_BUCKET:?RESULTS_BUCKET is required}"
RUN_ID="${RUN_ID:?RUN_ID is required}"
STAGE_NAME="${STAGE_NAME:?STAGE_NAME is required}"
USER_PASSWORD="${USER_PASSWORD:?USER_PASSWORD is required}"
MOODLE_NAMESPACE="${MOODLE_NAMESPACE:-moodle}"
MOODLE_PATH="${MOODLE_PATH:-/moodleroot-instance1/moodle}"
TASKS="${TASKS:-1}"
VUS_PER_TASK="${VUS_PER_TASK:-20}"
RAMP_UP="${RAMP_UP:-30s}"
HOLD_DURATION="${HOLD_DURATION:-2m}"
RAMP_DOWN="${RAMP_DOWN:-15s}"
THINK_TIME_MIN="${THINK_TIME_MIN:-2}"
THINK_TIME_MAX="${THINK_TIME_MAX:-5}"
SMOKE_MODE="${SMOKE_MODE:-false}"
OUT_DIR="${OUT_DIR:-./load-results/${RUN_ID}}"

mkdir -p "$OUT_DIR"
POD="$(kubectl get pods -n "$MOODLE_NAMESPACE" -l app.kubernetes.io/name=moodle -o jsonpath='{.items[0].metadata.name}')"

db_snapshot() {
  kubectl exec -n "$MOODLE_NAMESPACE" "$POD" -- env MOODLE_PATH="$MOODLE_PATH" php83 -r '
    define("CLI_SCRIPT", true);
    require(getenv("MOODLE_PATH") . "/config.php");
    $counts = [
      "choice_answers" => (int)$DB->count_records("choice_answers"),
      "forum_posts" => (int)$DB->count_records("forum_posts"),
      "quiz_attempts_finished" => (int)$DB->count_records("quiz_attempts", ["state" => "finished"]),
      "quiz_attempts_total" => (int)$DB->count_records("quiz_attempts"),
      "completions" => (int)$DB->count_records("course_modules_completion"),
    ];
    $status = [];
    foreach (["Threads_connected","Threads_running","Max_used_connections","Questions","Slow_queries","Innodb_row_lock_waits"] as $k) {
      $r = $DB->get_record_sql("SHOW GLOBAL STATUS LIKE ?", [$k]);
      $status[$k] = $r ? (int)$r->value : 0;
    }
    echo json_encode(["counts" => $counts, "mysql" => $status]) . "\n";
  ' 2>/dev/null || echo '{"counts":{},"mysql":{}}'
}

sample_telemetry() {
  local ts top_line fpm_json mysql_valkey
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  top_line="$(kubectl top pod -n "$MOODLE_NAMESPACE" "$POD" --no-headers 2>/dev/null | awk '{print $2","$3}' || echo 'n/a,n/a')"
  fpm_json="$(kubectl exec -n "$MOODLE_NAMESPACE" "$POD" -- curl -sf --max-time 3 'http://127.0.0.1:8080/fpm-status?json' 2>/dev/null || echo '{}')"
  mysql_valkey="$(kubectl exec -n "$MOODLE_NAMESPACE" "$POD" -- env MOODLE_PATH="$MOODLE_PATH" php83 -r '
    define("CLI_SCRIPT", true);
    require(getenv("MOODLE_PATH") . "/config.php");
    $m = [];
    foreach (["Threads_connected","Threads_running","Questions","Innodb_row_lock_waits"] as $k) {
      $r = $DB->get_record_sql("SHOW GLOBAL STATUS LIKE ?", [$k]);
      $m[$k] = $r ? (int)$r->value : 0;
    }
    $valkey_ops = 0; $valkey_mem_mb = 0.0; $valkey_hits = 0; $valkey_misses = 0;
    $host = getenv("REDIS_SESSION_ID_HOST");
    if ($host) {
      $first = explode(",", $host)[0];
      try {
        $rc = new RedisCluster(null, [$first]);
        foreach ($rc->_masters() as $master) {
          $st = $rc->info($master, "stats");
          $mem = $rc->info($master, "memory");
          $valkey_ops += (int)($st["instantaneous_ops_per_sec"] ?? 0);
          $valkey_hits += (int)($st["keyspace_hits"] ?? 0);
          $valkey_misses += (int)($st["keyspace_misses"] ?? 0);
          $valkey_mem_mb += ((int)($mem["used_memory"] ?? 0)) / 1048576.0;
        }
      } catch (Throwable $e) {}
    }
    echo json_encode(["mysql"=>$m,"valkey"=>["ops_sec"=>$valkey_ops,"mem_mb"=>round($valkey_mem_mb,1),"hits"=>$valkey_hits,"misses"=>$valkey_misses]]);
  ' 2>/dev/null || echo '{}')"
  printf '{"ts":"%s","pod_top":"%s","fpm":%s,"backend":%s}\n' "$ts" "$top_line" "$fpm_json" "$mysql_valkey" >> "$OUT_DIR/telemetry.jsonl"
}

echo "=== [${RUN_ID}] Stage=${STAGE_NAME} | Tasks=${TASKS} x ${VUS_PER_TASK} VUs = $((TASKS * VUS_PER_TASK)) total VUs (smoke=${SMOKE_MODE}) ==="
db_snapshot > "$OUT_DIR/db_before.json"

gcloud run jobs update "$JOB_NAME" \
  --project="$PROJECT_ID" \
  --region="$REGION" \
  --tasks="$TASKS" \
  --parallelism="$TASKS" \
  --task-timeout=25m \
  --max-retries=0 \
  --set-env-vars="RUN_ID=${RUN_ID},STAGE_NAME=${STAGE_NAME},TARGET_VUS=${VUS_PER_TASK},RAMP_UP=${RAMP_UP},HOLD_DURATION=${HOLD_DURATION},RAMP_DOWN=${RAMP_DOWN},THINK_TIME_MIN=${THINK_TIME_MIN},THINK_TIME_MAX=${THINK_TIME_MAX},SMOKE_MODE=${SMOKE_MODE},GCS_RESULTS_BUCKET=${RESULTS_BUCKET},USER_PASSWORD=${USER_PASSWORD}" \
  --quiet >/dev/null

EXEC_NAME="$(gcloud run jobs execute "$JOB_NAME" \
  --project="$PROJECT_ID" \
  --region="$REGION" \
  --async \
  --format='value(metadata.name)')"
echo "Started Cloud Run Job execution: ${EXEC_NAME}"

: > "$OUT_DIR/telemetry.jsonl"
while true; do
  STATUS="$(gcloud run jobs executions describe "$EXEC_NAME" \
    --project="$PROJECT_ID" \
    --region="$REGION" \
    --format='value(status.conditions[0].status,status.runningCount,status.succeededCount,status.failedCount)' 2>/dev/null || echo 'Unknown')"
  echo "[$(date -u +%H:%M:%SZ)] Execution ${EXEC_NAME}: ${STATUS}"
  sample_telemetry
  if echo "$STATUS" | grep -qE '^(True|False)\b'; then
    break
  fi
  sleep 15
done

db_snapshot > "$OUT_DIR/db_after.json"

echo "Downloading k6 task summaries from gs://${RESULTS_BUCKET}/${RUN_ID}/ ..."
gcloud storage cp "gs://${RESULTS_BUCKET}/${RUN_ID}/task-*.json" "$OUT_DIR/" --quiet

echo "=== [${RUN_ID}] Aggregated k6 Results ==="
python3 "$SCRIPT_DIR/aggregate_k6.py" "$OUT_DIR" "$OUT_DIR/summary.json"

echo "=== [${RUN_ID}] Verified MySQL Write Deltas & Peak Telemetry ==="
python3 - "$OUT_DIR" <<'PYEOF'
import json, sys, os
d = sys.argv[1]
b = json.load(open(os.path.join(d, "db_before.json")))
a = json.load(open(os.path.join(d, "db_after.json")))
deltas = {k: a.get("counts", {}).get(k, 0) - b.get("counts", {}).get(k, 0) for k in a.get("counts", {})}
sql_q_delta = a.get("mysql", {}).get("Questions", 0) - b.get("mysql", {}).get("Questions", 0)
lock_delta = a.get("mysql", {}).get("Innodb_row_lock_waits", 0) - b.get("mysql", {}).get("Innodb_row_lock_waits", 0)

peak_cpu_m = 0; peak_mem_mi = 0; peak_fpm_active = 0; peak_fpm_queue = 0; max_children_reached = 0
peak_sql_running = 0; peak_sql_conn = 0; peak_valkey_ops = 0; peak_valkey_mem = 0.0
for line in open(os.path.join(d, "telemetry.jsonl")):
    line = line.strip()
    if not line:
        continue
    try:
        row = json.loads(line)
    except Exception:
        continue
    pt = row.get("pod_top", "n/a,n/a").split(",")
    if len(pt) == 2 and pt[0].endswith("m"):
        peak_cpu_m = max(peak_cpu_m, int(pt[0][:-1]))
    if len(pt) == 2 and pt[1].endswith("Mi"):
        peak_mem_mi = max(peak_mem_mi, int(pt[1][:-2]))
    fpm = row.get("fpm") or {}
    peak_fpm_active = max(peak_fpm_active, int(fpm.get("active processes", 0) or 0))
    peak_fpm_queue = max(peak_fpm_queue, int(fpm.get("max listen queue", 0) or 0))
    max_children_reached = max(max_children_reached, int(fpm.get("max children reached", 0) or 0))
    be = row.get("backend") or {}
    my = be.get("mysql") or {}
    peak_sql_running = max(peak_sql_running, int(my.get("Threads_running", 0) or 0))
    peak_sql_conn = max(peak_sql_conn, int(my.get("Threads_connected", 0) or 0))
    vk = be.get("valkey") or {}
    peak_valkey_ops = max(peak_valkey_ops, int(vk.get("ops_sec", 0) or 0))
    peak_valkey_mem = max(peak_valkey_mem, float(vk.get("mem_mb", 0.0) or 0.0))

out = {
    "db_write_deltas": deltas,
    "mysql_questions_delta": sql_q_delta,
    "mysql_row_lock_waits_delta": lock_delta,
    "peaks": {
        "pod_cpu_millicores": peak_cpu_m,
        "pod_memory_mi": peak_mem_mi,
        "fpm_active_processes": peak_fpm_active,
        "fpm_max_listen_queue": peak_fpm_queue,
        "fpm_max_children_reached": max_children_reached,
        "mysql_threads_connected": peak_sql_conn,
        "mysql_threads_running": peak_sql_running,
        "valkey_ops_per_sec": peak_valkey_ops,
        "valkey_used_mem_mb": peak_valkey_mem,
    },
}
with open(os.path.join(d, "telemetry_summary.json"), "w") as fh:
    json.dump(out, fh, indent=2)
print(json.dumps(out, indent=2))
PYEOF
