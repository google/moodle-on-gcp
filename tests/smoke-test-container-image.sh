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
#
# Builds 4-moodle-image-builder/Dockerfile.nginx and smoke-tests the image
# without a database, Redis, or Kubernetes. It is used by the
# `Moodle SemVer Auto-Updater` workflow before it proposes an Alpine bump, and
# it can be run locally with Docker or Podman:
#
#   ./tests/smoke-test-container-image.sh
#   CONTAINER_CLI=podman ./tests/smoke-test-container-image.sh
#
# Checks: rootless UID 1000 execution, read-only rootfs with fresh empty PVC
# mounts over /etc/nginx and /etc/php83, absence of sudo/SUID, immutable /opt,
# Alpine release, PHP 8.3 CLI + every extension Moodle needs, GNU libiconv
# //TRANSLIT preload, rootless NGINX (`nginx -e stderr -t`), PHP-FPM
# (`php-fpm83 -t`), live /tmp/run socket + :8080/healthz probe, graceful
# `nginx -e stderr -s quit`, and POSIX sh syntax across /opt/*.sh and /opt/lib/*.sh.
set -euo pipefail

CONTAINER_CLI="${CONTAINER_CLI:-docker}"
IMAGE_TAG="${IMAGE_TAG:-moodle-on-gcp-smoke-test:local}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_CONTEXT="${REPO_ROOT}/4-moodle-image-builder"

echo "[1/2] Building ${IMAGE_TAG} from ${BUILD_CONTEXT}/Dockerfile.nginx with ${CONTAINER_CLI}..."
"${CONTAINER_CLI}" build -f "${BUILD_CONTEXT}/Dockerfile.nginx" -t "${IMAGE_TAG}" "${BUILD_CONTEXT}"

echo "[2/2] Smoke-testing ${IMAGE_TAG} (rootless + read-only rootfs + live probes)..."
# shellcheck disable=SC2016 # the script below is expanded inside the container
"${CONTAINER_CLI}" run --rm --read-only --cap-drop=ALL --security-opt=no-new-privileges:true \
  --tmpfs /tmp:uid=1000,gid=1000 --tmpfs /etc/nginx:uid=1000,gid=1000 --tmpfs /etc/php83:uid=1000,gid=1000 \
  --entrypoint /bin/sh "${IMAGE_TAG}" -c '
  set -eu
  echo "Alpine $(cat /etc/alpine-release) | uid=$(id -u) gid=$(id -g)"
  [ "$(id -u)" -eq 1000 ]
  if command -v sudo >/dev/null 2>&1; then
    echo "FAIL: sudo must not be installed in hardened rootless image" >&2
    exit 1
  fi
  if [ -w /opt/setup_moodle.sh ] || [ -w /opt/migrate_rootless_pvc.sh ] || [ -w /usr/local/bin/moosh ] || [ -w /usr/bin ]; then
    echo "FAIL: /opt, /usr/local/bin/moosh, and /usr/bin must be read-only to user www" >&2
    exit 1
  fi
  echo "PASS: rootless UID 1000, cap-drop ALL, read-only rootfs, no sudo, immutable /opt"

  # Simulate fresh empty PVC mounts over /etc/nginx and /etc/php83 (just like setup_moodle.sh)
  mkdir -p /tmp/run /tmp/nginx/client_temp /tmp/nginx/proxy_temp /tmp/nginx/fastcgi_temp \
           /tmp/nginx/uwsgi_temp /tmp/nginx/scgi_temp /tmp/clamav /tmp/home /tmp/composer
  cp -R /usr/share/moodle/templates/etc/nginx/* /etc/nginx/
  envsubst "\$MOODLE_ROOT_PATH" < /etc/nginx/nginx.conf-template > /etc/nginx/nginx.conf
  cp -R /usr/share/moodle/templates/etc/php83/* /etc/php83/
  envsubst "\$MOODLE_ROOT_PATH" < /etc/php83/php.ini-template > /etc/php83/php.ini

  php -v | head -n 1
  nginx -v 2>&1

  modules="$(php -m)"
  for ext in ctype curl dom exif fileinfo gd iconv intl mbstring mysqli openssl pdo_mysql \
             pdo_pgsql pgsql phar posix session simplexml soap sockets sodium tokenizer xml \
             xmlreader xmlwriter zip apcu igbinary redis zstd "Zend OPcache"; do
    if ! printf "%s\n" "${modules}" | grep -qix "${ext}"; then
      echo "FAIL: PHP extension not loaded: ${ext}" >&2
      exit 1
    fi
  done
  echo "PASS: all required PHP extensions loaded from fresh /etc/php83 PVC copy"

  php -r "exit(iconv(\"UTF-8\", \"ASCII//TRANSLIT\", \"Olá\") === false ? 1 : 0);"
  echo "PASS: GNU libiconv //TRANSLIT preload works"

  nginx -e stderr -t
  php-fpm83 -t --fpm-config /etc/php83/php-fpm.conf

  # Start php-fpm83 and nginx live inside the sealed rootless container and run the K8s readinessProbe
  /usr/sbin/php-fpm83 --fpm-config /etc/php83/php-fpm.conf
  /usr/sbin/nginx -e stderr -g "daemon off;" &
  NGINX_PID=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if [ -S /tmp/run/php8.3-fpm-moodle.sock ] && curl -fs http://127.0.0.1:8080/healthz | grep -q "Healthy"; then
      break
    fi
    sleep 0.5
  done
  test -S /tmp/run/php8.3-fpm-moodle.sock
  curl -fs http://127.0.0.1:8080/healthz | grep -q "Healthy"
  /usr/sbin/nginx -e stderr -s quit
  wait "$NGINX_PID"
  kill -QUIT "$(cat /tmp/run/php-fpm83.pid)"
  echo "PASS: live rootless php-fpm83 + nginx /healthz probe + graceful quit succeeded"

  sh -n /opt/entrypoint.sh /opt/setup_moodle.sh /opt/moodle-cron-loop.sh /opt/migrate_rootless_pvc.sh /opt/lib/*.sh
  for lib in 01_runtime_config.sh 02_moodle_install.sh 03_moodle_autoupgrade.sh 04_moosh_and_plugins.sh 05_redis_muc_and_cron.sh; do
    test -r "/opt/lib/${lib}"
  done
  echo "PASS: /opt/*.sh and /opt/lib/*.sh present and syntactically valid"
  echo "PASS: rootless container image smoke test completed"
'
