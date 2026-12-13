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
# Generates a gitignored Kustomize overlay at k8s/overlays/local/ from 0-infra/envs.sh
# so operators can deploy with `kubectl apply -k k8s/overlays/local` without editing
# tracked repository manifests or committing environment-specific IPs/secrets.

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ENVS_FILE="${ENVS_FILE:-$REPO_ROOT/0-infra/envs.sh}"
OUT_DIR="${OUT_DIR:-$SCRIPT_DIR/overlays/local}"

# Preserve explicit caller environment overrides before sourcing envs.sh
_CALLER_DB_TYPE="${DB_TYPE:-}"
_CALLER_STORAGE_TYPE="${STORAGE_TYPE:-}"
_CALLER_ENABLE_UPLOADS="${ENABLE_UPLOADS:-}"
_CALLER_ENABLE_PROXYSQL="${ENABLE_PROXYSQL:-}"
_CALLER_ENABLE_SSL_REDIRECT="${ENABLE_SSL_REDIRECT:-}"
_CALLER_FILESTORE_IP="${FILESTORE_IP:-}"
_CALLER_MOODLE_ROOT_PATH_NO_SLASH="${MOODLE_ROOT_PATH_NO_SLASH:-}"

# shellcheck source=../0-infra/envs.sh
source "$ENVS_FILE"

DB_TYPE="${_CALLER_DB_TYPE:-${DB_TYPE:-mysqli}}"
STORAGE_TYPE="${_CALLER_STORAGE_TYPE:-${STORAGE_TYPE:-filestore}}"
ENABLE_UPLOADS="${_CALLER_ENABLE_UPLOADS:-${ENABLE_UPLOADS:-false}}"
if [ "$DB_TYPE" = "mysqli" ]; then
  _DEFAULT_PROXYSQL="true"
else
  _DEFAULT_PROXYSQL="false"
fi
ENABLE_PROXYSQL="${_CALLER_ENABLE_PROXYSQL:-${ENABLE_PROXYSQL:-$_DEFAULT_PROXYSQL}}"
ENABLE_SSL_REDIRECT="${_CALLER_ENABLE_SSL_REDIRECT:-${ENABLE_SSL_REDIRECT:-true}}"
FILESTORE_IP="${_CALLER_FILESTORE_IP:-${FILESTORE_IP:-${FILESTORE_IP_ADDRESS:-<YOUR-FILESTORE-INTERNAL-IP>}}}"
MOODLE_ROOT_PATH_NO_SLASH="${_CALLER_MOODLE_ROOT_PATH_NO_SLASH:-${MOODLE_ROOT_PATH_NO_SLASH:-moodleroot-instance1}}"

if [ "$DB_TYPE" != "mysqli" ] && [ "$ENABLE_PROXYSQL" = "true" ]; then
  echo "WARNING: ProxySQL only supports MySQL (DB_TYPE=mysqli); disabling proxysql component for DB_TYPE=${DB_TYPE}." >&2
  ENABLE_PROXYSQL="false"
fi

if [ "$STORAGE_TYPE" = "regional-pd" ] && [ "$ENABLE_UPLOADS" = "true" ]; then
  echo "WARNING: ENABLE_UPLOADS=true requires ReadWriteMany storage (filestore or nfs-ganesha); disabling uploads component for regional-pd." >&2
  ENABLE_UPLOADS="false"
fi

CONFIGURE_SMTP="${ENABLE_SMTP:-}"
if [ -z "$CONFIGURE_SMTP" ] && [ -t 0 ]; then
  read -rp "Do you want to configure an SMTP password for Moodle email delivery now? [y/N]: " smtp_answer
  case "$smtp_answer" in
    [yY]|[yY][eE][sS]) CONFIGURE_SMTP="true" ;;
    *) CONFIGURE_SMTP="false" ;;
  esac
fi

if [ "$CONFIGURE_SMTP" = "true" ] && [ -z "${SMTP_PASSWORD:-}" ] && [ -t 0 ]; then
  while true; do
    read -rsp "Enter SMTP password: " SMTP_PASSWORD
    echo
    if [ -z "$SMTP_PASSWORD" ]; then
      echo "SMTP password cannot be empty when SMTP is enabled. Please try again."
      continue
    fi
    read -rsp "Confirm SMTP password: " SMTP_PASSWORD_CONFIRM
    echo
    if [ "$SMTP_PASSWORD" = "$SMTP_PASSWORD_CONFIRM" ]; then
      unset SMTP_PASSWORD_CONFIRM
      break
    else
      echo "Passwords do not match. Please try again."
    fi
  done
