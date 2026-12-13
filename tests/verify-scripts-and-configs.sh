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

set -eo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

echo "=== [1/6] Validating Bash & POSIX sh syntax across all scripts ==="
bash -n 0-infra/*.sh 0-infra/terraform/scripts/*.sh 4-moodle-image-builder/build-nginx-based-image.sh k8s/create-overlay.sh tests/load/run_load_step.sh
sh -n 4-moodle-image-builder/scripts/*.sh 4-moodle-image-builder/base/opt/*.sh 4-moodle-image-builder/base/opt/lib/*.sh tests/load/entrypoint.sh
python3 -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' tests/load/aggregate_k6.py
echo "PASS: All shell and Python helper scripts passed syntax validation."

echo "=== [2/6] Validating all Kubernetes YAML manifests and Kustomize overlays ==="
python3 - <<'PYEOF'
import glob, yaml

yaml_files = sorted(glob.glob("**/*.yaml", recursive=True))
checked = 0
for f in yaml_files:
    if f.startswith("openwiki/") or f.startswith("graphify-out/") or f.startswith("k8s/overlays/local/") or "-ernani." in f:
        continue
    raw = open(f, encoding="utf-8").read().replace("<CERT-LIST>", "[moodle-managed-cert]")
    list(yaml.safe_load_all(raw))
    checked += 1
print(f"PASS: Validated {checked} YAML files successfully.")
PYEOF

if command -v kubectl >/dev/null 2>&1; then
  for overlay in k8s/base k8s/overlays/default k8s/overlays/regional-pd k8s/overlays/gke-standard-nfs-ganesha k8s/overlays/production-ha k8s/overlays/sample-pt-br; do
    kubectl kustomize "$overlay" >/dev/null
  done
  # Verify Regional PD overlay removes HPA, forces single-replica RWO deployment, and includes ProxySQL by default
  REG_PD_RENDERED="$(kubectl kustomize k8s/overlays/regional-pd)"
  if [[ "$REG_PD_RENDERED" == *'kind: HorizontalPodAutoscaler'* ]]; then
    echo "FAIL: k8s/overlays/regional-pd must not render HorizontalPodAutoscaler (RWO storage)." >&2
    exit 1
  fi
  [[ "$REG_PD_RENDERED" == *'claimName: pvc-regional-pd'* ]]
  [[ "$REG_PD_RENDERED" == *'replicas: 1'* ]]
  [[ "$REG_PD_RENDERED" == *'name: moodle-proxysql'* ]]
  [[ "$REG_PD_RENDERED" == *'value: moodle-proxysql'* ]]

  # Verify gke-standard-nfs-ganesha overlay keeps HPA, mounts RWX pvc-nfs-ganesha, enables DAC_READ_SEARCH on NFS pod only, and includes ProxySQL
  GANESHA_RENDERED="$(kubectl kustomize k8s/overlays/gke-standard-nfs-ganesha)"
  [[ "$GANESHA_RENDERED" == *'kind: HorizontalPodAutoscaler'* ]]
  [[ "$GANESHA_RENDERED" == *'name: moodle-nfs-ganesha'* ]]
  [[ "$GANESHA_RENDERED" == *'claimName: pvc-nfs-ganesha'* ]]
  [[ "$GANESHA_RENDERED" == *'DAC_READ_SEARCH'* ]]
  [[ "$GANESHA_RENDERED" == *'name: moodle-proxysql'* ]]

  # Verify production-ha overlay wires uploads, ProxySQL (for both web & uploads), Ingress upload routes, and SSL redirect
  PROD_HA_RENDERED="$(kubectl kustomize k8s/overlays/production-ha)"
  [[ "$PROD_HA_RENDERED" == *'name: moodle-deployment-uploads'* ]]
  [[ "$PROD_HA_RENDERED" == *'name: moodle-proxysql'* ]]
  [[ "$PROD_HA_RENDERED" == *'path: /webservice/upload.php'* ]]
  [[ "$PROD_HA_RENDERED" == *'moodle-google-managed-certificate'* ]]

  # Verify sample-pt-br overlay applies pt_BR localization
  PT_BR_RENDERED="$(kubectl kustomize k8s/overlays/sample-pt-br)"
  [[ "$PT_BR_RENDERED" == *'MOODLE_LANGUAGE: pt_BR'* ]]
  echo "PASS: All Kustomize overlays rendered and verified with kubectl kustomize."
else
  echo "SKIP: kubectl not found in PATH; skipping kubectl kustomize render checks."
fi

echo "=== [3/6] Verifying setup_moodle.sh, opt/lib/*.sh & config.php.template security & performance invariants ==="
SETUP_RUNTIME_LIB="4-moodle-image-builder/base/opt/lib/01_runtime_config.sh"
SETUP_INSTALL_LIB="4-moodle-image-builder/base/opt/lib/02_moodle_install.sh"
SETUP_AUTOUPG_LIB="4-moodle-image-builder/base/opt/lib/03_moodle_autoupgrade.sh"
SETUP_MOOSH_LIB="4-moodle-image-builder/base/opt/lib/04_moosh_and_plugins.sh"
SETUP_REDIS_CRON_LIB="4-moodle-image-builder/base/opt/lib/05_redis_muc_and_cron.sh"

# 1. Verify least-privilege permissions (0755/0644 on MOODLE_PATH, 0750/0640 on MOODLE_DATAROOT_PATH) and '+' batching
grep -q 'find "\$MOODLE_PATH" -type d -exec chmod 0755 {} +' "$SETUP_INSTALL_LIB"
grep -q 'find "\$MOODLE_DATAROOT_PATH" -type d -exec chmod 0750 {} +' "$SETUP_INSTALL_LIB"
grep -q 'find "\$MOODLE_PATH" -type f -exec chmod 0644 {} +' "$SETUP_INSTALL_LIB"
grep -q 'find "\$MOODLE_DATAROOT_PATH" -type f -exec chmod 0640 {} +' "$SETUP_INSTALL_LIB"

# 2. Verify DB_READ_REPLICA_PASSWORD is read via getenv() rather than interpolated in plaintext via sed
if grep -q "\$DB_READ_REPLICA_PASSWORD'" "$SETUP_INSTALL_LIB"; then
  echo "FAIL: DB_READ_REPLICA_PASSWORD should not be interpolated as a raw string in sed." >&2
  exit 1
fi
grep -q "getenv('\\\\''DB_READ_REPLICA_PASSWORD'\\\\'')" "$SETUP_INSTALL_LIB"

# 3. Verify SMTP_PASSWORD is not passed as a plaintext --set CLI argument
if grep -rq -- '--name=smtppass --set=' 4-moodle-image-builder/base/opt/; then
  echo "FAIL: SMTP_PASSWORD must not be passed via --set CLI argument." >&2
  exit 1
fi

# 4. Verify publicpaths.php port 8080 adjustment is active
grep -q 'http:\\/\\/localhost:8080' "$SETUP_INSTALL_LIB"

# 5. Verify MOODLE_SHA256 and MOOSH_SHA256 checksum verification support
grep -q 'MOODLE_SHA256' "$SETUP_INSTALL_LIB"
grep -q 'MOOSH_SHA256' "$SETUP_MOOSH_LIB"
grep -q 'sha256sum -c -' "$SETUP_INSTALL_LIB"
grep -q 'sha256sum -c -' "$SETUP_MOOSH_LIB"

# 6. Verify config.php.bak cleanup and NGINX .bak / fpm-status ACL / X-Accel-Redirect (^~) / Cloud CDN yui_combo hardening
grep -q 'rm -fv "\$MOODLE_PATH/config.php.bak"' "$SETUP_INSTALL_LIB"
for nginx_cfg in 4-moodle-image-builder/base/etc/nginx/nginx.conf 4-moodle-image-builder/base/etc/nginx/nginx.conf-template; do
  grep -q '\\.bak\$)' "$nginx_cfg"
  grep -q 'location \^~ /localcachedir/' "$nginx_cfg"
  grep -q 'location \^~ /dataroot/' "$nginx_cfg"
  grep -q 'yui_combo' "$nginx_cfg"
  grep -q 'keepalive_timeout 650;' "$nginx_cfg"
  grep -q 'fastcgi_buffers 32 32k;' "$nginx_cfg"
  if grep -q '#allow 127.0.0.1;' "$nginx_cfg" || grep -q '#deny all;' "$nginx_cfg"; then
    echo "FAIL: fpm-status/fpm-ping ACL is still commented out in $nginx_cfg" >&2
    exit 1
  fi
done
for php_cfg in 4-moodle-image-builder/base/etc/php83/php.ini 4-moodle-image-builder/base/etc/php83/php.ini-template; do
  grep -q 'opcache.max_accelerated_files=32531' "$php_cfg"
  grep -q 'opcache.memory_consumption=256' "$php_cfg"
  grep -q 'opcache.revalidate_freq=60' "$php_cfg"
  grep -q 'opcache.enable_file_override=1' "$php_cfg"
  grep -q 'realpath_cache_size = 16384k' "$php_cfg"
done
grep -q '^env\[DB_PROXY_READ_HOST\] = \$DB_PROXY_READ_HOST$' 4-moodle-image-builder/base/etc/php83/php-fpm.d/moodle.conf

# 7. Verify local_redislock pre-autoloader file check in config.php.template, direct public/local extraction, and RWX bootstrap leader lock
grep -q "is_readable(__DIR__ . '/public/local/redislock/classes/lock/redis_lock_factory.php')" 4-moodle-image-builder/config.php.template
grep -q 'REDISLOCK_TARGET_DIR="\$MOODLE_PATH/public/local/redislock"' "$SETUP_MOOSH_LIB"
grep -q '\.moodle-bootstrap\.lock' 4-moodle-image-builder/base/opt/setup_moodle.sh
grep -q '\.moodle-bootstrap-done' 4-moodle-image-builder/base/opt/setup_moodle.sh
echo "PASS: setup_moodle.sh, opt/lib/*.sh & config.php.template security & performance invariants verified."

