# Moodle on GCP — Modular Terraform Infrastructure (CFF Pattern)

This directory provides a declarative, modular Terraform implementation following **Cloud Foundation Fabric (CFF)** conventions alongside the sequential `gcloud` scripts in `0-infra/`.

## Features

- **Dual Networking Modes (`network_mode`)**:
  - `standalone` (default): provisions a dedicated custom VPC, GKE subnet with secondary Pod/Service ranges, Cloud Router + Cloud NAT, Private Service Access (PSA) peering (`deletion_policy = "ABANDON"` for reliable teardown), optional Memorystore Redis Cluster PSC subnet, and IAP-only SSH firewall rule.
  - `shared_vpc`: consumes a pre-provisioned Shared VPC and subnet from a Host Project via read-only data sources with `postcondition` validation on GKE secondary ranges. Zero Host Project mutations are made by default (`manage_shared_vpc_iam = false`), preserving strict NetOps/AppOps separation.
- **Compute**: Private GKE **Autopilot** (recommended default) or **Standard** (Dataplane V2, Workload Identity, Filestore & PD CSI drivers) with a dedicated least-privilege node Service Account.
- **Database**: Private Cloud SQL for **MySQL 8.4** (default) or **PostgreSQL 16**, optional Regional HA and Read Replica, `ENCRYPTED_ONLY` SSL mode, and auto-generated credentials stored in **Secret Manager**.
- **Caching & Locking**: Memorystore for **Valkey Cluster** (`valkey_cluster`, `VALKEY_8_0`, PSC auto-connection), Memorystore for **Redis Cluster** (`cluster`), Memorystore for **Redis** (`instance`, `REDIS_7_2`, AUTH stored in Secret Manager), or `none`.
- **Storage**: Cloud **Filestore** (zonal/regional RWX NFS), **Regional Replicated Persistent Disk** (`pd-balanced` / `pd-ssd` / `hyperdisk-balanced-high-availability`), or `none`.
- **Safe Teardown**: `scripts/teardown.sh` protects Shared VPC Host Projects, checks `deletion_protection` flags before destroying, and optionally cleans up Kubernetes Ingress/PVC resources (`--delete-k8s-workloads`) before `terraform destroy`.

## Module Structure

| Path | Responsibility |
| :--- | :--- |
| `versions.tf`, `variables.tf`, `main.tf`, `outputs.tf` | Root configuration, conditional API enablement (`disable_on_destroy = false`), and `k8s/create-overlay.sh` output bridge. |
| `modules/network/` | Standalone VPC/NAT/PSA/IAP firewall **or** pre-provisioned Shared VPC lookups + optional Host Project IAM. |
| `modules/gke/` | Private GKE Autopilot or Standard cluster + dedicated node Service Account. |
| `modules/database/` | Cloud SQL MySQL 8.4 / PostgreSQL 16, optional Read Replica, and Secret Manager password storage. |
| `modules/redis/` | Memorystore for Valkey Cluster (`google_memorystore_instance` + `gcp-memorystore` SCP), Memorystore for Redis Cluster (`gcp-memorystore-redis` SCP), or Memorystore Redis instance (with Secret Manager AUTH). |
| `modules/storage/` | Cloud Filestore NFS or Regional Replicated Persistent Disk (`google_compute_region_disk`). |
| `modules/platform/` | Artifact Registry Docker repository, Global Static IP (`moodle-ingress-ip`), and optional IAP-only Jumpbox VM. |

## Quickstart

### Option A: Standalone VPC (Low-Cost Regional PD or Production HA)

```bash
cp 0-infra/terraform/examples/standalone-regional-pd.tfvars.example 0-infra/terraform/terraform.tfvars
# Edit 0-infra/terraform/terraform.tfvars and replace all <YOUR-...> placeholders

terraform -chdir=0-infra/terraform init
terraform -chdir=0-infra/terraform plan
terraform -chdir=0-infra/terraform apply
```

