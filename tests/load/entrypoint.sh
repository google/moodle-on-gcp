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
set -eu

TASK_IDX="${CLOUD_RUN_TASK_INDEX:-0}"
RUN_ID="${RUN_ID:-manual}"
STAGE_NAME="${STAGE_NAME:-stage}"
SUMMARY_FILE="/tmp/k6-summary-task-${TASK_IDX}.json"

echo "=== Starting Moodle k6 Load Task ${TASK_IDX}/${CLOUD_RUN_TASK_COUNT:-1} (run=${RUN_ID}, stage=${STAGE_NAME}, vus=${TARGET_VUS:-20}) ==="
set +e
k6 run \
  --summary-export="${SUMMARY_FILE}" \
  /scripts/moodle-loadtest.js
K6_RC=$?
set -e

if [ -n "${GCS_RESULTS_BUCKET:-}" ] && [ -f "${SUMMARY_FILE}" ]; then
  echo "Uploading ${SUMMARY_FILE} to gs://${GCS_RESULTS_BUCKET}/${RUN_ID}/task-${TASK_IDX}.json ..."
  TOKEN="$(curl -sf -H 'Metadata-Flavor: Google' \
    'http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token' \
    | sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p')"
  if [ -n "${TOKEN}" ]; then
    OBJ_PATH="$(printf '%s/task-%s.json' "${RUN_ID}" "${TASK_IDX}" | sed 's/\//%2F/g')"
    curl -sf -X POST \
      -H "Authorization: Bearer ${TOKEN}" \
      -H "Content-Type: application/json" \
      --data-binary "@${SUMMARY_FILE}" \
      "https://storage.googleapis.com/upload/storage/v1/b/${GCS_RESULTS_BUCKET}/o?uploadType=media&name=${OBJ_PATH}" >/dev/null
    echo "Uploaded summary cleanly to GCS."
  else
    echo "WARN: Could not obtain metadata token for GCS upload." >&2
  fi
fi

echo "=== K6_EXIT_CODE=${K6_RC} ==="
if [ "${ALLOW_THRESHOLD_EXIT:-true}" = "true" ] && [ "${K6_RC}" -eq 99 ]; then
  exit 0
fi
exit "${K6_RC}"
