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
# Runtime directory initialization, NGINX/PHP-FPM templating, dynamic
# upload/memory overrides, rootless PVC config migration, DB driver activation,
# and Moodle 5.1+ /public webroot alignment. Sourced by /opt/setup_moodle.sh.

MOODLE_TEMPLATES_DIR="${MOODLE_TEMPLATES_DIR:-/usr/share/moodle/templates}"

setupPath() {
  echo "Checking if $1 exists ..."
  if [ ! -d "$1" ]; then
    echo "Does not, creating $1 ..."
    mkdir -p "$1"
    if [ "$(id -u)" -eq 0 ] && [ -n "${2:-}" ] && [ -n "${3:-}" ]; then
      chown -R "$2:$3" "$1"
    fi
    printf 'Done with setting up %s ...\n\n' "$1"
  else
    echo "Yes! All set with $1 ..."
  fi
}

moodle_init_directories() {
  # Writable rootless runtime & home paths under /tmp (compatible with readOnlyRootFilesystem: true)
  setupPath /tmp/run www www
  setupPath /tmp/home www www
  setupPath /tmp/composer www www
  setupPath /tmp/clamav www www

  # Moodle temp paths
  setupPath /tmp/moodle www www
  setupPath /tmp/moodle/localcache www www

  # NGINX temp paths
  setupPath /tmp/nginx www www
  setupPath /tmp/nginx/client_temp www www
  setupPath /tmp/nginx/proxy_temp www www
  setupPath /tmp/nginx/fastcgi_temp www www
  setupPath /tmp/nginx/uwsgi_temp www www
  setupPath /tmp/nginx/scgi_temp www www

  setupPath /etc/nginx www www
  setupPath /etc/php83 www www
  setupPath /etc/php83/conf.d www www

  setupPath "$MOODLE_ROOT_PATH" www www
  setupPath "$MOODLE_PATH" www www
  setupPath "$MOODLE_DATAROOT_PATH" www www
  setupPath "$MOODLE_DATAROOT_PATH/log" www www
  setupPath "$MOODLE_DATAROOT_PATH/moosh" www www
}

moodle_migrate_rootless_configs() {
  # Idempotently migrate pre-existing PVC configs created by earlier root-based images
  # so NGINX and PHP-FPM bind PIDs/sockets under /tmp/run without root privileges.
  nginx_conf="${1:-/etc/nginx/nginx.conf}"
  php_fpm_conf="${2:-/etc/php83/php-fpm.conf}"
  php_pool_conf="${3:-/etc/php83/php-fpm.d/moodle.conf}"

  if [ -f "$nginx_conf" ]; then
    sed -i \
      -e 's|^[[:space:]]*pid /run/nginx\.pid;|pid /tmp/run/nginx.pid;|g' \
      -e 's|^[[:space:]]*user www www;|# user www www; # disabled in rootless mode|g' \
      -e 's|^[[:space:]]*access_log on;|      access_log off;|g' \
      -e 's|unix:/var/run/php8\.3-fpm-moodle\.sock|unix:/tmp/run/php8.3-fpm-moodle.sock|g' \
      "$nginx_conf"
  fi

  if [ -f "$php_fpm_conf" ]; then
    sed -i \
      -e 's|^[[:space:]]*pid = run/php-fpm83\.pid|pid = /tmp/run/php-fpm83.pid|g' \
      -e 's|^[[:space:]]*;*error_log = log/php83/error\.log|error_log = /proc/self/fd/2|g' \
      "$php_fpm_conf"
  fi

  if [ -f "$php_pool_conf" ]; then
    sed -i \
      -e 's|^[[:space:]]*listen = /var/run/php8\.3-fpm-moodle\.sock|listen = /tmp/run/php8.3-fpm-moodle.sock|g' \
      -e 's|^[[:space:]]*user = www|; user = www|g' \
      -e 's|^[[:space:]]*group = www|; group = www|g' \
      -e 's|^[[:space:]]*listen\.owner = www|; listen.owner = www|g' \
      -e 's|^[[:space:]]*listen\.group = www|; listen.group = www|g' \
      "$php_pool_conf"
    for fpm_env in DB_PROXY_READ_HOST DB_PROXY_READ_PORT DB_READ_REPLICA_HOST DB_READ_REPLICA_PORT DB_READ_REPLICA_USER DB_READ_REPLICA_PASSWORD; do
      if ! grep -q "^env\[${fpm_env}\]" "$php_pool_conf"; then
        printf 'env[%s] = $%s\n' "$fpm_env" "$fpm_env" >> "$php_pool_conf"
      fi
    done
  fi
}