echo "=== [4/6] Unit-testing opt/lib/02_moodle_install.sh read-replica & 05_redis_muc_and_cron.sh edge cases ==="
export TMP_TEST_DIR="$(mktemp -d)"
trap 'rm -rfv "$TMP_TEST_DIR"' EXIT

# Source the actual production helper from 02_moodle_install.sh (no duplicated test snippet)
# shellcheck source=../4-moodle-image-builder/base/opt/lib/02_moodle_install.sh
. "$REPO_ROOT/$SETUP_INSTALL_LIB"

create_mock_config() {
  cat > "$1" <<'PHPEOF'
<?php
unset($CFG);
global $CFG;
$CFG = new stdClass();
$CFG->dboptions = array (
  'dbpersist' => 0,
  'dbport' => 3306,
);
require_once(__DIR__ . '/lib/setup.php');
PHPEOF
}

# Case A: No read replica configured
create_mock_config "$TMP_TEST_DIR/config_none.php"
DB_READ_REPLICA_HOST="" DB_PERSIST="false" moodle_apply_read_replica_config "$TMP_TEST_DIR/config_none.php"
if grep -q "readonly" "$TMP_TEST_DIR/config_none.php"; then
  echo "FAIL: readonly block added when DB_READ_REPLICA_HOST is empty." >&2
  exit 1
fi

# Case B: Only DB_READ_REPLICA_HOST configured (missing user/password/port)
create_mock_config "$TMP_TEST_DIR/config_host_only.php"
DB_READ_REPLICA_HOST="10.0.0.5" DB_READ_REPLICA_USER="" DB_READ_REPLICA_PASSWORD="" DB_READ_REPLICA_PORT="" moodle_apply_read_replica_config "$TMP_TEST_DIR/config_host_only.php"
grep -q "'readonly' => \[ 'instance' => \[ getenv('DB_READ_REPLICA_HOST') \] \]," "$TMP_TEST_DIR/config_host_only.php"

# Case C: Full read replica credentials with special characters in password (/, ', &) + DB_PERSIST=true
create_mock_config "$TMP_TEST_DIR/config_full.php"
DB_PERSIST="true" DB_READ_REPLICA_HOST="10.0.0.6" DB_READ_REPLICA_USER="replica_user" DB_READ_REPLICA_PASSWORD="p@ss/w'ord&1" DB_READ_REPLICA_PORT="3306" moodle_apply_read_replica_config "$TMP_TEST_DIR/config_full.php"
grep -q "'dbpersist' => true," "$TMP_TEST_DIR/config_full.php"
grep -q "getenv('DB_READ_REPLICA_PASSWORD')" "$TMP_TEST_DIR/config_full.php"
if grep -q "p@ss" "$TMP_TEST_DIR/config_full.php"; then
  echo "FAIL: plaintext password leaked into config_full.php." >&2
  exit 1
fi

# Case C2: Read replica routed via dual-port ProxySQL (DB_PROXY_READ_HOST/PORT) + placeholder guard
create_mock_config "$TMP_TEST_DIR/config_proxysql_ro.php"
DB_READ_REPLICA_HOST="10.9.0.5" DB_PROXY_READ_HOST="moodle-proxysql" DB_PROXY_READ_PORT="6034" moodle_apply_read_replica_config "$TMP_TEST_DIR/config_proxysql_ro.php"
grep -q "getenv('DB_PROXY_READ_HOST')" "$TMP_TEST_DIR/config_proxysql_ro.php"
grep -q "getenv('DB_PROXY_READ_PORT')" "$TMP_TEST_DIR/config_proxysql_ro.php"

create_mock_config "$TMP_TEST_DIR/config_placeholder_ro.php"
DB_READ_REPLICA_HOST="<YOUR-REPLICA>" DB_PROXY_READ_HOST="moodle-proxysql" moodle_apply_read_replica_config "$TMP_TEST_DIR/config_placeholder_ro.php"
if grep -q "readonly" "$TMP_TEST_DIR/config_placeholder_ro.php"; then
  echo "FAIL: readonly block must not be added when DB_READ_REPLICA_HOST is a placeholder." >&2
  exit 1
fi

# Case D: MOODLE_ENABLE_IN_POD_CRON=false skips rootless cron startup cleanly
(
  # shellcheck source=../4-moodle-image-builder/base/opt/lib/05_redis_muc_and_cron.sh
  . "$REPO_ROOT/$SETUP_REDIS_CRON_LIB"
  CRON_MSG="$(MOODLE_ENABLE_IN_POD_CRON=false moodle_configure_cron)"
  printf '%s\n' "$CRON_MSG" | grep -q 'In-pod rootless Moodle cron worker disabled'
)

# Case E: moodle_migrate_rootless_configs updates legacy root PVC NGINX & PHP-FPM configs
(
  # shellcheck source=../4-moodle-image-builder/base/opt/lib/01_runtime_config.sh
  . "$REPO_ROOT/$SETUP_RUNTIME_LIB"
  MIG_DIR="$TMP_TEST_DIR/rootless_mig"
  mkdir -p "$MIG_DIR"
  cat > "$MIG_DIR/nginx.conf" <<'EOF'
pid /run/nginx.pid;
user www www;
fastcgi_pass unix:/var/run/php8.3-fpm-moodle.sock;
EOF
  cat > "$MIG_DIR/php-fpm.conf" <<'EOF'
pid = run/php-fpm83.pid
;error_log = log/php83/error.log
EOF
  cat > "$MIG_DIR/moodle.conf" <<'EOF'
user = www
group = www
listen = /var/run/php8.3-fpm-moodle.sock
listen.owner = www
listen.group = www
EOF
  moodle_migrate_rootless_configs "$MIG_DIR/nginx.conf" "$MIG_DIR/php-fpm.conf" "$MIG_DIR/moodle.conf"
  grep -q '^pid /tmp/run/nginx.pid;' "$MIG_DIR/nginx.conf"
  grep -q '^# user www www;' "$MIG_DIR/nginx.conf"
  grep -q 'unix:/tmp/run/php8.3-fpm-moodle.sock;' "$MIG_DIR/nginx.conf"
  grep -q '^pid = /tmp/run/php-fpm83.pid' "$MIG_DIR/php-fpm.conf"
  grep -q '^error_log = /proc/self/fd/2' "$MIG_DIR/php-fpm.conf"
  grep -q '^listen = /tmp/run/php8.3-fpm-moodle.sock' "$MIG_DIR/moodle.conf"
  grep -q '^; user = www' "$MIG_DIR/moodle.conf"
)

# Case F: Rootless moodle-cron-loop.sh executes one-shot tick cleanly with flock
(
  CRON_TEST_DIR="$TMP_TEST_DIR/cron_test"
  mkdir -p "$CRON_TEST_DIR/moodle/admin/cli" "$CRON_TEST_DIR/moodledata/log" "$CRON_TEST_DIR/run" "$CRON_TEST_DIR/clamav"
  touch "$CRON_TEST_DIR/moodle/admin/cli/cron.php" "$CRON_TEST_DIR/moodle/admin/cli/adhoc_task.php"
  cat > "$CRON_TEST_DIR/mock_php83" <<'PHPEOF'
#!/bin/sh
echo "MOCK_PHP: $*"
PHPEOF
  chmod +x "$CRON_TEST_DIR/mock_php83"
  PHP_BIN="$CRON_TEST_DIR/mock_php83" \
    MOODLE_RUN_DIR="$CRON_TEST_DIR/run" \
    MOODLE_CLAMAV_DIR="$CRON_TEST_DIR/clamav" \
    MOODLE_PATH="$CRON_TEST_DIR/moodle" \
    MOODLE_DATAROOT_PATH="$CRON_TEST_DIR/moodledata" \
    MOODLE_CRON_ONCE="true" \
    sh "$REPO_ROOT/4-moodle-image-builder/base/opt/moodle-cron-loop.sh" >/dev/null
  grep -q 'MOCK_PHP: .*/admin/cli/cron.php' "$CRON_TEST_DIR/moodledata/log/moodle_cron.log"
  grep -q 'MOCK_PHP: .*/admin/cli/adhoc_task.php --execute' "$CRON_TEST_DIR/moodledata/log/moodle_task.log"
)

