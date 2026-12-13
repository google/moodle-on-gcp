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
# Pre-flight validation for Shared VPC deployments (network_mode = "shared_vpc").
# Verifies Service Project attachment, Host VPC & subnet existence, GKE secondary
# ranges, and required GKE Service Agent IAM bindings before `terraform apply`.
#
# Usage:
#   ./0-infra/terraform/scripts/preflight-shared-vpc.sh \
#     --service-project <SERVICE_PROJECT_ID> \
#     --host-project <HOST_PROJECT_ID> \
#     --network <SHARED_VPC_NAME> \
#     --subnet <SHARED_SUBNET_NAME> \
#     --region <REGION> \
#     [--pods-range pod-range-gke-1] \
#     [--services-range svc-range-gke-1]
#
#   Or parse values directly from a .tfvars file:
#   ./0-infra/terraform/scripts/preflight-shared-vpc.sh --var-file 0-infra/terraform/terraform.tfvars

set -eo pipefail

SERVICE_PROJECT=""
HOST_PROJECT=""
NETWORK_NAME=""
SUBNET_NAME=""
REGION=""
PODS_RANGE="pod-range-gke-1"
SERVICES_RANGE="svc-range-gke-1"
VAR_FILE=""

usage() {
  cat >&2 <<'EOF'
Usage:
  preflight-shared-vpc.sh --var-file <path/to/terraform.tfvars>
  preflight-shared-vpc.sh --service-project <ID> --host-project <ID> --network <VPC> --subnet <SUBNET> --region <REGION> [--pods-range <NAME>] [--services-range <NAME>]
EOF
  exit 1
}

extract_tfvar() {
  local key="$1"
  local file="$2"
  grep -E "^[[:space:]]*${key}[[:space:]]*=" "$file" | head -n 1 | sed -E 's/^[^=]*=[[:space:]]*"([^"]*)".*/\1/'
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --var-file)
      VAR_FILE="$2"
      shift 2
      ;;
    --service-project)
      SERVICE_PROJECT="$2"
      shift 2
      ;;
    --host-project)
      HOST_PROJECT="$2"
      shift 2
      ;;
    --network)
      NETWORK_NAME="$2"
      shift 2
      ;;
    --subnet)
      SUBNET_NAME="$2"
      shift 2
      ;;
    --region)
      REGION="$2"
      shift 2
      ;;
    --pods-range)
      PODS_RANGE="$2"
      shift 2
      ;;
    --services-range)
      SERVICES_RANGE="$2"
      shift 2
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

if [ -n "$VAR_FILE" ]; then
  if [ ! -f "$VAR_FILE" ]; then
    echo "Error: Var file not found: $VAR_FILE" >&2
    exit 1
  fi
  SERVICE_PROJECT="${SERVICE_PROJECT:-$(extract_tfvar "project_id" "$VAR_FILE")}"
  REGION="${REGION:-$(extract_tfvar "region" "$VAR_FILE")}"
  HOST_PROJECT="${HOST_PROJECT:-$(extract_tfvar "host_project_id" "$VAR_FILE")}"
  NETWORK_NAME="${NETWORK_NAME:-$(extract_tfvar "network_name" "$VAR_FILE")}"
  SUBNET_NAME="${SUBNET_NAME:-$(extract_tfvar "gke_subnet_name" "$VAR_FILE")}"
  parsed_pods="$(extract_tfvar "gke_pods_range_name" "$VAR_FILE" || true)"
  parsed_svcs="$(extract_tfvar "gke_services_range_name" "$VAR_FILE" || true)"
  [ -n "$parsed_pods" ] && PODS_RANGE="$parsed_pods"
  [ -n "$parsed_svcs" ] && SERVICES_RANGE="$parsed_svcs"
fi

for req in SERVICE_PROJECT HOST_PROJECT NETWORK_NAME SUBNET_NAME REGION; do
  val="${!req:-}"
  if [ -z "$val" ] || [[ "$val" == \<*\> ]]; then
    echo "Error: Missing or placeholder value for $req ('$val')." >&2
    usage
  fi
done

if ! command -v gcloud >/dev/null 2>&1; then
  echo "Error: gcloud CLI is required to run Shared VPC pre-flight checks." >&2
  exit 1
fi

echo "=== Shared VPC Pre-Flight Validation ==="
echo "  Service Project : $SERVICE_PROJECT"
echo "  Host Project    : $HOST_PROJECT"
echo "  Shared VPC      : $NETWORK_NAME"
echo "  Subnetwork      : $SUBNET_NAME ($REGION)"
echo "  Secondary Ranges: pods=$PODS_RANGE, services=$SERVICES_RANGE"

FAILURES=0

# 1. Verify Service Project is attached to Host Project
ACTUAL_HOST="$(gcloud compute shared-vpc get-host-project "$SERVICE_PROJECT" --format='value(name)' 2>/dev/null || true)"
if [ "$ACTUAL_HOST" != "$HOST_PROJECT" ]; then
  echo "FAIL: Service project '$SERVICE_PROJECT' is not attached to Shared VPC host project '$HOST_PROJECT' (got: '${ACTUAL_HOST:-none}')." >&2
  FAILURES=$((FAILURES + 1))