fi

mkdir -p "$OUT_DIR"

COMPONENTS=""
if [ "$ENABLE_UPLOADS" = "true" ]; then
  COMPONENTS="${COMPONENTS}- ../../components/uploads
"
fi
if [ "$STORAGE_TYPE" = "regional-pd" ]; then
  COMPONENTS="${COMPONENTS}- ../../components/storage-regional-pd
"
elif [ "$STORAGE_TYPE" = "nfs-ganesha" ]; then
  COMPONENTS="${COMPONENTS}- ../../components/storage-nfs-ganesha
"
else
  COMPONENTS="${COMPONENTS}- ../../components/storage-filestore
"
fi
if [ "$ENABLE_PROXYSQL" = "true" ]; then
  COMPONENTS="${COMPONENTS}- ../../components/proxysql
"
fi
if [ "$ENABLE_SSL_REDIRECT" = "true" ]; then
  COMPONENTS="${COMPONENTS}- ../../components/ssl-redirect
"
fi

# Generate storage patches matching envs.sh
if [ "$STORAGE_TYPE" = "regional-pd" ] || [ "$STORAGE_TYPE" = "nfs-ganesha" ]; then
  cat > "$OUT_DIR/storage-patch.yaml" <<EOF
---
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: moodle-regional-pd-sc
parameters:
  type: "${PD_DISK_TYPE:-pd-balanced}"
  replication-type: regional-pd
allowedTopologies:
- matchLabelExpressions:
  - key: topology.gke.io/zone
    values:
    - "${ZONE:-<YOUR-PREFERED-REGION>-a}"
    - "${REPLICA_ZONE:-<YOUR-PREFERED-REGION>-b}"
---
apiVersion: v1
kind: PersistentVolume
metadata:
  name: pv-regional-pd
spec:
  capacity:
    storage: "${PD_DISK_SIZE:-200Gi}"
  accessModes:
  - "${PD_ACCESS_MODE:-ReadWriteOnce}"
  csi:
    driver: pd.csi.storage.gke.io
    volumeHandle: "projects/${PROJECT_ID:-<YOUR-PROJECT-ID>}/regions/${REGION:-<YOUR-PREFERED-REGION>}/disks/${PD_DISK_NAME:-<YOUR-REGIONAL-PD-NAME>}"
    fsType: ext4
  nodeAffinity:
    required:
      nodeSelectorTerms:
      - matchExpressions:
        - key: topology.gke.io/zone
          operator: In
          values:
          - "${ZONE:-<YOUR-PREFERED-REGION>-a}"
          - "${REPLICA_ZONE:-<YOUR-PREFERED-REGION>-b}"
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: pvc-regional-pd
  namespace: moodle
spec:
  accessModes:
  - "${PD_ACCESS_MODE:-ReadWriteOnce}"
  resources:
    requests:
      storage: "${PD_DISK_SIZE:-200Gi}"
    limits:
      storage: "${PD_DISK_SIZE:-200Gi}"
EOF
else
  cat > "$OUT_DIR/storage-patch.yaml" <<EOF
---
apiVersion: v1
kind: PersistentVolume
metadata:
  name: pv-filestore
spec:
  capacity:
    storage: "${PV_STORAGE_SIZE:-2.5Ti}"
  nfs:
    path: "/${FILESTORE_SHARE_NAME:-moodleshare}"
    server: "${FILESTORE_IP}"
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: pvc-filestore
  namespace: moodle
spec:
  resources:
    requests:
      storage: "${PVC_STORAGE_SIZE:-300Gi}"
    limits:
      storage: "${PVC_LIMIT_STORAGE_SIZE:-500Gi}"
EOF
fi

# Generate Moodle root path & ConfigMap patch
cat > "$OUT_DIR/moodle-config-patch.yaml" <<EOF
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: moodle-configmap
  namespace: moodle
data:
  MOODLE_ROOT_PATH: "/${MOODLE_ROOT_PATH_NO_SLASH}"
  MOODLE_DATAROOT_PATH: "/${MOODLE_ROOT_PATH_NO_SLASH}/moodledata"
  MOODLE_PATH: "/${MOODLE_ROOT_PATH_NO_SLASH}/moodle"