# Case G: One-shot migrate_rootless_pvc.sh migrates legacy configs, seeds missing INIs, and preserves config.php 0444
(
  PVC_TEST="$TMP_TEST_DIR/pvc_migrate_test"
  ROOT_SUB="$PVC_TEST/moodleroot-instance1"
  TMPL_DIR="$PVC_TEST/templates"
  mkdir -p "$ROOT_SUB/etc/nginx" "$ROOT_SUB/etc/php83/php-fpm.d" "$ROOT_SUB/etc/php83/conf.d" \
           "$ROOT_SUB/etc/nginx-uploads" "$ROOT_SUB/etc/php83-uploads/php-fpm.d" "$ROOT_SUB/etc/php83-uploads/conf.d" \
           "$ROOT_SUB/moodle" "$ROOT_SUB/moodledata" "$TMPL_DIR/etc/php83/conf.d"
  for pair in "etc/nginx etc/php83" "etc/nginx-uploads etc/php83-uploads"; do
    set -- $pair
    cat > "$ROOT_SUB/$1/nginx.conf" <<'EOF'
pid /run/nginx.pid;
user www www;
      access_log on;
fastcgi_pass unix:/var/run/php8.3-fpm-moodle.sock;
EOF
    cat > "$ROOT_SUB/$2/php-fpm.conf" <<'EOF'
pid = run/php-fpm83.pid
;error_log = log/php83/error.log
EOF
    cat > "$ROOT_SUB/$2/php-fpm.d/moodle.conf" <<'EOF'
user = www
group = www
listen = /var/run/php8.3-fpm-moodle.sock
EOF
    echo "extension=mysqli" > "$ROOT_SUB/$2/conf.d/02_mysqli.ini"
  done
  echo "extension=apcu" > "$TMPL_DIR/etc/php83/conf.d/apcu.ini"
  echo "extension=pdo" > "$TMPL_DIR/etc/php83/conf.d/00_pdo.ini"
  echo "extension=pgsql" > "$TMPL_DIR/etc/php83/conf.d/00_pgsql.ini"
  echo "<?php // cfg" > "$ROOT_SUB/moodle/config.php"
  chmod 0644 "$ROOT_SUB/moodle/config.php"

  PVC_MOUNT="$PVC_TEST" \
    MOODLE_ROOT_PATH_NO_SLASH="moodleroot-instance1" \
    MOODLE_TEMPLATES_DIR="$TMPL_DIR" \
    sh "$REPO_ROOT/4-moodle-image-builder/base/opt/migrate_rootless_pvc.sh" >/dev/null

  for pair in "etc/nginx etc/php83" "etc/nginx-uploads etc/php83-uploads"; do
    set -- $pair
    grep -q '^pid /tmp/run/nginx.pid;' "$ROOT_SUB/$1/nginx.conf"
    grep -q 'access_log off;' "$ROOT_SUB/$1/nginx.conf"
    grep -q 'unix:/tmp/run/php8.3-fpm-moodle.sock;' "$ROOT_SUB/$1/nginx.conf"
    grep -q '^pid = /tmp/run/php-fpm83.pid' "$ROOT_SUB/$2/php-fpm.conf"
    grep -q '^listen = /tmp/run/php8.3-fpm-moodle.sock' "$ROOT_SUB/$2/php-fpm.d/moodle.conf"
    test -f "$ROOT_SUB/$2/conf.d/apcu.ini"
    test -f "$ROOT_SUB/$2/conf.d/00_pdo.ini"
    if [ -f "$ROOT_SUB/$2/conf.d/00_pgsql.ini" ]; then
      echo "FAIL: migrate_rootless_pvc.sh must not seed pgsql INI on a mysqli PVC." >&2
      exit 1
    fi
  done
  [ "$(stat -c '%a' "$ROOT_SUB/moodle/config.php")" = "444" ]
  test -f "$ROOT_SUB/moodledata/.rootless-migrated"
)

# Case H: moodle_configure_redis_muc uses native core_cache\config_writer for Cluster endpoints and Moosh for standalone Redis
(
  # shellcheck source=../4-moodle-image-builder/base/opt/lib/05_redis_muc_and_cron.sh
  . "$REPO_ROOT/$SETUP_REDIS_CRON_LIB"
  MUC_TEST="$TMP_TEST_DIR/muc_test"
  mkdir -p "$MUC_TEST/bin" "$MUC_TEST/cluster_data/moosh" "$MUC_TEST/single_data/moosh"
  PHP_MUC_LOG="$MUC_TEST/php_muc.log"
  MOOSH_MUC_LOG="$MUC_TEST/moosh_muc.log"
  : > "$PHP_MUC_LOG"
  : > "$MOOSH_MUC_LOG"

  cat > "$MUC_TEST/bin/mock_php83" <<PHPEOF
#!/bin/sh
printf '%s\n' "\$*" > "$PHP_MUC_LOG"
exit 0
PHPEOF
  cat > "$MUC_TEST/bin/moosh" <<MOOSHEOF
#!/bin/sh
printf 'moosh %s\n' "\$*" >> "$MOOSH_MUC_LOG"
exit 0
MOOSHEOF
  chmod +x "$MUC_TEST/bin/mock_php83" "$MUC_TEST/bin/moosh"

  # Cluster endpoints (comma-separated): must invoke PHP_BIN with clustermode + MODE_SESSION, never moosh
  PATH="$MUC_TEST/bin:$PATH" \
    PHP_BIN="$MUC_TEST/bin/mock_php83" \
    MOODLE_PATH="$MUC_TEST/moodle" \
    MOODLE_DATAROOT_PATH="$MUC_TEST/cluster_data" \
    REDIS_SESSION_IP_AND_PORT="10.0.0.10:6379,10.0.0.11:6379" \
    REDIS_APP_IP_AND_PORT="10.0.0.10:6379,10.0.0.11:6379" \
    moodle_configure_redis_muc >/dev/null

  grep -q 'core_cache\\config_writer' "$PHP_MUC_LOG"
  grep -q '"clustermode"' "$PHP_MUC_LOG"
  grep -q 'MODE_SESSION' "$PHP_MUC_LOG"
  test -f "$MUC_TEST/cluster_data/moosh/.redis-session-mapping-done"
  test -f "$MUC_TEST/cluster_data/moosh/.redis-app-mapping-done"
  if [ -s "$MOOSH_MUC_LOG" ]; then
    echo "FAIL: moodle_configure_redis_muc must not invoke moosh when comma-separated cluster endpoints are provided." >&2
    exit 1
  fi

  # Single-node endpoint: must fall back to moosh cache-add-redis-store + cache-edit-mappings
  : > "$PHP_MUC_LOG"
  : > "$MOOSH_MUC_LOG"
  PATH="$MUC_TEST/bin:$PATH" \
    PHP_BIN="$MUC_TEST/bin/mock_php83" \
    MOODLE_PATH="$MUC_TEST/moodle" \
    MOODLE_DATAROOT_PATH="$MUC_TEST/single_data" \
    REDIS_SESSION_IP_AND_PORT="10.0.0.20:6379" \
    REDIS_APP_IP_AND_PORT="10.0.0.20:6379" \
    moodle_configure_redis_muc >/dev/null

  if [ -s "$PHP_MUC_LOG" ]; then
    echo "FAIL: standalone single-node Redis should use Moosh path, not cluster PHP path." >&2
    exit 1
  fi
  grep -q 'cache-add-redis-store .* Session 10.0.0.20:6379' "$MOOSH_MUC_LOG"
  grep -q 'cache-add-redis-store .* Application 10.0.0.20:6379' "$MOOSH_MUC_LOG"
  grep -q 'cache-edit-mappings --application Application --session Session' "$MOOSH_MUC_LOG"
)