else
  echo "PASS: Service project '$SERVICE_PROJECT' is attached to Host Project '$HOST_PROJECT'."
fi

# 2. Verify Host Project VPC exists
if gcloud compute networks describe "$NETWORK_NAME" --project="$HOST_PROJECT" >/dev/null 2>&1; then
  echo "PASS: Shared VPC network '$NETWORK_NAME' found in Host Project '$HOST_PROJECT'."
else
  echo "FAIL: Shared VPC network '$NETWORK_NAME' not found or not readable in Host Project '$HOST_PROJECT'." >&2
  FAILURES=$((FAILURES + 1))
fi

# 3. Verify Subnetwork and GKE secondary IP ranges exist
SECONDARY_RANGES="$(gcloud compute networks subnets describe "$SUBNET_NAME" \
  --project="$HOST_PROJECT" \
  --region="$REGION" \
  --format='value(secondaryIpRanges[].rangeName)' 2>/dev/null || true)"

if [ -z "$SECONDARY_RANGES" ]; then
  echo "FAIL: Subnetwork '$SUBNET_NAME' in '$REGION' not found or has no secondary IP ranges." >&2
  FAILURES=$((FAILURES + 1))
else
  for range_name in "$PODS_RANGE" "$SERVICES_RANGE"; do
    if printf '%s\n' "$SECONDARY_RANGES" | tr ';' '\n' | grep -Fxq "$range_name"; then
      echo "PASS: Secondary range '$range_name' exists on subnetwork '$SUBNET_NAME'."
    else
      echo "FAIL: Secondary range '$range_name' missing on subnetwork '$SUBNET_NAME' (available: $SECONDARY_RANGES)." >&2
      FAILURES=$((FAILURES + 1))
    fi
  done
fi

# 4. Advisory check for GKE Service Agent IAM on Host Project
PROJECT_NUMBER="$(gcloud projects describe "$SERVICE_PROJECT" --format='value(projectNumber)' 2>/dev/null || true)"
if [ -n "$PROJECT_NUMBER" ]; then
  GKE_SA="serviceAccount:service-${PROJECT_NUMBER}@container-engine-robot.iam.gserviceaccount.com"
  SUBNET_IAM="$(gcloud compute networks subnets get-iam-policy "$SUBNET_NAME" \
    --project="$HOST_PROJECT" \
    --region="$REGION" \
    --format='value(bindings.members)' 2>/dev/null || true)"
  if printf '%s\n' "$SUBNET_IAM" | grep -Fq "$GKE_SA"; then
    echo "PASS: GKE service agent ($GKE_SA) has IAM binding on subnetwork '$SUBNET_NAME'."
  else
    echo "WARN: Could not verify roles/compute.networkUser for $GKE_SA on subnetwork '$SUBNET_NAME'."
    echo "      Ensure NetOps granted roles/compute.networkUser on the subnet and roles/container.hostServiceAgentUser on '$HOST_PROJECT'."
  fi
fi

# 5. Advisory check for Google Cloud Load Balancer health-check firewall rule on Host VPC
# Avoid server-side `network:<name>` filters because the Compute API rejects
# hyphenated VPC names in that expression; filter client-side by network basename.
GCLB_FW="$(gcloud compute firewall-rules list \
  --project="$HOST_PROJECT" \
  --filter='direction=INGRESS AND disabled=false' \
  --format='value[separator=|](network.basename(),sourceRanges,allowed)' 2>/dev/null || true)"
if printf '%s\n' "$GCLB_FW" | awk -F'|' -v net="$NETWORK_NAME" '
  $1 == net {
    src = $2
    allowed = $3
    allows_8080 = (allowed ~ /(^|[^0-9])8080([^0-9]|$)/ || allowed ~ /'\''IPProtocol'\'': '\''all'\''/ || (allowed ~ /'\''IPProtocol'\'': '\''tcp'\''/ && allowed !~ /'\''ports'\'':/))
    if (allows_8080) {
      if (index(src, "130.211.0.0/22") > 0 || index(src, "0.0.0.0/0") > 0) has_130 = 1
      if (index(src, "35.191.0.0/16") > 0 || index(src, "0.0.0.0/0") > 0) has_35 = 1
    }
  }
  END { exit (has_130 && has_35 ? 0 : 1) }
'; then
  echo "PASS: Host VPC '$NETWORK_NAME' has an ingress firewall rule allowing GCLB health checks (130.211.0.0/22, 35.191.0.0/16) to port 8080."
else
  echo "WARN: Could not confirm a GCLB health-check ingress firewall rule on '$HOST_PROJECT/$NETWORK_NAME' for port 8080."
  echo "      On Shared VPC, GKE Ingress cannot create Host Project firewalls automatically. Ask NetOps to run:"
  echo "      gcloud compute firewall-rules create allow-gclb-hc-moodle --project=$HOST_PROJECT --network=$NETWORK_NAME --direction=INGRESS --action=ALLOW --rules=tcp:8080 --source-ranges=130.211.0.0/22,35.191.0.0/16"
fi

if [ "$FAILURES" -ne 0 ]; then
  echo "Shared VPC pre-flight failed with $FAILURES blocking issue(s)." >&2
  exit 1
fi

echo "Shared VPC pre-flight passed. Ready to run: terraform -chdir=0-infra/terraform plan"
