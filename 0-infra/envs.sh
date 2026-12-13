#!/bin/bash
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

# environment variables required for the infra-creation script to run
# make changes to your project, region, zone and networking resources
# ip ranges here described are suggestive and can be adjusted to fit production's needs

export PROJECT_NUMBER="<YOUR-PROJECT-NUMBER>"
export PROJECT_ID="<YOUR-PROJECT-ID>"
export REGION="<YOUR-PREFERED-REGION>"
export ZONE="$REGION-a"
export REPLICA_ZONE="$REGION-b" # Secondary zone in $REGION used for Regional Replicated Persistent Disks

# Network topology: "standalone" (creates VPC/subnet/NAT/PSA/SCP) or "shared_vpc" (uses pre-provisioned Host Project VPC)
export NETWORK_MODE="${NETWORK_MODE:-standalone}"
export SHARED_VPC_HOST_PROJECT="${SHARED_VPC_HOST_PROJECT:-}"

export VPC_NAME="<YOUR-VPC-NAME>"
export SUBNET_NAME="<YOUR-SUBNET-NAME>"
export SUBNET_RANGE="10.10.0.0/24"
export GLOBAL_STATIC_IP_NAME="${GLOBAL_STATIC_IP_NAME:-moodle-ingress-ip}"

# gke specific variables
export NODE_SA_EMAIL="$PROJECT_NUMBER-compute@developer.gserviceaccount.com"
export GKE_POD_RANGE_NAME="${GKE_POD_RANGE_NAME:-pod-range-gke-1}"
export GKE_SVC_RANGE_NAME="${GKE_SVC_RANGE_NAME:-svc-range-gke-1}"
export GKE_POD_RANGE="10.168.0.0/14"
export GKE_SVC_RANGE="10.172.0.0/19"
export GKE_MASTER_IPV4_RANGE="10.10.1.0/28"

# cloud build specific variables
export CLOUD_BUILD_SA_EMAIL="$PROJECT_NUMBER@cloudbuild.gserviceaccount.com"

# if you have VMs in a different subnet, make sure to include it here, separated by comma (,)
export MASTER_AUTHORIZED_NETWORKS="10.11.0.6/32"

# peering ranges for managed services, such as cloud sql and filestore (standalone mode)
export MYSQL_PEERING_RANGE_NAME="${MYSQL_PEERING_RANGE_NAME:-moodle-managed-range-mysql}"
export FILESTORE_PEERING_RANGE_NAME="${FILESTORE_PEERING_RANGE_NAME:-moodle-managed-range-filestore}"
export MOODLE_MYSQL_MANAGED_PEERING_RANGE="10.9.0.0"
export MOODLE_FILESTORE_MANAGED_PEERING_RANGE="10.12.0.0"

# Dedicated PSC subnetwork for Memorystore for Valkey Cluster / Redis Cluster (standalone mode)
export PSC_SUBNET_NAME="${PSC_SUBNET_NAME:-}"
export PSC_SUBNET_RANGE="${PSC_SUBNET_RANGE:-10.14.0.0/24}"

# NAT config
export NAT_CONFIG="<YOUR-NAT-CONFIG-NAME>"
export NAT_ROUTER="<YOUR-NAT-CONFIG-ROUTER>"

# db & gke specific variables
export GKE_NAME="<YOUR-GKE-CLUSTER-NAME>"
# GKE_MODE controls whether GKE is provisioned in "autopilot" (recommended, scales to $0 pod compute when paused) or "standard" mode:
export GKE_MODE="${GKE_MODE:-autopilot}"
export MOODLE_REPLICAS="${MOODLE_REPLICAS:-3}"
export ARTIFACT_REGISTRY_NAME="${ARTIFACT_REGISTRY_NAME:-moodle-filestore}"
export JUMPBOX_VM_NAME="${JUMPBOX_VM_NAME:-vm-jumpbox-moodle}"
# DB_TYPE selects the Moodle database engine ("mysqli" for Cloud SQL MySQL 8.4, or "pgsql" for Cloud SQL PostgreSQL / AlloyDB):
export DB_TYPE="${DB_TYPE:-mysqli}"
export CLOUD_SQL_EDITION="${CLOUD_SQL_EDITION:-ENTERPRISE}"
export MYSQL_INSTANCE_NAME="<YOUR-MYSQL-INSTANCE-NAME>"
# Moodle 5.0+ requires MySQL 8.4 (MYSQL_8_4) or PostgreSQL 15+ (POSTGRES_16). Use MYSQL_8_0 only if deploying Moodle 4.x.
export MYSQL_DATABASE_VERSION="${MYSQL_DATABASE_VERSION:-MYSQL_8_4}"
export POSTGRES_DATABASE_VERSION="${POSTGRES_DATABASE_VERSION:-POSTGRES_16}"
# MYSQL_ROOT_PASSWORD is not set here to avoid hardcoding secrets.
# It will be prompted for during infra-creation.sh if not already set.
export MYSQL_DB="<YOUR-MOODLE-DB-NAME>"
export MYSQL_MOODLE_DB_CHARSET="utf8mb4" #recommended charset for Moodle. Change only if necessary.
export MYSQL_MOODLE_DB_COLLATION="utf8mb4_unicode_ci" #recommended collation for Moodle. Change only if necessary.