# Case I: ProxySQL render-and-start.sh escapes &, |, ", \ in DB_PASS, enables TLS, and wires optional Read Replica hostgroup 20
(
  PROXY_TEST="$TMP_TEST_DIR/proxysql_test"
  mkdir -p "$PROXY_TEST/bin"
  python3 - "$REPO_ROOT/k8s/components/proxysql/moodle-proxysql.yaml" "$PROXY_TEST/render-and-start.sh" <<'PYEOF'
import sys, yaml
docs = list(yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")))
cm = [d for d in docs if d and d.get("kind") == "ConfigMap"][0]
open(sys.argv[2], "w", encoding="utf-8").write(cm["data"]["render-and-start.sh"])
PYEOF
  chmod +x "$PROXY_TEST/render-and-start.sh"
  sh -n "$PROXY_TEST/render-and-start.sh"

  cat > "$PROXY_TEST/bin/proxysql" <<'PXEOF'
#!/bin/sh
cp /tmp/proxysql.cnf "$PROXY_CAPTURED_CNF"
exit 0
PXEOF
  chmod +x "$PROXY_TEST/bin/proxysql"

  PROXY_CAPTURED_CNF="$PROXY_TEST/out.cnf" \
    PATH="$PROXY_TEST/bin:$PATH" \
    DB_HOST="10.9.0.3" \
    DB_HOST_PORT="3306" \
    DB_NAME="moodle" \
    DB_USER="moodle" \
    DB_PASS='a&b|c"d\e' \
    DB_SSL_MODE="require" \
    DB_READ_REPLICA_HOST="10.9.0.4" \
    DB_READ_REPLICA_PORT="3306" \
    sh "$PROXY_TEST/render-and-start.sh"

  grep -qF 'password="a&b|c\"d\\e"' "$PROXY_TEST/out.cnf"
  grep -qF 'have_ssl=true' "$PROXY_TEST/out.cnf"
  grep -qF 'use_ssl=1' "$PROXY_TEST/out.cnf"
  grep -qF 'default_authentication_plugin="caching_sha2_password"' "$PROXY_TEST/out.cnf"
  grep -qF 'interfaces="0.0.0.0:6033;0.0.0.0:6034"' "$PROXY_TEST/out.cnf"
  grep -qF 'proxy_port=6033' "$PROXY_TEST/out.cnf"
  grep -qF 'proxy_port=6034' "$PROXY_TEST/out.cnf"
  grep -qF 'address="10.9.0.4"' "$PROXY_TEST/out.cnf"
  grep -qF 'hostgroup=20' "$PROXY_TEST/out.cnf"
  grep -qF 'destination_hostgroup=20' "$PROXY_TEST/out.cnf"
  rm -fv /tmp/proxysql.cnf >/dev/null 2>&1 || true
)
echo "PASS: All read-replica, rootless config migration, rootless cron worker, PVC migration Job, Redis Cluster MUC, and ProxySQL edge cases verified."

echo "=== [4b/6] Unit-testing declarative MOODLE_AUTOUPGRADE reconciliation & double-checked locking ==="
(
  AUTOUPG_TEST_DIR="$TMP_TEST_DIR/autoupgrade_test"
  mkdir -p "$AUTOUPG_TEST_DIR/bin" "$AUTOUPG_TEST_DIR/moodle/public/report/customtest" \
           "$AUTOUPG_TEST_DIR/moodle/public/local/redislock" "$AUTOUPG_TEST_DIR/moodle/admin/cli" \
           "$AUTOUPG_TEST_DIR/moodledata" "$AUTOUPG_TEST_DIR/fixtures"
  UPGRADE_LOG="$AUTOUPG_TEST_DIR/upgrade_calls.log"
  : > "$UPGRADE_LOG"

  # Mock sudo, composer, and php83 so moodle_autoupgrade_lib.sh runs unprivileged
  cat > "$AUTOUPG_TEST_DIR/bin/sudo" <<'SUDOEOF'
#!/bin/sh
if [ "$1" = "-u" ]; then
  shift 2
fi
exec "$@"
SUDOEOF
  cat > "$AUTOUPG_TEST_DIR/bin/composer" <<'COMPEOF'
#!/bin/sh
for arg in "$@"; do
  case "$arg" in
    --working-dir=*)
      wdir="${arg#--working-dir=}"
      mkdir -p "$wdir/vendor"
      echo "<?php // autoload" > "$wdir/vendor/autoload.php"
      ;;
  esac
done
exit 0
COMPEOF
  cat > "$AUTOUPG_TEST_DIR/bin/php83" <<PHPEOF
#!/bin/sh
echo "\$*" >> "$UPGRADE_LOG"
exit 0
PHPEOF
  chmod +x "$AUTOUPG_TEST_DIR/bin/sudo" "$AUTOUPG_TEST_DIR/bin/composer" "$AUTOUPG_TEST_DIR/bin/php83"
  export PATH="$AUTOUPG_TEST_DIR/bin:$PATH"

  export MOODLE_PATH="$AUTOUPG_TEST_DIR/moodle"
  export MOODLE_DATAROOT_PATH="$AUTOUPG_TEST_DIR/moodledata"
  export MOODLE_UPGRADE_LOCK_POLL_SECS=1

  # Seed an existing Moodle 5.2.4 installation with a custom plugin and an obsolete 5.2.4 file
  cat > "$MOODLE_PATH/public/version.php" <<'VEREOF'
<?php
$release  = '5.2.4 (Build: 20261001)';
VEREOF
  echo "<?php // custom config" > "$MOODLE_PATH/config.php"
  chmod 0444 "$MOODLE_PATH/config.php"
  echo "<?php // custom plugin" > "$MOODLE_PATH/public/report/customtest/version.php"
  echo "<?php // redislock" > "$MOODLE_PATH/public/local/redislock/version.php"
  echo "obsolete-in-5.2.5" > "$MOODLE_PATH/old_524_only.php"
  touch "$MOODLE_DATAROOT_PATH/.moodle-installed"

  # Build a realistic Moodle 5.2.5 release tarball fixture
  PKG_SRC="$AUTOUPG_TEST_DIR/fixtures/moodle-5.2.5"
  mkdir -p "$PKG_SRC/public/report/log" "$PKG_SRC/public/local" \
           "$PKG_SRC/public/lib/classes/check/environment" "$PKG_SRC/admin/cli"
  cat > "$PKG_SRC/public/version.php" <<'VER2EOF'
<?php
$release  = '5.2.5 (Build: 20261115)';
VER2EOF
  echo '{"name":"moodle/moodle"}' > "$PKG_SRC/composer.json"
  echo '<?php $url = $CFG->wwwroot;' > "$PKG_SRC/public/lib/classes/check/environment/publicpaths.php"
  for cli_f in maintenance.php upgrade.php build_theme_css.php; do
    echo "<?php // $cli_f" > "$PKG_SRC/admin/cli/$cli_f"
  done
  TARBALL_525="$AUTOUPG_TEST_DIR/fixtures/v5.2.5.tar.gz"
  tar -czf "$TARBALL_525" -C "$AUTOUPG_TEST_DIR/fixtures" moodle-5.2.5
  SHA256_525="$(sha256sum "$TARBALL_525" | awk '{print $1}')"

  . "$REPO_ROOT/4-moodle-image-builder/base/opt/lib/03_moodle_autoupgrade.sh"

  # 1. Steady-state bootstrap: disk=5.2.4 and MOODLE_URL=v5.2.4.tar.gz -> bootstraps state, 0 upgrades
  export MOODLE_URL="file://$AUTOUPG_TEST_DIR/fixtures/v5.2.4.tar.gz"
  export MOODLE_SHA256="deadbeef"
  export MOODLE_AUTOUPGRADE="true"
  moodle_reconcile_autoupgrade
  test -f "$MOODLE_DATAROOT_PATH/.moodle-version-state"
  if grep -q "upgrade.php" "$UPGRADE_LOG"; then
    echo "FAIL: upgrade.php should not run when disk version already matches MOODLE_URL." >&2
    exit 1
  fi

  # 2. Default opt-out (MOODLE_AUTOUPGRADE=false): changing MOODLE_URL to 5.2.5 must NOT upgrade
  export MOODLE_URL="file://$TARBALL_525"
  export MOODLE_SHA256="$SHA256_525"
  export MOODLE_AUTOUPGRADE="false"
  moodle_reconcile_autoupgrade
  grep -q "5.2.4" "$MOODLE_PATH/public/version.php"

  # 3. Declarative upgrade (MOODLE_AUTOUPGRADE=true): upgrades 5.2.4 -> 5.2.5, preserves config.php & custom plugins, prunes old file
  export MOODLE_AUTOUPGRADE="true"
  moodle_reconcile_autoupgrade
  grep -q "5.2.5" "$MOODLE_PATH/public/version.php"
  test -f "$MOODLE_PATH/vendor/autoload.php"
  test -f "$MOODLE_PATH/public/report/customtest/version.php"
  test -f "$MOODLE_PATH/public/local/redislock/version.php"
  grep -q "custom config" "$MOODLE_PATH/config.php"
  grep -q 'http://localhost:8080' "$MOODLE_PATH/public/lib/classes/check/environment/publicpaths.php"
  if [ -e "$MOODLE_PATH/old_524_only.php" ]; then
    echo "FAIL: Obsolete file from 5.2.4 was not removed during staging swap." >&2
    exit 1
  fi
  if [ -d "$MOODLE_DATAROOT_PATH/.moodle-upgrade.lock" ]; then
    echo "FAIL: .moodle-upgrade.lock was not cleaned up after successful upgrade." >&2
    exit 1
  fi
  UPGRADE_COUNT_AFTER_FIRST="$(grep -c 'upgrade.php' "$UPGRADE_LOG")"
  [ "$UPGRADE_COUNT_AFTER_FIRST" -eq 1 ]

  # 4. Subsequent boot with MOODLE_AUTOUPGRADE=true still set -> 0 extra upgrades (no infinite loop!)
  moodle_reconcile_autoupgrade
  [ "$(grep -c 'upgrade.php' "$UPGRADE_LOG")" -eq 1 ]

  # 5. Follower pod waiting on active .moodle-upgrade.lock skips duplicate upgrade once leader updates state
  echo "old-state" > "$MOODLE_DATAROOT_PATH/.moodle-version-state"
  mkdir -p "$MOODLE_DATAROOT_PATH/.moodle-upgrade.lock"
  date +%s > "$MOODLE_DATAROOT_PATH/.moodle-upgrade.lock/started_at"
  (
    sleep 1
    printf '%s|%s\n' "$MOODLE_URL" "$MOODLE_SHA256" > "$MOODLE_DATAROOT_PATH/.moodle-version-state"
    rm -rfv "$MOODLE_DATAROOT_PATH/.moodle-upgrade.lock" >/dev/null
  ) &
  BG_LEADER_PID=$!
  moodle_reconcile_autoupgrade
  wait "$BG_LEADER_PID"
  [ "$(grep -c 'upgrade.php' "$UPGRADE_LOG")" -eq 1 ]

  # 6. Stale lock (> max age) is automatically cleaned up
  mkdir -p "$MOODLE_DATAROOT_PATH/.moodle-upgrade.lock"
  echo $(( $(date +%s) - 2000 )) > "$MOODLE_DATAROOT_PATH/.moodle-upgrade.lock/started_at"
  MOODLE_UPGRADE_LOCK_MAX_AGE=900 moodle_clean_stale_lock
  if [ -d "$MOODLE_DATAROOT_PATH/.moodle-upgrade.lock" ]; then
    echo "FAIL: Stale .moodle-upgrade.lock was not cleaned up." >&2
    exit 1
  fi
)
echo "PASS: Declarative MOODLE_AUTOUPGRADE reconciliation & locking verified."

echo "=== [5/6] Unit-testing build-nginx-based-image.sh, cleanup-moodle-install.sh, and infra scripts with mocked CLIs ==="
MOCK_ROOT="$TMP_TEST_DIR/mock_repo"
mkdir -p "$MOCK_ROOT/0-infra" "$MOCK_ROOT/4-moodle-image-builder" "$MOCK_ROOT/bin"
cp 4-moodle-image-builder/build-nginx-based-image.sh "$MOCK_ROOT/4-moodle-image-builder/"
cp 0-infra/cleanup-moodle-install.sh 0-infra/infra-creation.sh 0-infra/infra-pause.sh 0-infra/infra-resume.sh 0-infra/infra-destroy.sh "$MOCK_ROOT/0-infra/"

cat > "$MOCK_ROOT/0-infra/envs.sh" <<'ENVEOF'
export PROJECT_ID="test-moodle-proj"
export REGION="us-central1"
export ZONE="us-central1-a"
export REPLICA_ZONE="us-central1-b"
export MOODLE_ROOT_PATH="/moodleroot-instance1"
export MYSQL_INSTANCE_NAME="moodle-db-test"
export MYSQL_DB="moodle"
export MYSQL_MOODLE_DB_CHARSET="utf8mb4"
export MYSQL_MOODLE_DB_COLLATION="utf8mb4_unicode_ci"
export STORAGE_TYPE="filestore"
export FILESTORE_MOUNT="/mnt/filestore"
export MOODLE_ROOT_IN_FILESTORE="$TMP_TEST_DIR/mock_filestore_data"
export CREATE_CLOUD_SQL="true"
export CREATE_REDIS="true"
export CREATE_REDIS_CLUSTER="false"
export CREATE_FILESTORE="false"
export CREATE_REGIONAL_PD="false"
export CREATE_ARTIFACT_REGISTRY="false"
export GKE_NAME="moodle-gke-test"
export GKE_MODE="autopilot"
export REDIS_NAME="moodle-redis-test"
export REDIS_SIZE="5"
export REDIS_TIER="basic"
export REDIS_VERSION="redis_7_2"
export VPC_NAME="moodle-vpc-test"
validate_moodle_envs() { :; }
ENVEOF

