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
# In-pod Moodle crontab registration and Redis MUC (Session + Application)
# store mapping via Moosh. Sourced by /opt/setup_moodle.sh.

moodle_configure_cron() {
  if [ "${MOODLE_ENABLE_IN_POD_CRON:-true}" != "true" ]; then
    echo "Skipping in-pod crontab setup (MOODLE_ENABLE_IN_POD_CRON=${MOODLE_ENABLE_IN_POD_CRON})."
    return 0
  fi

  echo "Adding cron entries for Moodle's cron and AdHoc Tasks ..."
  echo "*/1 * * * * /usr/bin/sudo -u www /usr/bin/php83 $MOODLE_PATH/admin/cli/cron.php >> $MOODLE_DATAROOT_PATH/log/moodle_cron.log 2>&1" > /var/spool/cron/crontabs/root
  echo "*/1 * * * * /usr/bin/sudo -u www /usr/bin/php83 $MOODLE_PATH/admin/cli/adhoc_task.php --execute >> $MOODLE_DATAROOT_PATH/log/moodle_task.log 2>&1" >> /var/spool/cron/crontabs/root
  echo "0 0 * * * /usr/bin/freshclam >> $MOODLE_DATAROOT_PATH/log/freshclam.log 2>&1" >> /var/spool/cron/crontabs/root
}

moodle_configure_redis_muc() {
  cache_adjusted=""

  # Redis Session cache store mapping via Moosh
  filename="$MOODLE_DATAROOT_PATH/moosh/.redis-session-mapping-done"
  if [ ! -f "$filename" ] && [ -n "$REDIS_SESSION_IP_AND_PORT" ]; then
    echo "Adding cache redis-store for Session Cache via Moosh ..."
    if [ -n "$REDIS_SESSION_AUTH_STRING" ]; then
      sudo -u www moosh --moodle-path="$MOODLE_PATH" cache-add-redis-store \
        --password "$REDIS_SESSION_AUTH_STRING" \
        --key-prefix "store_session_1_" \
        "Session" \
        "$REDIS_SESSION_IP_AND_PORT"
    else
      sudo -u www moosh --moodle-path="$MOODLE_PATH" cache-add-redis-store \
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
      sudo -u www moosh --moodle-path="$MOODLE_PATH" cache-add-redis-store \
        --password "$REDIS_APP_AUTH_STRING" \
        --key-prefix "store_app_1_" \
        "Application" \
        "$REDIS_APP_IP_AND_PORT"
    else
      sudo -u www moosh --moodle-path="$MOODLE_PATH" cache-add-redis-store \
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
    sudo -u www moosh --moodle-path="$MOODLE_PATH" cache-clear
    sudo -u www moosh --moodle-path="$MOODLE_PATH" cache-edit-mappings \
      --application "Application" \
      --session "Session"
  fi
}