# other managed services variables
export REDIS_NAME="<YOUR-REDIS-CACHE-NAME>"
export REDIS_CLUSTER_NAME="${REDIS_CLUSTER_NAME:-<YOUR-REDIS-CLUSTER-NAME>}"
export REDIS_CLUSTER_SHARD_COUNT="${REDIS_CLUSTER_SHARD_COUNT:-3}"
export REDIS_CLUSTER_REPLICA_COUNT="${REDIS_CLUSTER_REPLICA_COUNT:-1}"
export REDIS_CLUSTER_NODE_TYPE="${REDIS_CLUSTER_NODE_TYPE:-redis-standard-small}"
export VALKEY_CLUSTER_NAME="${VALKEY_CLUSTER_NAME:-<YOUR-VALKEY-CLUSTER-NAME>}"
export VALKEY_ENGINE_VERSION="${VALKEY_ENGINE_VERSION:-VALKEY_8_0}"
export VALKEY_SHARD_COUNT="${VALKEY_SHARD_COUNT:-3}"
export VALKEY_REPLICA_COUNT="${VALKEY_REPLICA_COUNT:-1}"
export VALKEY_NODE_TYPE="${VALKEY_NODE_TYPE:-standard-small}"

# ==============================================================================
# Storage Modality, Selective Adoption & Configurable Sizes
# ==============================================================================
# STORAGE_TYPE controls which shared storage backend is provisioned and configured:
#   - "filestore"   : Google Cloud Filestore NFS (ReadWriteMany across multiple nodes/pods)
#   - "regional-pd" : Regional Replicated Persistent Disk across $ZONE and $REPLICA_ZONE
#                     (synchronous block replication via pd.csi.storage.gke.io; lower cost)
#   - "none"        : Skip storage creation in infra-creation.sh (bring your own storage/PVC)
export STORAGE_TYPE="${STORAGE_TYPE:-filestore}"

# Selective infrastructure toggles (set to "false" to skip provisioning specific services)
export CREATE_CLOUD_SQL="${CREATE_CLOUD_SQL:-true}"
export CREATE_REDIS="${CREATE_REDIS:-true}"
# Set CREATE_VALKEY_CLUSTER="true" (and CREATE_REDIS="false") for Memorystore for Valkey Cluster (VALKEY_8_0),
# or CREATE_REDIS_CLUSTER="true" for Memorystore for Redis Cluster (both compatible with Moodle 5.2+ RedisCluster).
export CREATE_VALKEY_CLUSTER="${CREATE_VALKEY_CLUSTER:-false}"
export CREATE_REDIS_CLUSTER="${CREATE_REDIS_CLUSTER:-false}"
export CREATE_JUMPBOX="${CREATE_JUMPBOX:-true}"

# ==============================================================================
# Usage attribution
# ==============================================================================
# Resources created by infra-creation.sh (and Redis recreated by infra-resume.sh) are labeled
# goog-packaged-solution=$SOLUTION_ATTRIBUTION_SLUG so Google can measure adoption of this
# solution. The label carries no personal or customer data. Set to "false" to opt out.
export ENABLE_SOLUTION_ATTRIBUTION="${ENABLE_SOLUTION_ATTRIBUTION:-true}"
export SOLUTION_ATTRIBUTION_SLUG="${SOLUTION_ATTRIBUTION_SLUG:-moodle-on-gcp}"

if [ "$STORAGE_TYPE" = "filestore" ]; then
  export CREATE_FILESTORE="${CREATE_FILESTORE:-true}"
  export CREATE_REGIONAL_PD="${CREATE_REGIONAL_PD:-false}"
