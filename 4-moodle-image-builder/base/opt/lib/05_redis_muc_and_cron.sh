#!/bin/sh
# Copyright 2022 Google LLC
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
# Rootless in-pod cron validation and Redis MUC (Session + Application)
# store mapping via Moosh. Sourced by /opt/setup_moodle.sh.

moodle_configure_cron() {
  if [ "${MOODLE_ENABLE_IN_POD_CRON:-true}" != "true" ]; then
    echo "In-pod rootless Moodle cron worker disabled (MOODLE_ENABLE_IN_POD_CRON=${MOODLE_ENABLE_IN_POD_CRON})."
    return 0
  fi

  mkdir -p "${MOODLE_DATAROOT_PATH}/log" /tmp/run /tmp/clamav
  echo "Rootless in-pod Moodle cron worker enabled (interval=${MOODLE_CRON_INTERVAL:-60}s, managed by /opt/moodle-cron-loop.sh)."
}

moodle_configure_redis_muc() {
  cache_adjusted=""

  # Redis Session cache store mapping via Moosh
  filename="$MOODLE_DATAROOT_PATH/moosh/.redis-session-mapping-done"
  if [ ! -f "$filename" ] && [ -n "$REDIS_SESSION_IP_AND_PORT" ]; then
    echo "Adding cache redis-store for Session Cache via Moosh ..."
    if [ -n "$REDIS_SESSION_AUTH_STRING" ]; then
      moosh --moodle-path="$MOODLE_PATH" cache-add-redis-store \
        --password "$REDIS_SESSION_AUTH_STRING" \
        --key-prefix "store_session_1_" \
        "Session" \
        "$REDIS_SESSION_IP_AND_PORT"
    else
      moosh --moodle-path="$MOODLE_PATH" cache-add-redis-store \
        --key-prefix "store_session_1_" \
        "Session" \
        "$REDIS_SESSION_IP_AND_PORT"
    fi

    cache_adjusted="true"
    touch "$filename"
    echo "Done adding cache redis-store for Session Cache via Moosh ..."
  fi

  # Redis Application cache store mapping via Moosh
  filename="$MOODLE_DATAROOT_PATH/moosh/.redis-app-mapping-done"
  if [ ! -f "$filename" ] && [ -n "$REDIS_APP_IP_AND_PORT" ]; then
    echo "Adding cache redis-store for Application Cache via Moosh ..."
    if [ -n "$REDIS_APP_AUTH_STRING" ]; then
      moosh --moodle-path="$MOODLE_PATH" cache-add-redis-store \
        --password "$REDIS_APP_AUTH_STRING" \
        --key-prefix "store_app_1_" \
        "Application" \
        "$REDIS_APP_IP_AND_PORT"
    else
      moosh --moodle-path="$MOODLE_PATH" cache-add-redis-store \
        --key-prefix "store_app_1_" \
        "Application" \
        "$REDIS_APP_IP_AND_PORT"
    fi

    cache_adjusted="true"
    touch "$filename"
    echo "Done adding cache redis-store for Application Cache via Moosh ..."
  fi

  if [ -n "$cache_adjusted" ]; then
    echo "Editing mappings in Cache plugin for both Application and Session "
    echo "and mapping them to the appropriate Redis's store ..."
    moosh --moodle-path="$MOODLE_PATH" cache-clear
    moosh --moodle-path="$MOODLE_PATH" cache-edit-mappings \
      --application "Application" \
      --session "Session"
  fi
}