### Option B: Pre-Provisioned Shared VPC (`network_mode = "shared_vpc"`)

```bash
cp 0-infra/terraform/examples/shared-vpc-enterprise.tfvars.example 0-infra/terraform/terraform.tfvars
# Edit 0-infra/terraform/terraform.tfvars with your Service Project and Host Project coordinates

# 1. Verify Shared VPC attachment, secondary ranges, GKE service agent IAM, and GCLB firewall rule
./0-infra/terraform/scripts/preflight-shared-vpc.sh --var-file 0-infra/terraform/terraform.tfvars

# 2. Provision Moodle resources strictly inside the Service Project
terraform -chdir=0-infra/terraform init
terraform -chdir=0-infra/terraform plan
terraform -chdir=0-infra/terraform apply
```

> **Shared VPC Ingress Firewall Prerequisite:** Because the Service Project GKE Ingress controller does not hold `roles/compute.securityAdmin` on the Host Project, ensure NetOps allows Google Cloud Load Balancer health-check probes (`130.211.0.0/22` and `35.191.0.0/16`) to reach `tcp:8080` on the Shared VPC. For Memorystore for Valkey Cluster (`redis_config.mode = "valkey_cluster"`), NetOps must also pre-provision a `gcp-memorystore` Service Connection Policy on the Host VPC in the target region.
>
> **Cloud SQL TLS (`ENCRYPTED_ONLY`):** `modules/database` enforces `ssl_mode = "ENCRYPTED_ONLY"`. `k8s/base/moodle-configmap.yaml` defaults to `DB_SSL_MODE: 'require'`, which writes `'ssl' => 'require'` into Moodle's `config.php` before running `install_database.php` over TLS.

## Connecting Outputs to Kustomize (`k8s/`)

After `terraform apply`, generate your local Kustomize overlay using the built-in output snippet:

```bash
# Connect kubectl to GKE
eval "$(terraform -chdir=0-infra/terraform output -raw gke_get_credentials_command)"

# Export storage & project variables for k8s/create-overlay.sh
eval "$(terraform -chdir=0-infra/terraform output -raw k8s_overlay_env_snippet)"
./k8s/create-overlay.sh
kubectl apply -k k8s/overlays/local
```

Retrieve auto-generated database and Redis credentials from Secret Manager:

```bash
gcloud secrets versions access latest --secret="$(basename "$(terraform -chdir=0-infra/terraform output -raw database_password_secret_id)")"
```

## Teardown

Use `scripts/teardown.sh` to safely remove Terraform-managed Moodle resources:

```bash
# Preview destruction without deleting anything
./0-infra/terraform/scripts/teardown.sh --plan-only

# Cleanly delete the Moodle K8s namespace (releasing LBs/NEGs/PVCs) and destroy GCP infra
./0-infra/terraform/scripts/teardown.sh --delete-k8s-workloads
```

> **Shared VPC Guarantee:** When `network_mode = "shared_vpc"`, `scripts/teardown.sh` verifies that zero Host Project VPC or subnetwork resources exist in state before calling `terraform destroy`.
>
> **Production Deletion Protection:** If `deletion_protection = true` is set in your `.tfvars` (as in `standalone-production-ha.tfvars.example`), flip it to `false` and run `terraform -chdir=0-infra/terraform apply` before running `teardown.sh`.

## Usage Attribution

Every label-capable resource receives `goog-packaged-solution = "moodle-on-gcp"`, both through the module `labels` and the provider `default_labels`, so Google can measure adoption of this solution. The label carries no personal or customer data. Set `enable_solution_attribution = false` to opt out; the effective labels are exposed in the `resource_labels` output.

## Offline Validation & Testing

```bash
terraform -chdir=0-infra/terraform fmt -check -recursive
terraform -chdir=0-infra/terraform init -backend=false
terraform -chdir=0-infra/terraform validate
terraform -chdir=0-infra/terraform test
```
