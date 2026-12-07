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
# One-shot PVC migration helper for upgrading pre-existing root-owned Moodle
# PersistentVolumes (Filestore NFS or Regional PD) to the sealed rootless
# container image (UID/GID 1000, readOnlyRootFilesystem: true).
#
# Invoked by k8s/jobs/migrate-rootless-pvc.yaml (or locally in unit tests).

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=./lib/01_runtime_config.sh
. "$SCRIPT_DIR/lib/01_runtime_config.sh"

PVC_MOUNT="${PVC_MOUNT:-/mnt/moodleroot}"
MOODLE_ROOT_PATH_NO_SLASH="${MOODLE_ROOT_PATH_NO_SLASH:-moodleroot-instance1}"
TARGET_ROOT="${PVC_MOUNT}/${MOODLE_ROOT_PATH_NO_SLASH}"
TARGET_UID="${TARGET_UID:-1000}"
TARGET_GID="${TARGET_GID:-1000}"
TEMPLATES_PHP_CONFD="${MOODLE_TEMPLATES_DIR:-/usr/share/moodle/templates}/etc/php83/conf.d"

if [ ! -d "$TARGET_ROOT" ]; then
  echo "ERROR: Target Moodle PVC directory '${TARGET_ROOT}' does not exist." >&2
  echo "Check PVC_MOUNT ('${PVC_MOUNT}') and MOODLE_ROOT_PATH_NO_SLASH ('${MOODLE_ROOT_PATH_NO_SLASH}')." >&2
  exit 1
fi

seed_missing_php_confd() {
  confd_dir="$1"
  [ -d "$confd_dir" ] || return 0
  [ -d "$TEMPLATES_PHP_CONFD" ] || return 0

  # Respect existing DB driver selection so we do not re-introduce conflicting pgsql/mysql INIs
  has_pgsql="false"
  if [ -f "$confd_dir/02_pgsql.ini" ] || [ -f "$confd_dir/00_pgsql.ini" ]; then
    has_pgsql="true"
  fi

  for src_ini in "$TEMPLATES_PHP_CONFD"/*.ini; do
    [ -f "$src_ini" ] || continue
    base_ini="$(basename "$src_ini")"
    case "$base_ini" in
      00_pgsql.ini|01_pdo_pgsql.ini|02_pgsql.ini|02_pdo_pgsql.ini)
        [ "$has_pgsql" = "true" ] || continue
        ;;
      01_mysqlnd.ini|02_mysqli.ini|02_pdo_mysql.ini)
        [ "$has_pgsql" = "false" ] || continue
        ;;
    esac
    if [ ! -f "$confd_dir/$base_ini" ]; then
      echo "Seeding missing PHP extension config ${confd_dir}/${base_ini} ..."
      cp -p "$src_ini" "$confd_dir/$base_ini"
    fi
  done
}

migrate_etc_pair() {
  nginx_dir="$1"
  php_dir="$2"

  if [ -d "$nginx_dir" ] || [ -d "$php_dir" ]; then
    echo "Migrating NGINX/PHP-FPM configs (${nginx_dir}, ${php_dir}) for rootless /tmp/run ..."
    moodle_migrate_rootless_configs \
      "${nginx_dir}/nginx.conf" \
      "${php_dir}/php-fpm.conf" \
      "${php_dir}/php-fpm.d/moodle.conf"
    seed_missing_php_confd "${php_dir}/conf.d"
  fi
}

echo "Starting one-shot rootless PVC migration on '${TARGET_ROOT}' (target ${TARGET_UID}:${TARGET_GID}) ..."

# 1. Migrate standard and dedicated-upload NGINX/PHP-FPM configs & missing conf.d INIs
migrate_etc_pair "${TARGET_ROOT}/etc/nginx" "${TARGET_ROOT}/etc/php83"
migrate_etc_pair "${TARGET_ROOT}/etc/nginx-uploads" "${TARGET_ROOT}/etc/php83-uploads"

# 2. Align ownership across config, core, and moodledata trees to UID/GID 1000
for sub in etc/nginx etc/php83 etc/nginx-uploads etc/php83-uploads moodle moodledata; do
  dir_path="${TARGET_ROOT}/${sub}"
  if [ -d "$dir_path" ]; then
    echo "Adjusting ownership to ${TARGET_UID}:${TARGET_GID} on ${dir_path} ..."
    if [ "$(id -u)" -eq 0 ]; then
      chown -R "${TARGET_UID}:${TARGET_GID}" "$dir_path"
    fi
  fi
done

# 3. Ensure writable permissions on config dirs while preserving config.php 0444 protection
for cfg_sub in etc/nginx etc/php83 etc/nginx-uploads etc/php83-uploads; do
  cfg_dir="${TARGET_ROOT}/${cfg_sub}"
  if [ -d "$cfg_dir" ]; then
    find "$cfg_dir" -type d -exec chmod 0755 {} +
    find "$cfg_dir" -type f -exec chmod 0644 {} +
  fi
done

if [ -f "${TARGET_ROOT}/moodle/config.php" ]; then
  chmod 0444 "${TARGET_ROOT}/moodle/config.php"
fi

if [ -d "${TARGET_ROOT}/moodledata" ]; then
  marker="${TARGET_ROOT}/moodledata/.rootless-migrated"
  date -u +"%Y-%m-%dT%H:%M:%SZ" > "$marker"
  if [ "$(id -u)" -eq 0 ]; then
    chown "${TARGET_UID}:${TARGET_GID}" "$marker"
  fi
  chmod 0640 "$marker"
fi

echo "Rootless PVC migration completed successfully for '${TARGET_ROOT}'."