cat > "$MOCK_ROOT/bin/gcloud" <<'GCEOF'
#!/bin/bash
echo "gcloud $*" >> "$GCLOUD_LOG"
if [[ "$*" == *"redis instances describe"*"--format=value(host)"* ]]; then
  echo "10.99.0.42"
elif [[ -n "${MOCK_REDIS_MISSING:-}" && "$*" == *"redis instances describe"* ]]; then
  exit 1
elif [[ -n "${MOCK_PSC_MISSING:-}" && ( "$*" == *"networks subnets describe"*"-psc-"* || "$*" == *"service-connection-policies describe"* ) ]]; then
  exit 1
fi
GCEOF
cat > "$MOCK_ROOT/bin/kubectl" <<'KBEOF'
#!/bin/bash
echo "kubectl $*" >> "$KUBECTL_LOG"
KBEOF
cat > "$MOCK_ROOT/bin/sudo" <<'SUEOF'
#!/bin/bash
"$@"
SUEOF
cat > "$MOCK_ROOT/bin/jq" <<'JQEOF'
#!/bin/bash
exit 0
JQEOF
chmod +x "$MOCK_ROOT/bin/gcloud" "$MOCK_ROOT/bin/kubectl" "$MOCK_ROOT/bin/sudo" "$MOCK_ROOT/bin/jq"

export GCLOUD_LOG="$TMP_TEST_DIR/gcloud.log"
export KUBECTL_LOG="$TMP_TEST_DIR/kubectl.log"

# 1. Test build-nginx-based-image.sh (Jules finding #4)
: > "$GCLOUD_LOG"
PATH="$MOCK_ROOT/bin:$PATH" bash "$MOCK_ROOT/4-moodle-image-builder/build-nginx-based-image.sh"
grep -q "gcloud builds submit --config cloudbuild-nginx.yaml --substitutions=_MOODLE_ROOT_PATH=/moodleroot-instance1,_MOODLE_DATAROOT_PATH=/moodleroot-instance1/moodledata,_MOODLE_PATH=/moodleroot-instance1/moodle --region us-central1" "$GCLOUD_LOG"

# 2. Test cleanup-moodle-install.sh (Jules finding #18: cancel path vs confirmed path)
: > "$GCLOUD_LOG"
mkdir -p "$TMP_TEST_DIR/mock_filestore_data/sub"
printf 'n\n' | PATH="$MOCK_ROOT/bin:$PATH" bash "$MOCK_ROOT/0-infra/cleanup-moodle-install.sh" >/dev/null
test -d "$TMP_TEST_DIR/mock_filestore_data/sub"
printf 'y\n' | PATH="$MOCK_ROOT/bin:$PATH" bash "$MOCK_ROOT/0-infra/cleanup-moodle-install.sh" >/dev/null
grep -q "gcloud sql databases delete moodle --instance moodle-db-test --quiet" "$GCLOUD_LOG"
grep -q "gcloud sql databases create moodle --instance moodle-db-test --charset utf8mb4 --collation utf8mb4_unicode_ci" "$GCLOUD_LOG"
if [ -d "$TMP_TEST_DIR/mock_filestore_data" ]; then
  echo "FAIL: cleanup-moodle-install.sh did not remove MOODLE_ROOT_IN_FILESTORE." >&2
  exit 1
fi

# 3. Test infra-pause.sh and infra-resume.sh (Jules findings #17 & #20)
: > "$GCLOUD_LOG"
: > "$KUBECTL_LOG"
PATH="$MOCK_ROOT/bin:$PATH" ENVS_FILE="$MOCK_ROOT/0-infra/envs.sh" bash "$MOCK_ROOT/0-infra/infra-pause.sh" --delete-redis >/dev/null
grep -q "kubectl scale deployment moodle-deployment -n moodle --replicas=0" "$KUBECTL_LOG"
grep -q "gcloud sql instances patch moodle-db-test --activation-policy=NEVER --project=test-moodle-proj --quiet" "$GCLOUD_LOG"
grep -q "gcloud redis instances delete moodle-redis-test --region=us-central1 --project=test-moodle-proj --quiet" "$GCLOUD_LOG"

: > "$GCLOUD_LOG"
: > "$KUBECTL_LOG"
PATH="$MOCK_ROOT/bin:$PATH" ENVS_FILE="$MOCK_ROOT/0-infra/envs.sh" bash "$MOCK_ROOT/0-infra/infra-resume.sh" --recreate-redis >/dev/null
grep -q "gcloud sql instances patch moodle-db-test --activation-policy=ALWAYS --project=test-moodle-proj --quiet" "$GCLOUD_LOG"
grep -q "10.99.0.42" "$KUBECTL_LOG"
grep -q "kubectl scale deployment moodle-deployment -n moodle --replicas=3" "$KUBECTL_LOG"

# infra-resume.sh --recreate-redis labels the recreated Redis instance for usage attribution
: > "$GCLOUD_LOG"
: > "$KUBECTL_LOG"
MOCK_REDIS_MISSING=1 PATH="$MOCK_ROOT/bin:$PATH" ENVS_FILE="$MOCK_ROOT/0-infra/envs.sh" bash "$MOCK_ROOT/0-infra/infra-resume.sh" --recreate-redis >/dev/null
grep -E "^gcloud redis instances create moodle-redis-test " "$GCLOUD_LOG" | grep -q -- "--labels=goog-packaged-solution=moodle-on-gcp"

# 3b. Test infra-creation.sh usage attribution labels, opt-out, and slug validation
cat > "$MOCK_ROOT/0-infra/envs-create.sh" <<'ENVCEOF'
export PROJECT_NUMBER="123456789012"
export PROJECT_ID="test-moodle-proj"
export REGION="us-central1"
export ZONE="us-central1-a"
export REPLICA_ZONE="us-central1-b"
export VPC_NAME="moodle-vpc-test"
export SUBNET_NAME="moodle-subnet-test"
export SUBNET_RANGE="10.10.0.0/24"
export NODE_SA_EMAIL="123456789012-compute@developer.gserviceaccount.com"
export GKE_POD_RANGE="10.168.0.0/14"
export GKE_SVC_RANGE="10.172.0.0/19"
export GKE_MASTER_IPV4_RANGE="10.10.1.0/28"
export CLOUD_BUILD_SA_EMAIL="123456789012@cloudbuild.gserviceaccount.com"
export MASTER_AUTHORIZED_NETWORKS="10.11.0.6/32"
export MOODLE_MYSQL_MANAGED_PEERING_RANGE="10.9.0.0"
export MOODLE_FILESTORE_MANAGED_PEERING_RANGE="10.12.0.0"
export NAT_CONFIG="moodle-nat-test"
export NAT_ROUTER="moodle-router-test"
export GKE_NAME="moodle-gke-test"
export GKE_MODE="autopilot"
export DB_TYPE="mysqli"
export MYSQL_INSTANCE_NAME="moodle-db-test"
export MYSQL_DATABASE_VERSION="MYSQL_8_4"
export MYSQL_DB="moodle"
export MYSQL_MOODLE_DB_CHARSET="utf8mb4"
export MYSQL_MOODLE_DB_COLLATION="utf8mb4_unicode_ci"
export REDIS_NAME="moodle-redis-test"
export REDIS_CLUSTER_NAME="moodle-redis-cluster-test"
export VALKEY_CLUSTER_NAME="moodle-valkey-cluster-test"
export STORAGE_TYPE="filestore"
export CREATE_CLOUD_SQL="true"
export CREATE_REDIS="true"
export CREATE_REDIS_CLUSTER="true"
export CREATE_VALKEY_CLUSTER="true"
export CREATE_FILESTORE="true"
export CREATE_REGIONAL_PD="true"
export CREATE_JUMPBOX="true"
export FILESTORE_NAME="moodle-filestore-test"
export FILESTORE_TIER="BASIC_SSD"
export PD_DISK_NAME="moodle-pd-test"
export PD_DISK_TYPE="pd-balanced"
export PD_DISK_SIZE="200Gi"
export ARTIFACT_REGISTRY_NAME="moodle-ar-test"
export JUMPBOX_VM_NAME="vm-jumpbox-test"
export ENABLE_SOLUTION_ATTRIBUTION="${ENABLE_SOLUTION_ATTRIBUTION:-true}"
export SOLUTION_ATTRIBUTION_SLUG="${SOLUTION_ATTRIBUTION_SLUG:-moodle-on-gcp}"
validate_moodle_envs() { :; }
ENVCEOF

export CURL_LOG="$TMP_TEST_DIR/curl.log"
cat > "$MOCK_ROOT/bin/curl" <<'CURLEOF'
#!/bin/bash
echo "curl $*" >> "$CURL_LOG"
printf '{\n  "kind": "sql#operation",\n  "name": "mock-sql-op-123",\n  "status": "PENDING"\n}\n'
CURLEOF
chmod +x "$MOCK_ROOT/bin/curl"

: > "$GCLOUD_LOG"
: > "$CURL_LOG"
MOCK_PSC_MISSING=1 PATH="$MOCK_ROOT/bin:$PATH" ENVS_FILE="$MOCK_ROOT/0-infra/envs-create.sh" MYSQL_ROOT_PASSWORD="mock-root-password" \
  bash "$MOCK_ROOT/0-infra/infra-creation.sh" >/dev/null
