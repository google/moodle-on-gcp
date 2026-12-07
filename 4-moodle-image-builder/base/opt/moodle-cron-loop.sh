#!/bin/sh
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
#
# Rootless in-pod Moodle cron & ad-hoc task worker running as unprivileged
# user `www` (UID 1000). Replaces root /usr/sbin/crond + sudo, prevents
# overlapping runs via flock, and works identically with Regional PD (RWO),
# Filestore (RWX), and readOnlyRootFilesystem: true.

set -u

CRON_INTERVAL="${MOODLE_CRON_INTERVAL:-60}"
FRESHCLAM_INTERVAL="${MOODLE_FRESHCLAM_INTERVAL:-86400}"
PHP_BIN="${PHP_BIN:-/usr/bin/php83}"
RUN_DIR="${MOODLE_RUN_DIR:-/tmp/run}"
CLAMAV_DIR="${MOODLE_CLAMAV_DIR:-/tmp/clamav}"
LAST_FRESHCLAM_FILE="${CLAMAV_DIR}/.last-freshclam"
STOP_REQUESTED=0
SLEEP_PID=""

handle_stop() {
  STOP_REQUESTED=1
  if [ -n "$SLEEP_PID" ]; then
    kill "$SLEEP_PID" 2>/dev/null || true
  fi
}

trap handle_stop TERM INT

mkdir -p "$RUN_DIR" "$CLAMAV_DIR" "${MOODLE_DATAROOT_PATH}/log"

run_cron_tick() {
  if [ -f "${MOODLE_PATH}/admin/cli/cron.php" ]; then
    flock -n "${RUN_DIR}/moodle-cron.lock" \
      "$PHP_BIN" "${MOODLE_PATH}/admin/cli/cron.php" \
      >> "${MOODLE_DATAROOT_PATH}/log/moodle_cron.log" 2>&1 || true
  fi

  if [ -f "${MOODLE_PATH}/admin/cli/adhoc_task.php" ]; then
    flock -n "${RUN_DIR}/moodle-adhoc.lock" \
      "$PHP_BIN" "${MOODLE_PATH}/admin/cli/adhoc_task.php" --execute \
      >> "${MOODLE_DATAROOT_PATH}/log/moodle_task.log" 2>&1 || true
  fi

  if [ -x /usr/bin/freshclam ] && [ -f /etc/clamav/freshclam.conf ]; then
    now_ts="$(date +%s)"
    last_ts=0
    if [ -f "$LAST_FRESHCLAM_FILE" ]; then
      last_ts="$(head -n 1 "$LAST_FRESHCLAM_FILE" 2>/dev/null | tr -cd '0-9')"
      last_ts="${last_ts:-0}"
    fi
    if [ $((now_ts - last_ts)) -ge "$FRESHCLAM_INTERVAL" ]; then
      if flock -n "${RUN_DIR}/freshclam.lock" \
        /usr/bin/freshclam --config-file=/etc/clamav/freshclam.conf --datadir="$CLAMAV_DIR" \
        >> "${MOODLE_DATAROOT_PATH}/log/freshclam.log" 2>&1; then
        printf '%s\n' "$now_ts" > "$LAST_FRESHCLAM_FILE"
      fi
    fi
  fi
}

echo "Starting rootless Moodle cron worker (uid=$(id -u), interval=${CRON_INTERVAL}s) ..."

# Allow one-shot invocation in unit tests via MOODLE_CRON_ONCE=true
if [ "${MOODLE_CRON_ONCE:-false}" = "true" ]; then
  run_cron_tick
  exit 0
fi

while [ "$STOP_REQUESTED" -eq 0 ]; do
  run_cron_tick
  [ "$STOP_REQUESTED" -eq 0 ] || break
  sleep "$CRON_INTERVAL" &
  SLEEP_PID=$!
  wait "$SLEEP_PID" 2>/dev/null || true
  SLEEP_PID=""
done

echo "Rootless Moodle cron worker stopped cleanly."
