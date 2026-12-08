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
# Safe Terraform Teardown Script for Moodle on GCP (0-infra/terraform/scripts/teardown.sh).
#
# Features:
#   - Optional Kubernetes namespace cleanup (--delete-k8s-workloads) so GKE Ingress,
#     Cloud Load Balancer NEGs, and Regional PD attachments release cleanly before destroy.
#   - Shared VPC safety guard: verifies Host Project VPC/subnets are never in Terraform state
#     when network_mode == "shared_vpc".
#   - Deletion protection pre-check: alerts clearly before destroy if stateful resources or GKE
#     have deletion_protection enabled.
#   - Plan-only dry run (--plan-only) and non-interactive mode (--yes).
#
# Usage:
#   ./0-infra/terraform/scripts/teardown.sh \
#     [--var-file <path>] \
#     [--delete-k8s-workloads] \
#     [--k8s-namespace moodle] \
#     [--plan-only] \
#     [--yes]

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

VAR_FILE=""
DELETE_K8S_WORKLOADS="false"
K8S_NAMESPACE="moodle"
PLAN_ONLY="false"
AUTO_APPROVE="false"

usage() {
  cat >&2 <<'EOF'
Usage:
  teardown.sh [--var-file <path>] [--delete-k8s-workloads] [--k8s-namespace moodle] [--plan-only] [--yes]

Options:
  --var-file <path>       Path to a .tfvars file (defaults to 0-infra/terraform/terraform.tfvars if present).
  --delete-k8s-workloads  Delete the Moodle Kubernetes namespace first so LBs/NEGs/PVCs detach cleanly.
  --k8s-namespace <name>  Kubernetes namespace to delete when --delete-k8s-workloads is set (default: moodle).
  --plan-only             Preview destruction via `terraform plan -destroy` without deleting resources.
  --yes, -y               Skip interactive confirmation prompts.
EOF
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --var-file)
      VAR_FILE="$2"
      shift 2
      ;;
    --delete-k8s-workloads)
      DELETE_K8S_WORKLOADS="true"
      shift
      ;;
    --k8s-namespace)
      K8S_NAMESPACE="$2"
      shift 2
      ;;
    --plan-only)
      PLAN_ONLY="true"
      shift
      ;;
    --yes|-y)
      AUTO_APPROVE="true"
      shift
      ;;
    -h|--help)
      usage
      ;;
    *)
      echo "Error: Unknown argument '$1'." >&2
      usage
      ;;
  esac
done

if ! command -v terraform >/dev/null 2>&1; then
  echo "Error: terraform CLI is required." >&2
  exit 1
fi

TF_VAR_ARGS=()
if [ -n "$VAR_FILE" ]; then
  if [ ! -f "$VAR_FILE" ]; then
    echo "Error: Var file not found: $VAR_FILE" >&2
    exit 1
  fi
  VAR_FILE_ABS="$(cd "$(dirname "$VAR_FILE")" && pwd)/$(basename "$VAR_FILE")"
  TF_VAR_ARGS+=("-var-file=$VAR_FILE_ABS")
elif [ -f "$TF_DIR/terraform.tfvars" ]; then
  TF_VAR_ARGS+=("-var-file=$TF_DIR/terraform.tfvars")
fi

# Inspect Terraform state for safety guards (Shared VPC isolation & deletion_protection)
STATE_LIST="$(terraform -chdir="$TF_DIR" state list 2>/dev/null || true)"
if [ -z "$STATE_LIST" ]; then
  echo "No resources found in Terraform state under $TF_DIR. Nothing to destroy."
  exit 0
fi

NETWORK_MODE="$(terraform -chdir="$TF_DIR" output -raw network_mode 2>/dev/null || true)"
CLUSTER_NAME="$(terraform -chdir="$TF_DIR" output -raw gke_cluster_name 2>/dev/null || true)"

echo "=================================================================="
echo "Moodle on GCP — Terraform Teardown"
echo "  Terraform Dir : $TF_DIR"
echo "  Network Mode  : ${NETWORK_MODE:-unknown}"
echo "  GKE Cluster   : ${CLUSTER_NAME:-none}"
echo "  Clean K8s NS  : $DELETE_K8S_WORKLOADS (namespace: $K8S_NAMESPACE)"
echo "  Plan Only     : $PLAN_ONLY"
echo "=================================================================="