ATTR_ARG="--labels=goog-packaged-solution=moodle-on-gcp"
for create_cmd in "container clusters create-auto moodle-gke-test" "redis instances create moodle-redis-test" \
  "memorystore instances create moodle-valkey-cluster-test" \
  "redis clusters create moodle-redis-cluster-test" "filestore instances create moodle-filestore-test" \
  "compute disks create moodle-pd-test" "artifacts repositories create moodle-ar-test" \
  "compute instances create vm-jumpbox-test"; do
  if ! grep -E "^gcloud ${create_cmd} " "$GCLOUD_LOG" | grep -q -- "$ATTR_ARG"; then
    echo "FAIL: infra-creation.sh did not label 'gcloud ${create_cmd}' for usage attribution." >&2
    exit 1
  fi
done
# Verify Valkey Cluster & fixed Redis Cluster flags + standalone PSC Service Connection Policies + private Cloud SQL
grep -q -- "gcloud network-connectivity service-connection-policies create moodle-vpc-test-valkey-cluster-scp .*--service-class=gcp-memorystore" "$GCLOUD_LOG"
grep -q -- "gcloud network-connectivity service-connection-policies create moodle-vpc-test-redis-cluster-scp .*--service-class=gcp-memorystore-redis" "$GCLOUD_LOG"
grep -E "^gcloud memorystore instances create moodle-valkey-cluster-test " "$GCLOUD_LOG" | grep -q -- "--mode=cluster --engine-version=VALKEY_8_0"
grep -E "^gcloud redis clusters create moodle-redis-cluster-test " "$GCLOUD_LOG" | grep -q -- "--node-type=redis-standard-small .*--transit-encryption-mode=disabled --auth-mode=disabled"
if grep -E "^gcloud redis clusters create " "$GCLOUD_LOG" | grep -q -- "--authorization-mode"; then
  echo "FAIL: gcloud redis clusters create must use --auth-mode, not --authorization-mode." >&2
  exit 1
fi
grep -E "^gcloud sql instances create moodle-db-test " "$GCLOUD_LOG" | grep -q -- "--no-assign-ip"
grep -E "^gcloud sql instances create moodle-db-test " "$GCLOUD_LOG" | grep -q -- "--edition=ENTERPRISE"
grep -q -- "gcloud compute addresses update moodle-ingress-ip --global --update-labels=goog-packaged-solution=moodle-on-gcp" "$GCLOUD_LOG"
grep -q -- "-X PATCH" "$CURL_LOG"
grep -q "https://sqladmin.googleapis.com/v1/projects/test-moodle-proj/instances/moodle-db-test" "$CURL_LOG"
grep -qF '"goog-packaged-solution":"moodle-on-gcp"' "$CURL_LOG"
grep -q "gcloud sql operations wait mock-sql-op-123 --project=test-moodle-proj" "$GCLOUD_LOG"
# the Cloud SQL label must be applied only after the Moodle database exists
SQL_DB_LINE="$(grep -n 'gcloud sql databases create moodle' "$GCLOUD_LOG" | head -n 1 | cut -d: -f1)"
SQL_WAIT_LINE="$(grep -n 'gcloud sql operations wait' "$GCLOUD_LOG" | head -n 1 | cut -d: -f1)"
[ -n "$SQL_DB_LINE" ] && [ -n "$SQL_WAIT_LINE" ] && [ "$SQL_WAIT_LINE" -gt "$SQL_DB_LINE" ]

# 3c. Test infra-creation.sh & infra-destroy.sh in Shared VPC mode (zero Host Project mutations)
: > "$GCLOUD_LOG"
: > "$CURL_LOG"
PATH="$MOCK_ROOT/bin:$PATH" ENVS_FILE="$MOCK_ROOT/0-infra/envs-create.sh" MYSQL_ROOT_PASSWORD="mock-root-password" \
  NETWORK_MODE="shared_vpc" SHARED_VPC_HOST_PROJECT="host-net-proj" CREATE_REDIS="false" CREATE_REDIS_CLUSTER="false" CREATE_FILESTORE="false" CREATE_JUMPBOX="false" \
  bash "$MOCK_ROOT/0-infra/infra-creation.sh" >/dev/null
if grep -qE "^gcloud (compute networks create|compute networks subnets create|compute routers create|services vpc-peerings connect|network-connectivity service-connection-policies create) " "$GCLOUD_LOG"; then
  echo "FAIL: NETWORK_MODE=shared_vpc must not mutate Host Project network resources." >&2
  exit 1
fi
grep -E "^gcloud container clusters create-auto moodle-gke-test " "$GCLOUD_LOG" | grep -q -- "--network=projects/host-net-proj/global/networks/moodle-vpc-test --subnetwork=projects/host-net-proj/regions/us-central1/subnetworks/moodle-subnet-test"
grep -E "^gcloud memorystore instances create moodle-valkey-cluster-test " "$GCLOUD_LOG" | grep -q -- 'projects/host-net-proj/global/networks/moodle-vpc-test'

: > "$GCLOUD_LOG"
PATH="$MOCK_ROOT/bin:$PATH" ENVS_FILE="$MOCK_ROOT/0-infra/envs-create.sh" \
  NETWORK_MODE="shared_vpc" SHARED_VPC_HOST_PROJECT="host-net-proj" \
  bash "$MOCK_ROOT/0-infra/infra-destroy.sh" --yes --destroy-network >/dev/null
grep -q "gcloud memorystore instances delete moodle-valkey-cluster-test --location=us-central1 --project=test-moodle-proj --quiet" "$GCLOUD_LOG"
grep -q "gcloud compute addresses delete moodle-ingress-ip --global --project=test-moodle-proj --quiet" "$GCLOUD_LOG"
if grep -qE "^gcloud (compute networks delete|compute networks subnets delete|compute routers delete|network-connectivity service-connection-policies delete) " "$GCLOUD_LOG"; then
  echo "FAIL: infra-destroy.sh in shared_vpc mode must never delete Host Project VPC/subnets/NAT/SCP." >&2
  exit 1
fi

# 3d. Test infra-destroy.sh --destroy-network in standalone mode cleans up Valkey Cluster, SCPs, PSC subnet, and peering
: > "$GCLOUD_LOG"
PATH="$MOCK_ROOT/bin:$PATH" ENVS_FILE="$MOCK_ROOT/0-infra/envs-create.sh" \
  NETWORK_MODE="standalone" \
  bash "$MOCK_ROOT/0-infra/infra-destroy.sh" --yes --destroy-network >/dev/null
grep -q "gcloud memorystore instances delete moodle-valkey-cluster-test --location=us-central1 --project=test-moodle-proj --quiet" "$GCLOUD_LOG"
grep -q "gcloud network-connectivity service-connection-policies delete moodle-vpc-test-valkey-cluster-scp" "$GCLOUD_LOG"
grep -q "gcloud compute networks subnets delete moodle-vpc-test-psc-us-central1" "$GCLOUD_LOG"
grep -q "gcloud compute networks delete moodle-vpc-test --project=test-moodle-proj --quiet" "$GCLOUD_LOG"

: > "$GCLOUD_LOG"
: > "$CURL_LOG"
PATH="$MOCK_ROOT/bin:$PATH" ENVS_FILE="$MOCK_ROOT/0-infra/envs-create.sh" MYSQL_ROOT_PASSWORD="mock-root-password" \
  ENABLE_SOLUTION_ATTRIBUTION="false" bash "$MOCK_ROOT/0-infra/infra-creation.sh" >/dev/null
grep -q "gcloud container clusters create-auto moodle-gke-test" "$GCLOUD_LOG"
if grep -q "goog-packaged-solution" "$GCLOUD_LOG" || [ -s "$CURL_LOG" ]; then
  echo "FAIL: ENABLE_SOLUTION_ATTRIBUTION=false must remove every usage attribution label." >&2
  exit 1
fi

if PATH="$MOCK_ROOT/bin:$PATH" ENVS_FILE="$MOCK_ROOT/0-infra/envs-create.sh" MYSQL_ROOT_PASSWORD="mock-root-password" \
  SOLUTION_ATTRIBUTION_SLUG="Moodle On GCP" bash "$MOCK_ROOT/0-infra/infra-creation.sh" >/dev/null 2>&1; then
  echo "FAIL: infra-creation.sh must reject an invalid SOLUTION_ATTRIBUTION_SLUG." >&2
  exit 1
fi
# 4. Test k8s/create-overlay.sh (Filestore + Uploads + custom MOODLE_ROOT_PATH_NO_SLASH, and Regional PD)
cp -a "$REPO_ROOT/k8s" "$MOCK_ROOT/k8s"
OVERLAY_FS="$MOCK_ROOT/k8s/overlays/test-filestore"
ENVS_FILE="$MOCK_ROOT/0-infra/envs.sh" \
  OUT_DIR="$OVERLAY_FS" \
  STORAGE_TYPE="filestore" \
  ENABLE_UPLOADS="true" \
  ENABLE_PROXYSQL="true" \
  MOODLE_ROOT_PATH_NO_SLASH="moodleroot-custom" \
  ENABLE_SMTP="false" \
  SMTP_PASSWORD="s'ec/ret&1" \
  bash "$MOCK_ROOT/k8s/create-overlay.sh" >/dev/null
test -f "$OVERLAY_FS/kustomization.yaml"
[ "$(stat -c '%a' "$OVERLAY_FS/moodle-optional-secrets-patch.yaml")" = "600" ]
grep -q "s''ec/ret&1" "$OVERLAY_FS/moodle-optional-secrets-patch.yaml"
if command -v kubectl >/dev/null 2>&1; then
  FS_OUT="$(kubectl kustomize "$OVERLAY_FS")"
  [[ "$FS_OUT" == *'mountPath: /moodleroot-custom/moodle'* ]]
  [[ "$FS_OUT" == *'subPath: moodleroot-custom/etc/nginx-uploads'* ]]
  [[ "$FS_OUT" == *'name: moodle-proxysql'* ]]