elif [ "$STORAGE_TYPE" = "regional-pd" ]; then
  export CREATE_FILESTORE="${CREATE_FILESTORE:-false}"
  export CREATE_REGIONAL_PD="${CREATE_REGIONAL_PD:-true}"
else
  export CREATE_FILESTORE="${CREATE_FILESTORE:-false}"
  export CREATE_REGIONAL_PD="${CREATE_REGIONAL_PD:-false}"
fi

# --- Option A: Cloud Filestore Configuration ---
export FILESTORE_NAME="<YOUR-FILESTORE-NAME>"
export FILESTORE_IP_ADDRESS="${FILESTORE_IP_ADDRESS:-<YOUR-FILESTORE-INTERNAL-IP>}"
# Supported FILESTORE_TIER values:
#   - BASIC_SSD  (minimum capacity: 2.5TB)
#   - BASIC_HDD  (minimum capacity: 1TB)
#   - ZONAL      (minimum capacity: 1TB)
#   - REGIONAL   (minimum capacity: 1TB, multi-zone HA)
#   - ENTERPRISE (minimum capacity: 1TB, multi-zone HA)
export FILESTORE_TIER="${FILESTORE_TIER:-BASIC_SSD}"
export FILESTORE_SHARE_NAME="${FILESTORE_SHARE_NAME:-moodleshare}"
export FILESTORE_CAPACITY="${FILESTORE_CAPACITY:-2.5TB}"
export FILESTORE_MOUNT="/mnt/filestore1"

# --- Option B: Regional Replicated Persistent Disk (Regional PD) Configuration ---
export PD_DISK_NAME="${PD_DISK_NAME:-<YOUR-REGIONAL-PD-NAME>}"
# Supported PD_DISK_TYPE values: pd-balanced (default), pd-ssd, pd-standard, hyperdisk-balanced-high-availability
export PD_DISK_TYPE="${PD_DISK_TYPE:-pd-balanced}"
export PD_DISK_SIZE="${PD_DISK_SIZE:-200Gi}"
# Access mode for Regional PD: ReadWriteOnce (standard for ext4 on pd-balanced/pd-ssd) or ReadWriteMany
export PD_ACCESS_MODE="${PD_ACCESS_MODE:-ReadWriteOnce}"

# --- Kubernetes PersistentVolume (PV) and PersistentVolumeClaim (PVC) Sizes ---
if [ "$STORAGE_TYPE" = "regional-pd" ]; then
  export PV_STORAGE_SIZE="${PV_STORAGE_SIZE:-200Gi}"
  export PVC_STORAGE_SIZE="${PVC_STORAGE_SIZE:-200Gi}"
  export PVC_LIMIT_STORAGE_SIZE="${PVC_LIMIT_STORAGE_SIZE:-200Gi}"
  export PVC_CLAIM_NAME="${PVC_CLAIM_NAME:-pvc-regional-pd}"
else
  export PV_STORAGE_SIZE="${PV_STORAGE_SIZE:-2.5Ti}"
  export PVC_STORAGE_SIZE="${PVC_STORAGE_SIZE:-300Gi}"
  export PVC_LIMIT_STORAGE_SIZE="${PVC_LIMIT_STORAGE_SIZE:-500Gi}"
  export PVC_CLAIM_NAME="${PVC_CLAIM_NAME:-pvc-filestore}"
fi

# variables for config files and companion shell scripts

# you can change this to any instance name for your current instance, later you can change this
# if you plan to install a different instance, rename it to some different squad name, etc.
export MOODLE_ROOT_PATH="/moodleroot-instance1"
export MOODLE_ROOT_PATH_NO_SLASH="${MOODLE_ROOT_PATH/?}"
export MOODLE_ROOT_IN_FILESTORE="$FILESTORE_MOUNT/$MOODLE_ROOT_PATH_NO_SLASH"

validate_moodle_envs() {
  local missing=0
  for var_name in PROJECT_NUMBER PROJECT_ID REGION; do
    local val="${!var_name:-}"
    if [ -z "$val" ] || [[ "$val" == \<*\> ]]; then
      echo "Error: Environment variable $var_name is not configured in 0-infra/envs.sh (current value: '$val')." >&2
      missing=1
    fi
  done
  if [ "$missing" -ne 0 ]; then
    echo "Please update 0-infra/envs.sh with your GCP project values before running this script." >&2
    return 1
  fi
}