moodle_check_rootless_pvc_writable() {
  for p in /etc/nginx /etc/php83 /etc/nginx/nginx.conf /etc/php83/php-fpm.conf /etc/php83/php-fpm.d/moodle.conf; do
    if [ -e "$p" ] && [ ! -w "$p" ]; then
      echo "ERROR: Path '${p}' is not writable by uid=$(id -u) (likely a pre-existing root-owned PVC)." >&2
      echo "Run the one-shot migration Job before rolling out the rootless image:" >&2
      echo "  kubectl apply -f k8s/jobs/migrate-rootless-pvc.yaml" >&2
      echo "See docs/security-recommendations.md for Filestore NFS and Regional PD upgrade steps." >&2
      exit 1
    fi
  done
}

moodle_configure_nginx_and_php() {
  moodle_check_rootless_pvc_writable

  echo "Checking if NGINX config files exist in persistent volume ..."
  if [ ! -f "/etc/nginx/nginx.conf" ]; then
    echo "NGINX config files not present; copying defaults from ${MOODLE_TEMPLATES_DIR}/etc/nginx ..."
    cp -R "${MOODLE_TEMPLATES_DIR}/etc/nginx/"* /etc/nginx/
    echo "Done ensuring NGINX config files are present."
  fi

  echo "Checking if PHP 8.3 config files exist in persistent volume ..."
  if [ ! -f "/etc/php83/php-fpm.conf" ]; then
    echo "PHP 8.3 config files not present; copying defaults from ${MOODLE_TEMPLATES_DIR}/etc/php83 ..."
    cp -R "${MOODLE_TEMPLATES_DIR}/etc/php83/"* /etc/php83/
    echo "Done ensuring PHP 8.3 config files are present."
  fi

  # Render templates with envsubst
  if [ -f "/etc/nginx/nginx.conf-template" ]; then
    envsubst '$MOODLE_ROOT_PATH' < /etc/nginx/nginx.conf-template > /etc/nginx/nginx.conf
    rm -rvf /etc/nginx/nginx.conf-template
  fi

  if [ -f "/etc/php83/php.ini-template" ]; then
    envsubst '$MOODLE_ROOT_PATH' < /etc/php83/php.ini-template > /etc/php83/php.ini
    rm -rvf /etc/php83/php.ini-template
  fi

  # Dynamic PHP and NGINX overrides for specialized deployments (e.g., upload pods).
  # Must execute immediately after envsubst, before NGINX and PHP-FPM start.
  EFFECTIVE_UPLOAD_MAX_FILESIZE="${PHP_UPLOAD_MAX_FILESIZE:-$UPLOAD_MAX_FILESIZE}"
  EFFECTIVE_POST_MAX_SIZE="${PHP_POST_MAX_SIZE:-$POST_MAX_SIZE}"
  EFFECTIVE_CLIENT_MAX_BODY_SIZE="${NGINX_CLIENT_MAX_BODY_SIZE:-$CLIENT_MAX_BODY_SIZE}"

  if [ -n "$PHP_MEMORY_LIMIT" ]; then
    echo "Adjusting PHP memory_limit to $PHP_MEMORY_LIMIT..."
    sed -i "s/^memory_limit = .*/memory_limit = $PHP_MEMORY_LIMIT/" /etc/php83/php.ini
  fi

  if [ -n "$EFFECTIVE_UPLOAD_MAX_FILESIZE" ]; then
    echo "Adjusting PHP upload_max_filesize to $EFFECTIVE_UPLOAD_MAX_FILESIZE..."
    sed -i "s/^upload_max_filesize = .*/upload_max_filesize = $EFFECTIVE_UPLOAD_MAX_FILESIZE/" /etc/php83/php.ini
  fi

  if [ -n "$EFFECTIVE_POST_MAX_SIZE" ]; then
    echo "Adjusting PHP post_max_size to $EFFECTIVE_POST_MAX_SIZE..."
    sed -i "s/^post_max_size = .*/post_max_size = $EFFECTIVE_POST_MAX_SIZE/" /etc/php83/php.ini
  fi

  if [ -n "$PHP_MAX_EXECUTION_TIME" ]; then
    echo "Adjusting PHP max_execution_time to $PHP_MAX_EXECUTION_TIME..."
    sed -i "s/^max_execution_time = .*/max_execution_time = $PHP_MAX_EXECUTION_TIME/" /etc/php83/php.ini
    sed -i "s/^request_terminate_timeout = .*/request_terminate_timeout = $PHP_MAX_EXECUTION_TIME/" /etc/php83/php-fpm.d/moodle.conf
  fi

  if [ -n "$PHP_MAX_INPUT_TIME" ]; then
    echo "Adjusting PHP max_input_time to $PHP_MAX_INPUT_TIME..."
    sed -i "s/^max_input_time = .*/max_input_time = $PHP_MAX_INPUT_TIME/" /etc/php83/php.ini
  fi

  if [ -n "$EFFECTIVE_CLIENT_MAX_BODY_SIZE" ]; then
    echo "Adjusting NGINX client_max_body_size to $EFFECTIVE_CLIENT_MAX_BODY_SIZE..."
    sed -i "s/^[[:space:]#]*client_max_body_size .*/    client_max_body_size $EFFECTIVE_CLIENT_MAX_BODY_SIZE;/" /etc/nginx/nginx.conf
  fi

  if [ -n "$PHP_FPM_MAX_CHILDREN" ]; then
    echo "Adjusting PHP-FPM pm.max_children to $PHP_FPM_MAX_CHILDREN..."
    sed -i "s/^pm\.max_children = .*/pm.max_children = $PHP_FPM_MAX_CHILDREN/" /etc/php83/php-fpm.d/moodle.conf
  fi

  # Ensure existing PVC configs are aligned with rootless /tmp/run PIDs and sockets
  moodle_migrate_rootless_configs /etc/nginx/nginx.conf /etc/php83/php-fpm.conf /etc/php83/php-fpm.d/moodle.conf

  # Conditionally enable and verify the PHP database driver matching DB_TYPE ("mysqli" or "pgsql")
  DB_TYPE="${DB_TYPE:-mysqli}"
  if [ "$DB_TYPE" = "pgsql" ]; then
    echo "Configuring PHP 8.3 database extensions for PostgreSQL / AlloyDB (DB_TYPE=pgsql)..."
    export DB_HOST_PORT="${DB_HOST_PORT:-5432}"
    rm -fv /etc/php83/conf.d/00_pgsql.ini /etc/php83/conf.d/01_pdo_pgsql.ini \
           /etc/php83/conf.d/01_mysqlnd.ini /etc/php83/conf.d/02_mysqli.ini /etc/php83/conf.d/02_pdo_mysql.ini
    echo "extension=pdo.so" > /etc/php83/conf.d/00_pdo.ini
    echo "extension=pgsql.so" > /etc/php83/conf.d/02_pgsql.ini
    echo "extension=pdo_pgsql.so" > /etc/php83/conf.d/02_pdo_pgsql.ini
    if ! php83 -m | grep -qx "pgsql"; then
      echo "ERROR: DB_TYPE is set to 'pgsql', but the PHP 'pgsql' extension is not loaded!" >&2
      exit 1
    fi
  else
    echo "Configuring PHP 8.3 database extensions for MySQL / Cloud SQL (DB_TYPE=$DB_TYPE)..."
    export DB_HOST_PORT="${DB_HOST_PORT:-3306}"
    rm -fv /etc/php83/conf.d/00_pgsql.ini /etc/php83/conf.d/01_pdo_pgsql.ini \
           /etc/php83/conf.d/02_pgsql.ini /etc/php83/conf.d/02_pdo_pgsql.ini
    echo "extension=pdo.so" > /etc/php83/conf.d/00_pdo.ini
    echo "extension=mysqlnd.so" > /etc/php83/conf.d/01_mysqlnd.ini
    echo "extension=mysqli.so" > /etc/php83/conf.d/02_mysqli.ini
    echo "extension=pdo_mysql.so" > /etc/php83/conf.d/02_pdo_mysql.ini
    if ! php83 -m | grep -qx "mysqli"; then
      echo "ERROR: DB_TYPE is set to '$DB_TYPE', but the PHP 'mysqli' extension is not loaded!" >&2
      exit 1
    fi
  fi
}

moodle_align_nginx_public_webroot() {
  # Moodle 5.1+ serves web-accessible files from $MOODLE_PATH/public (MDL-83424).
  # Automatically point NGINX root to $MOODLE_PATH/public when present, while
  # maintaining backward compatibility with Moodle <= 5.0 ($MOODLE_PATH).
  if [ -d "$MOODLE_PATH/public" ] && [ -f "/etc/nginx/nginx.conf" ]; then
    sed -i "s|root ${MOODLE_ROOT_PATH}/moodle;|root ${MOODLE_ROOT_PATH}/moodle/public;|g" /etc/nginx/nginx.conf
  fi
}