fi

OVERLAY_RPD="$MOCK_ROOT/k8s/overlays/test-rpd"
ENVS_FILE="$MOCK_ROOT/0-infra/envs.sh" \
  OUT_DIR="$OVERLAY_RPD" \
  STORAGE_TYPE="regional-pd" \
  ENABLE_UPLOADS="false" \
  ENABLE_SMTP="false" \
  bash "$MOCK_ROOT/k8s/create-overlay.sh" >/dev/null
if command -v kubectl >/dev/null 2>&1; then
  RPD_OUT="$(kubectl kustomize "$OVERLAY_RPD")"
  [[ "$RPD_OUT" == *'claimName: pvc-regional-pd'* ]]
  [[ "$RPD_OUT" == *'name: moodle-proxysql'* ]]
  if [[ "$RPD_OUT" == *'kind: HorizontalPodAutoscaler'* ]]; then
    echo "FAIL: Generated regional-pd overlay must not include HorizontalPodAutoscaler." >&2
    exit 1
  fi
fi

OVERLAY_GANESHA="$MOCK_ROOT/k8s/overlays/test-nfs-ganesha"
ENVS_FILE="$MOCK_ROOT/0-infra/envs.sh" \
  OUT_DIR="$OVERLAY_GANESHA" \
  STORAGE_TYPE="nfs-ganesha" \
  ENABLE_UPLOADS="true" \
  ENABLE_SMTP="false" \
  bash "$MOCK_ROOT/k8s/create-overlay.sh" >/dev/null
if command -v kubectl >/dev/null 2>&1; then
  GAN_OUT="$(kubectl kustomize "$OVERLAY_GANESHA")"
  [[ "$GAN_OUT" == *'name: moodle-nfs-ganesha'* ]]
  [[ "$GAN_OUT" == *'claimName: pvc-nfs-ganesha'* ]]
  [[ "$GAN_OUT" == *'name: moodle-deployment-uploads'* ]]
  [[ "$GAN_OUT" == *'name: moodle-proxysql'* ]]
  [[ "$GAN_OUT" == *'kind: HorizontalPodAutoscaler'* ]]
fi

OVERLAY_PGSQL="$MOCK_ROOT/k8s/overlays/test-pgsql"
ENVS_FILE="$MOCK_ROOT/0-infra/envs.sh" \
  OUT_DIR="$OVERLAY_PGSQL" \
  DB_TYPE="pgsql" \
  STORAGE_TYPE="regional-pd" \
  ENABLE_SMTP="false" \
  bash "$MOCK_ROOT/k8s/create-overlay.sh" >/dev/null
if command -v kubectl >/dev/null 2>&1; then
  PG_OUT="$(kubectl kustomize "$OVERLAY_PGSQL")"
  if [[ "$PG_OUT" == *'name: moodle-proxysql'* ]]; then
    echo "FAIL: Generated pgsql overlay must not enable ProxySQL." >&2
    exit 1
  fi
fi
# 5. Test 0-infra/terraform/scripts/preflight-shared-vpc.sh and teardown.sh with mocked CLIs
cp -a "$REPO_ROOT/0-infra/terraform" "$MOCK_ROOT/0-infra/terraform"
rm -rfv "$MOCK_ROOT/0-infra/terraform/.terraform" "$MOCK_ROOT/0-infra/terraform/.terraform.lock.hcl" >/dev/null 2>&1 || true

cat > "$MOCK_ROOT/bin/gcloud_svpc" <<'SVPCEOF'
#!/bin/bash
if [[ "$*" == *"shared-vpc get-host-project"* ]]; then
  echo "host-net-proj"
elif [[ "$*" == *"networks describe"* ]]; then
  echo "shared-vpc"
elif [[ "$*" == *"subnets describe"* ]]; then
  echo "${MOCK_SECONDARY_RANGES:-pod-range-gke-1;svc-range-gke-1}"
elif [[ "$*" == *"projects describe"* ]]; then
  echo "123456789012"
elif [[ "$*" == *"subnets get-iam-policy"* ]]; then
  echo "serviceAccount:service-123456789012@container-engine-robot.iam.gserviceaccount.com"
elif [[ "$*" == *"firewall-rules list"* ]]; then
  if [[ "$*" == *"network:"* ]]; then
    echo "ERROR: server-side network: filter fails on hyphenated VPC names" >&2
    exit 1
  fi
  printf '%s\n' "${MOCK_GCLB_FW:-my-shared-vpc|130.211.0.0/22;35.191.0.0/16|{'IPProtocol': 'tcp', 'ports': ['8080']}}"
fi
SVPCEOF
chmod +x "$MOCK_ROOT/bin/gcloud_svpc"
mkdir -p "$MOCK_ROOT/bin_svpc"
cp "$MOCK_ROOT/bin/gcloud_svpc" "$MOCK_ROOT/bin_svpc/gcloud"

SVPC_OUT="$(PATH="$MOCK_ROOT/bin_svpc:$PATH" bash "$MOCK_ROOT/0-infra/terraform/scripts/preflight-shared-vpc.sh" \
  --service-project "svc-moodle-proj" \
  --host-project "host-net-proj" \
  --network "my-shared-vpc" \
  --subnet "gke-subnet" \
  --region "us-central1")"
printf '%s\n' "$SVPC_OUT" | grep -q "PASS: Host VPC 'my-shared-vpc' has an ingress firewall rule allowing GCLB health checks"

# Verify mismatched VPC or non-8080 rule triggers the advisory WARN (still exits 0)
SVPC_WARN_OUT="$(MOCK_GCLB_FW="other-vpc|130.211.0.0/22;35.191.0.0/16|{'IPProtocol': 'tcp', 'ports': ['8080']}" \
  PATH="$MOCK_ROOT/bin_svpc:$PATH" bash "$MOCK_ROOT/0-infra/terraform/scripts/preflight-shared-vpc.sh" \
  --service-project "svc-moodle-proj" \
  --host-project "host-net-proj" \
  --network "my-shared-vpc" \
  --subnet "gke-subnet" \
  --region "us-central1")"
printf '%s\n' "$SVPC_WARN_OUT" | grep -q "WARN: Could not confirm a GCLB health-check ingress firewall rule"

if MOCK_SECONDARY_RANGES="pod-range-gke-1" PATH="$MOCK_ROOT/bin_svpc:$PATH" bash "$MOCK_ROOT/0-infra/terraform/scripts/preflight-shared-vpc.sh" \
  --service-project "svc-moodle-proj" \
  --host-project "host-net-proj" \
  --network "my-shared-vpc" \
  --subnet "gke-subnet" \
  --region "us-central1" >/dev/null 2>&1; then
  echo "FAIL: preflight-shared-vpc.sh must fail when services secondary range is missing." >&2
  exit 1
fi

export TF_MOCK_LOG="$TMP_TEST_DIR/tf_mock.log"
cat > "$MOCK_ROOT/bin/terraform" <<'TFEOF'
#!/bin/bash
echo "terraform $*" >> "$TF_MOCK_LOG"
if [[ "$*" == *"state list"* ]]; then
  printf '%s\n' "${MOCK_TF_STATE_LIST:-module.gke.google_container_cluster.autopilot[0]}"
elif [[ "$*" == *"output -raw network_mode"* ]]; then
  echo "${MOCK_TF_NETWORK_MODE:-shared_vpc}"
elif [[ "$*" == *"output -raw gke_cluster_name"* ]]; then
  echo "moodle-gke-test"
elif [[ "$*" == *"output -raw gke_get_credentials_command"* ]]; then
  echo "gcloud container clusters get-credentials moodle-gke-test --region us-central1 --project test-moodle-proj"
elif [[ "$*" == *"show -json"* ]]; then
  DEFAULT_SHOW='{"values":{"root_module":{"resources":[]}}}'
  printf '%s\n' "${MOCK_TF_SHOW_JSON:-$DEFAULT_SHOW}"
fi
TFEOF
chmod +x "$MOCK_ROOT/bin/terraform"

# Teardown guard 1: blocks if Shared VPC state unexpectedly contains a managed VPC
: > "$TF_MOCK_LOG"
if MOCK_TF_NETWORK_MODE="shared_vpc" MOCK_TF_STATE_LIST="module.network.google_compute_network.vpc[0]" \
  PATH="$MOCK_ROOT/bin:$PATH" bash "$MOCK_ROOT/0-infra/terraform/scripts/teardown.sh" --yes >/dev/null 2>&1; then
  echo "FAIL: teardown.sh must abort if managed VPC exists in state while network_mode=shared_vpc." >&2
  exit 1
fi

# Teardown guard 2: blocks if deletion_protection is still true in state
if MOCK_TF_SHOW_JSON='{"values":{"root_module":{"child_modules":[{"resources":[{"mode":"managed","address":"module.gke.google_container_cluster.autopilot[0]","values":{"deletion_protection":true}}]}]}}}' \
  PATH="$MOCK_ROOT/bin:$PATH" bash "$MOCK_ROOT/0-infra/terraform/scripts/teardown.sh" --yes >/dev/null 2>&1; then
  echo "FAIL: teardown.sh must abort when deletion_protection is enabled in Terraform state." >&2
  exit 1
fi

# Teardown happy path: --delete-k8s-workloads --yes deletes K8s namespace then runs terraform destroy
: > "$TF_MOCK_LOG"
: > "$KUBECTL_LOG"
PATH="$MOCK_ROOT/bin:$PATH" bash "$MOCK_ROOT/0-infra/terraform/scripts/teardown.sh" --delete-k8s-workloads --yes >/dev/null
grep -q "kubectl delete namespace moodle --wait=true --timeout=300s" "$KUBECTL_LOG"
grep -q "destroy -auto-approve" "$TF_MOCK_LOG"

