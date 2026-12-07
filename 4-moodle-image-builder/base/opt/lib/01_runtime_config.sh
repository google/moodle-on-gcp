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
# upload/memory overrides, DB driver activation, and Moodle 5.1+ /public
# webroot alignment. Sourced by /opt/setup_moodle.sh.

setupPath() {
  echo "Checking if $1 exists ..."
  if [ ! -d "$1" ]; then
    echo "Does not, creating $1 and adjusting owner and permissions ..."
    mkdir -p "$1"
    chown -R "$2:$3" "$1"
    printf 'Done with setting up %s ...\n\n' "$1"
  else
    echo "Yes! All set with $1 ..."
  fi
}

moodle_init_directories() {
  # Moodle temp paths
  setupPath /tmp/moodle www www
  setupPath /tmp/moodle/localcache www www

  # NGINX temp paths
  setupPath /tmp/nginx www root
  setupPath /tmp/nginx/client_temp www root
  setupPath /tmp/nginx/proxy_temp www root
  setupPath /tmp/nginx/fastcgi_temp www root
  setupPath /tmp/nginx/uwsgi_temp www root
  setupPath /tmp/nginx/scgi_temp www root

  setupPath /etc/nginx root root
  setupPath /etc/php83 root root

  setupPath "$MOODLE_ROOT_PATH" www www
  setupPath "$MOODLE_PATH" www www
  setupPath "$MOODLE_DATAROOT_PATH" www www
  setupPath "$MOODLE_DATAROOT_PATH/log" www www
  setupPath "$MOODLE_DATAROOT_PATH/moosh" www www
}

moodle_configure_nginx_and_php() {
  echo "Checking if NGINX config files exists in nfs ..."
  if [ ! -f "/etc/nginx/nginx.conf" ]; then
    echo "NGINX config files not present..ensuring they are now..."
    sudo -u root cp -R /root/etc/nginx/* /etc/nginx/
    echo "Done ensuring NGINX config files are present.."
  fi
  echo "Done checking if NGINX config files exists in nfs ..."

  echo "Checking if PHP8.3 config files exists in nfs ..."
  if [ ! -f "/etc/php83/php-fpm.conf" ]; then
    echo "PHP8.3 config files not present..ensuring they are now..."
    sudo -u root cp -R /root/etc/php83/* /etc/php83/
    echo "Done ensuring PHP8.3 config files are present.."
  fi
  echo "Done checking if PHP8.3 config files exists in nfs ..."

  echo "Cleaning root's temp files ..."
  rm -rvf /root/etc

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

  # Conditionally enable and verify the PHP database driver matching DB_TYPE ("mysqli" or "pgsql")
  DB_TYPE="${DB_TYPE:-mysqli}"
  if [ "$DB_TYPE" = "pgsql" ]; then
    echo "Configuring PHP 8.3 database extensions for PostgreSQL / AlloyDB (DB_TYPE=pgsql)..."
    export DB_HOST_PORT="${DB_HOST_PORT:-5432}"
    echo "extension=pdo.so" > /etc/php83/conf.d/00_pdo.ini
    echo "extension=pgsql.so" > /etc/php83/conf.d/02_pgsql.ini
    echo "extension=pdo_pgsql.so" > /etc/php83/conf.d/02_pdo_pgsql.ini
    rm -fv /etc/php83/conf.d/01_mysqlnd.ini /etc/php83/conf.d/02_mysqli.ini /etc/php83/conf.d/02_pdo_mysql.ini
    if ! php83 -m | grep -qx "pgsql"; then
      echo "ERROR: DB_TYPE is set to 'pgsql', but the PHP 'pgsql' extension is not loaded!" >&2
      exit 1
    fi
  else
    echo "Configuring PHP 8.3 database extensions for MySQL / Cloud SQL (DB_TYPE=$DB_TYPE)..."
    export DB_HOST_PORT="${DB_HOST_PORT:-3306}"
    echo "extension=pdo.so" > /etc/php83/conf.d/00_pdo.ini
    echo "extension=mysqlnd.so" > /etc/php83/conf.d/01_mysqlnd.ini
    echo "extension=mysqli.so" > /etc/php83/conf.d/02_mysqli.ini
    echo "extension=pdo_mysql.so" > /etc/php83/conf.d/02_pdo_mysql.ini
    rm -fv /etc/php83/conf.d/02_pgsql.ini /etc/php83/conf.d/02_pdo_pgsql.ini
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