EOF

EXTRA_PATCHES=""
if [ "$MOODLE_ROOT_PATH_NO_SLASH" != "moodleroot-instance1" ]; then
  cat > "$OUT_DIR/moodle-mounts-patch.yaml" <<EOF
---
- op: replace
  path: /spec/template/spec/containers/0/volumeMounts/0/mountPath
  value: "/${MOODLE_ROOT_PATH_NO_SLASH}/moodle"
- op: replace
  path: /spec/template/spec/containers/0/volumeMounts/0/subPath
  value: "${MOODLE_ROOT_PATH_NO_SLASH}/moodle"
- op: replace
  path: /spec/template/spec/containers/0/volumeMounts/1/mountPath
  value: "/${MOODLE_ROOT_PATH_NO_SLASH}/moodledata"
- op: replace
  path: /spec/template/spec/containers/0/volumeMounts/1/subPath
  value: "${MOODLE_ROOT_PATH_NO_SLASH}/moodledata"
- op: replace
  path: /spec/template/spec/containers/0/volumeMounts/2/subPath
  value: "${MOODLE_ROOT_PATH_NO_SLASH}/etc/nginx"
- op: replace
  path: /spec/template/spec/containers/0/volumeMounts/3/subPath
  value: "${MOODLE_ROOT_PATH_NO_SLASH}/etc/php83"
EOF
  EXTRA_PATCHES="${EXTRA_PATCHES}- path: moodle-mounts-patch.yaml
  target:
    group: apps
    version: v1
    kind: Deployment
    name: moodle-deployment
"
  if [ "$ENABLE_UPLOADS" = "true" ]; then
    cat > "$OUT_DIR/moodle-uploads-mounts-patch.yaml" <<EOF
---
- op: replace
  path: /spec/template/spec/containers/0/volumeMounts/0/mountPath
  value: "/${MOODLE_ROOT_PATH_NO_SLASH}/moodle"
- op: replace
  path: /spec/template/spec/containers/0/volumeMounts/0/subPath
  value: "${MOODLE_ROOT_PATH_NO_SLASH}/moodle"
- op: replace
  path: /spec/template/spec/containers/0/volumeMounts/1/mountPath
  value: "/${MOODLE_ROOT_PATH_NO_SLASH}/moodledata"
- op: replace
  path: /spec/template/spec/containers/0/volumeMounts/1/subPath
  value: "${MOODLE_ROOT_PATH_NO_SLASH}/moodledata"
- op: replace
  path: /spec/template/spec/containers/0/volumeMounts/2/subPath
  value: "${MOODLE_ROOT_PATH_NO_SLASH}/etc/nginx-uploads"
- op: replace
  path: /spec/template/spec/containers/0/volumeMounts/3/subPath
  value: "${MOODLE_ROOT_PATH_NO_SLASH}/etc/php83-uploads"
EOF
    EXTRA_PATCHES="${EXTRA_PATCHES}- path: moodle-uploads-mounts-patch.yaml
  target:
    group: apps
    version: v1
    kind: Deployment
    name: moodle-deployment-uploads
"
  fi
fi

# Generate optional secrets patch with restrictive permissions
umask 077
SMTP_YAML_VALUE=""
if [ -n "${SMTP_PASSWORD:-}" ]; then
  # Single-quote YAML escape: replace ' with ''
  SMTP_YAML_VALUE=$(printf '%s' "$SMTP_PASSWORD" | sed "s/'/''/g")
fi
cat > "$OUT_DIR/moodle-optional-secrets-patch.yaml" <<EOF
---
apiVersion: v1
kind: Secret
metadata:
  name: moodle-optional-secrets
  namespace: moodle
type: Opaque
stringData:
  smtp-password: '${SMTP_YAML_VALUE}'
EOF
chmod 0600 "$OUT_DIR/moodle-optional-secrets-patch.yaml"

cat > "$OUT_DIR/kustomization.yaml" <<EOF
---
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
- ../../base

components:
${COMPONENTS}
patches:
- path: storage-patch.yaml
- path: moodle-config-patch.yaml
- path: moodle-optional-secrets-patch.yaml
${EXTRA_PATCHES}
EOF

echo "Generated local Kustomize overlay at: $OUT_DIR"
echo "Preview rendered manifests with: kubectl kustomize $OUT_DIR"
echo "Deploy to GKE with:              kubectl apply -k $OUT_DIR"