echo "PASS: Behavioral CLI tests for build, cleanup, pause, resume, k8s/create-overlay.sh, and Terraform lifecycle scripts verified."

echo "=== [6/6] Verifying repository guardrails (AGENTS.md) ==="
grep -q '"<YOUR-PROJECT-ID>"' 0-infra/envs.sh
grep -q 'GKE_MODE="\${GKE_MODE:-autopilot}"' 0-infra/envs.sh
grep -q 'clusters create-auto' 0-infra/infra-creation.sh
test -x 0-infra/infra-destroy.sh
test -x 0-infra/infra-pause.sh
test -x 0-infra/infra-resume.sh
test -x k8s/create-overlay.sh
grep -q 'topologySpreadConstraints:' k8s/base/moodle-deployment.yaml
grep -q 'topology.kubernetes.io/zone' k8s/base/moodle-deployment.yaml
grep -q "MOODLE_LANGUAGE: 'pt_BR'" k8s/overlays/sample-pt-br/moodle-configmap-patch.yaml
grep -q 'etc/nginx-uploads' k8s/components/uploads/moodle-deployment-uploads.yaml
grep -q 'etc/php83-uploads' k8s/components/uploads/moodle-deployment-uploads.yaml
test -f k8s/base/moodle-secrets.yaml
grep -q 'name: moodle-optional-secrets' k8s/base/moodle-deployment.yaml
grep -q 'name: moodle-optional-secrets' k8s/components/uploads/moodle-deployment-uploads.yaml
grep -q 'fastcgi_request_buffering off;' 4-moodle-image-builder/base/etc/nginx/nginx.conf-template
grep -q 'PHP_FPM_MAX_CHILDREN: "1"' k8s/components/uploads/moodle-configmap-uploads.yaml
grep -q 'CLIENT_MAX_BODY_SIZE: "10G"' k8s/components/uploads/moodle-configmap-uploads.yaml
grep -q 'sizeLimit: 15Gi' k8s/components/uploads/moodle-deployment-uploads.yaml
grep -q '/webservice/upload.php' k8s/components/uploads/ingress-uploads-patch.yaml
grep -q 'php83-pgsql php83-pdo_pgsql' 4-moodle-image-builder/Dockerfile.nginx
grep -q '02_pgsql.ini' 4-moodle-image-builder/base/opt/lib/01_runtime_config.sh
grep -q 'POSTGRES_DATABASE_VERSION' 0-infra/envs.sh
grep -q 'session_redis_serializer_use_igbinary = true' 4-moodle-image-builder/config.php.template
grep -q "session_redis_compressor = 'zstd'" 4-moodle-image-builder/config.php.template
grep -q 'routerconfigured = true' 4-moodle-image-builder/config.php.template
grep -q "DB_SSL_MODE: 'require'" k8s/base/moodle-configmap.yaml
grep -q 'key: DB_SSL_MODE' k8s/base/moodle-deployment.yaml
grep -q 'key: DB_SSL_MODE' k8s/components/uploads/moodle-deployment-uploads.yaml
grep -q 'moodle_generate_tls_config_php' 4-moodle-image-builder/base/opt/lib/02_moodle_install.sh
grep -q 'connect_psa_peering' 0-infra/infra-creation.sh
grep -q 'try_files \$uri \$uri/ /r.php;' 4-moodle-image-builder/base/etc/nginx/nginx.conf-template
grep -q 'try_files \$fastcgi_script_name /r.php;' 4-moodle-image-builder/base/etc/nginx/nginx.conf-template
test -f k8s/components/proxysql/moodle-proxysql.yaml
grep -q 'multiplexing=true' k8s/components/proxysql/moodle-proxysql.yaml
grep -q 'use_ssl=${USE_SSL}' k8s/components/proxysql/moodle-proxysql.yaml
grep -q 'have_ssl=${HAVE_SSL}' k8s/components/proxysql/moodle-proxysql.yaml
grep -q 'value: "moodle-proxysql"' k8s/components/proxysql/kustomization.yaml
test -f k8s/components/storage-nfs-ganesha/nfs-ganesha-server.yaml
grep -q 'DAC_READ_SEARCH' k8s/components/storage-nfs-ganesha/nfs-ganesha-server.yaml
test -f k8s/overlays/gke-standard-nfs-ganesha/kustomization.yaml
grep -q 'startupProbe:' k8s/base/moodle-deployment.yaml
grep -q 'readinessProbe:' k8s/base/moodle-deployment.yaml
grep -q 'livenessProbe:' k8s/base/moodle-deployment.yaml
grep -q 'maxUnavailable: 0' k8s/base/moodle-deployment.yaml
grep -q 'startupProbe:' k8s/components/uploads/moodle-deployment-uploads.yaml
test -f .github/dependabot.yml
test -f .github/workflows/moodle-semver-updater.yml
python3 4-moodle-image-builder/scripts/update-moodle-semver.py --dry-run >/dev/null
# Coordinated Moodle + Alpine updates: Dependabot must not open separate Alpine PRs,
# and Alpine bumps must be smoke-tested and opened under a CLA-covered identity.
grep -q 'dependency-name: "alpine"' .github/dependabot.yml
grep -q 'MOODLE_UPDATER_TOKEN' .github/workflows/moodle-semver-updater.yml
grep -q './tests/smoke-test-container-image.sh' .github/workflows/moodle-semver-updater.yml
bash -n tests/smoke-test-container-image.sh
grep -q "MOODLE_AUTOUPGRADE: 'false'" k8s/base/moodle-configmap.yaml
grep -q 'key: MOODLE_AUTOUPGRADE' k8s/base/moodle-deployment.yaml
grep -q 'key: MOODLE_SHA256' k8s/base/moodle-deployment.yaml
grep -q 'key: MOODLE_AUTOUPGRADE' k8s/components/uploads/moodle-deployment-uploads.yaml
for lib_file in 01_runtime_config.sh 02_moodle_install.sh 03_moodle_autoupgrade.sh 04_moosh_and_plugins.sh 05_redis_muc_and_cron.sh; do
  test -f "4-moodle-image-builder/base/opt/lib/${lib_file}"
done
# Rootless container & cron hardening guardrails
test -f 4-moodle-image-builder/base/opt/moodle-cron-loop.sh
test -f 4-moodle-image-builder/base/opt/migrate_rootless_pvc.sh
test -f k8s/jobs/migrate-rootless-pvc.yaml
grep -q 'ttlSecondsAfterFinished:' k8s/jobs/migrate-rootless-pvc.yaml
grep -q '^USER 1000:1000$' 4-moodle-image-builder/Dockerfile.nginx
grep -q 'chmod a-s' 4-moodle-image-builder/Dockerfile.nginx
if grep -qE '^[[:space:]]*.*sudo' 4-moodle-image-builder/Dockerfile.nginx; then
  echo "FAIL: sudo must not be installed in hardened rootless Dockerfile.nginx." >&2
  exit 1
fi
if grep -rn 'sudo ' 4-moodle-image-builder/base/opt/; then
  echo "FAIL: rootless /opt scripts must not invoke sudo." >&2
  exit 1
fi
for dep_yaml in k8s/base/moodle-deployment.yaml k8s/components/uploads/moodle-deployment-uploads.yaml; do
  grep -q 'runAsNonRoot: true' "$dep_yaml"
  grep -q 'runAsUser: 1000' "$dep_yaml"
  grep -q 'allowPrivilegeEscalation: false' "$dep_yaml"
  grep -q 'readOnlyRootFilesystem: true' "$dep_yaml"
  grep -q '/tmp/run/php8.3-fpm-moodle.sock' "$dep_yaml"
done
grep -q 'MOODLE_ENABLE_IN_POD_CRON: "false"' k8s/components/uploads/moodle-configmap-uploads.yaml
# Terraform (CFF pattern) infrastructure & teardown guardrails
test -f 0-infra/terraform/versions.tf
test -f 0-infra/terraform/main.tf
test -f 0-infra/terraform/variables.tf
test -f 0-infra/terraform/outputs.tf
test -x 0-infra/terraform/scripts/preflight-shared-vpc.sh
test -x 0-infra/terraform/scripts/teardown.sh
grep -q 'deletion_policy = "ABANDON"' 0-infra/terraform/modules/network/main.tf
grep -q 'disable_on_destroy         = false' 0-infra/terraform/main.tf
# Reusable k6 + Cloud Run Jobs load-testing suite guardrails
test -f tests/load/README.md
test -f tests/load/Dockerfile
test -f tests/load/seed_loadtest.php
test -f tests/load/moodle-loadtest.js
test -x tests/load/entrypoint.sh
test -x tests/load/run_load_step.sh
test -x tests/load/aggregate_k6.py
# Usage attribution guardrails (non-PII label with a one-line opt-out)
grep -qF 'ENABLE_SOLUTION_ATTRIBUTION="${ENABLE_SOLUTION_ATTRIBUTION:-true}"' 0-infra/envs.sh
grep -qF 'SOLUTION_ATTRIBUTION_SLUG="${SOLUTION_ATTRIBUTION_SLUG:-moodle-on-gcp}"' 0-infra/envs.sh
grep -qF 'variable "enable_solution_attribution"' 0-infra/terraform/variables.tf
grep -qF 'default_labels = local.attribution_labels' 0-infra/terraform/versions.tf
for tfvars_ex in 0-infra/terraform/examples/*.tfvars.example; do
  grep -q '<YOUR-' "$tfvars_ex"
done
if command -v terraform >/dev/null 2>&1; then
  terraform -chdir=0-infra/terraform fmt -check -recursive >/dev/null
  if [ -d 0-infra/terraform/.terraform ]; then
    terraform -chdir=0-infra/terraform validate >/dev/null
    terraform -chdir=0-infra/terraform test >/dev/null
  fi
  echo "PASS: Terraform formatting and validation checks verified."
fi
echo "PASS: All repository guardrails verified."