# Guard 1: Verify Shared VPC Host Project networks are never managed in state
if [ "$NETWORK_MODE" = "shared_vpc" ]; then
  if printf '%s\n' "$STATE_LIST" | grep -qE '^module\.network\.google_compute_(network|subnetwork)\.'; then
    echo "FAIL: Safety guard triggered! Managed VPC/subnetwork resources were found in state while network_mode=shared_vpc." >&2
    exit 1
  fi
  echo "PASS: Shared VPC safety guard verified (zero Host Project VPC/subnetwork resources in state)."
fi

# Guard 2: Warn if deletion_protection is still enabled in state
STATE_JSON="$(terraform -chdir="$TF_DIR" show -json 2>/dev/null || true)"
if [ -n "$STATE_JSON" ] && command -v python3 >/dev/null 2>&1; then
  PROTECTED="$(printf '%s' "$STATE_JSON" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)

def walk(mod):
    hits = []
    for r in mod.get("resources", []):
        if r.get("mode") != "managed":
            continue
        vals = r.get("values") or {}
        if vals.get("deletion_protection") is True or vals.get("deletion_protection_enabled") is True:
            hits.append(r.get("address", r.get("name", "unknown")))
    for child in mod.get("child_modules", []):
        hits.extend(walk(child))
    return hits

root = (data.get("values") or {}).get("root_module") or {}
for addr in walk(root):
    print(addr)
')"
  if [ -n "$PROTECTED" ]; then
    echo "WARNING: The following resources have deletion_protection enabled in Terraform state:" >&2
    printf '  - %s\n' $PROTECTED >&2
    echo "Set deletion_protection = false in your .tfvars and run 'terraform -chdir=0-infra/terraform apply' before tearing down." >&2
    if [ "$PLAN_ONLY" != "true" ]; then
      exit 1
    fi
  fi
fi

if [ "$PLAN_ONLY" = "true" ]; then
  echo "Running destroy plan preview..."
  terraform -chdir="$TF_DIR" plan -destroy "${TF_VAR_ARGS[@]}"
  exit 0
fi

if [ "$AUTO_APPROVE" != "true" ]; then
  read -rp "Proceed with Terraform teardown of Moodle infrastructure? [y/N]: " confirm
  if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
  fi
fi

# Optional Step 1: Release Kubernetes Ingress, Load Balancers, NEGs, and PVCs cleanly
if [ "$DELETE_K8S_WORKLOADS" = "true" ]; then
  if command -v kubectl >/dev/null 2>&1; then
    GET_CREDS_CMD="$(terraform -chdir="$TF_DIR" output -raw gke_get_credentials_command 2>/dev/null || true)"
    if [ -n "$GET_CREDS_CMD" ] && command -v gcloud >/dev/null 2>&1; then
      echo "Fetching GKE credentials for clean Kubernetes workload removal..."
      eval "$GET_CREDS_CMD" || true
    fi
    if kubectl get namespace "$K8S_NAMESPACE" >/dev/null 2>&1; then
      echo "Deleting Kubernetes namespace '$K8S_NAMESPACE' to release Ingress/LB/NEG and PVC attachments..."
      kubectl delete namespace "$K8S_NAMESPACE" --wait=true --timeout=300s || true
    else
      echo "Kubernetes namespace '$K8S_NAMESPACE' not found, continuing."
    fi
  else
    echo "WARNING: kubectl not found in PATH; skipping --delete-k8s-workloads step." >&2
  fi
fi

# Step 2: Execute Terraform destroy
echo "Executing terraform destroy..."
if [ "$AUTO_APPROVE" = "true" ]; then
  terraform -chdir="$TF_DIR" destroy -auto-approve "${TF_VAR_ARGS[@]}"
else
  terraform -chdir="$TF_DIR" destroy "${TF_VAR_ARGS[@]}"
fi

echo "Terraform teardown completed cleanly."
