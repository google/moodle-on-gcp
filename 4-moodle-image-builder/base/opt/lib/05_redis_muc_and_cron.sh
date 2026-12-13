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

moodle_configure_redis_muc_cluster() {
  # Moodle's cachestore_redis requires clustermode=true and newline-separated
  # server entries for Redis Cluster / Valkey Cluster, which moosh's
  # cache-add-redis-store does not pass. Configure the MUC stores natively via
  # core_cache\config_writer and map MODE_SESSION exclusively to Redis so
  # $CFG->enable_read_only_sessions = true works without falling back to the
  # default PHP session store.
  "${PHP_BIN:-php83}" -r '
    define("CLI_SCRIPT", true);
    $moodlepath = getenv("MOODLE_PATH") ?: "/moodleroot-instance1/moodle";
    require($moodlepath . "/config.php");
    require_once($CFG->dirroot . "/cache/stores/redis/lib.php");

    $writer = \core_cache\config_writer::instance();
    $existing = $writer->get_all_stores();
    $appraw = getenv("REDIS_APP_IP_AND_PORT") ?: "";
    $sessraw = getenv("REDIS_SESSION_IP_AND_PORT") ?: "";

    $stores = [
        "Session" => [
            "raw" => $sessraw,
            "auth" => getenv("REDIS_SESSION_AUTH_STRING") ?: "",
            "prefix" => "store_session_1_",
        ],
        "Application" => [
            "raw" => $appraw,
            "auth" => getenv("REDIS_APP_AUTH_STRING") ?: "",
            "prefix" => "store_app_1_",
        ],
    ];

    $configured = [];
    foreach ($stores as $name => $spec) {
        if ($spec["raw"] === "") {
            continue;
        }
        if (isset($existing[$name])) {
            $writer->delete_store_instance($name);
        }
        $iscluster = (strpos($spec["raw"], ",") !== false);
        $cfg = [
            "server" => str_replace(",", "\n", $spec["raw"]),
            "prefix" => $spec["prefix"],
            "password" => $spec["auth"],
            "serializer" => defined("Redis::SERIALIZER_IGBINARY") ? \Redis::SERIALIZER_IGBINARY : \Redis::SERIALIZER_PHP,
            "compressor" => defined("Redis::COMPRESSION_ZSTD") ? \cachestore_redis::COMPRESSOR_PHP_ZSTD : \cachestore_redis::COMPRESSOR_NONE,
            "clustermode" => $iscluster,
            "encryption" => false,
            "cafile" => "",
            "connectiontimeout" => 3,
            "readtimeout" => 3,
        ];
        $writer->add_store_instance($name, "redis", $cfg);
        $configured[$name] = true;
        echo "Configured native MUC Redis store {$name} (clustermode=" . ($iscluster ? "true" : "false") . ")\n";
    }

    $mappings = [
        \core_cache\store::MODE_APPLICATION => isset($configured["Application"]) ? ["Application"] : ["default_application"],
        \core_cache\store::MODE_SESSION => isset($configured["Session"]) ? ["Session"] : ["default_session"],
        \core_cache\store::MODE_REQUEST => ["default_request"],
    ];
    $writer->set_mode_mappings($mappings);
    purge_all_caches();
  '
}

moodle_configure_redis_muc() {
  cache_adjusted=""
  sess_marker="$MOODLE_DATAROOT_PATH/moosh/.redis-session-mapping-done"
  app_marker="$MOODLE_DATAROOT_PATH/moosh/.redis-app-mapping-done"

  # Detect Redis Cluster / Valkey Cluster mode (comma-separated endpoints)
  is_cluster="false"
  case "${REDIS_SESSION_IP_AND_PORT:-},${REDIS_APP_IP_AND_PORT:-}" in
    *,*,*) is_cluster="true" ;;
  esac
  if [ "$is_cluster" = "false" ]; then
    case "${REDIS_SESSION_IP_AND_PORT:-}" in
      *,*) is_cluster="true" ;;
    esac
    case "${REDIS_APP_IP_AND_PORT:-}" in
      *,*) is_cluster="true" ;;
    esac
  fi

  if [ "$is_cluster" = "true" ]; then
    if { [ ! -f "$sess_marker" ] && [ -n "${REDIS_SESSION_IP_AND_PORT:-}" ]; } || \
       { [ ! -f "$app_marker" ] && [ -n "${REDIS_APP_IP_AND_PORT:-}" ]; }; then
      echo "Configuring Moodle MUC Redis/Valkey Cluster stores natively via core_cache\\config_writer ..."
      if moodle_configure_redis_muc_cluster; then
        [ -n "${REDIS_SESSION_IP_AND_PORT:-}" ] && touch "$sess_marker"
        [ -n "${REDIS_APP_IP_AND_PORT:-}" ] && touch "$app_marker"
        echo "Done configuring native MUC Redis/Valkey Cluster stores ..."
      else
        echo "ERROR: Failed to configure native MUC Redis/Valkey Cluster stores." >&2
        return 1
      fi
    fi
    return 0
  fi

  # Single-node Redis Session cache store mapping via Moosh
  if [ ! -f "$sess_marker" ] && [ -n "${REDIS_SESSION_IP_AND_PORT:-}" ]; then
    echo "Adding cache redis-store for Session Cache via Moosh ..."
    if [ -n "${REDIS_SESSION_AUTH_STRING:-}" ]; then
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
    touch "$sess_marker"
    echo "Done adding cache redis-store for Session Cache via Moosh ..."
  fi

  # Single-node Redis Application cache store mapping via Moosh
  if [ ! -f "$app_marker" ] && [ -n "${REDIS_APP_IP_AND_PORT:-}" ]; then
    echo "Adding cache redis-store for Application Cache via Moosh ..."
    if [ -n "${REDIS_APP_AUTH_STRING:-}" ]; then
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
    touch "$app_marker"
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
