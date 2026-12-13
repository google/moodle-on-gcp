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

set -e

SETUP_PID=""
cleanup_bootstrap() {
  if [ -n "$SETUP_PID" ]; then
    kill -TERM "$SETUP_PID" 2>/dev/null || true
    wait "$SETUP_PID" 2>/dev/null || true
  fi
  exit 143
}

trap cleanup_bootstrap TERM INT

/opt/setup_moodle.sh &
SETUP_PID=$!
wait "$SETUP_PID"
SETUP_PID=""

CRON_PID=""
if [ "${MOODLE_ENABLE_IN_POD_CRON:-true}" = "true" ]; then
  /opt/moodle-cron-loop.sh &
  CRON_PID=$!
fi

cleanup_children() {
  if [ -n "$CRON_PID" ]; then
    kill "$CRON_PID" 2>/dev/null || true
  fi
  if [ -f /tmp/run/php-fpm83.pid ]; then
    kill -QUIT "$(cat /tmp/run/php-fpm83.pid)" 2>/dev/null || true
  fi
}

trap cleanup_children TERM INT

/usr/sbin/php-fpm83 --fpm-config /etc/php83/php-fpm.conf
/usr/sbin/nginx -e stderr -g "daemon off;" &
NGINX_PID=$!
wait "$NGINX_PID"
NGINX_STATUS=$?
cleanup_children
exit "$NGINX_STATUS"
