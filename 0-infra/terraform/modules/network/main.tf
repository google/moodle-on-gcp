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

locals {
  is_standalone = var.network_mode == "standalone"
  is_shared_vpc = var.network_mode == "shared_vpc"

  vpc_name    = coalesce(var.standalone_network_config.vpc_name, "${var.prefix}-vpc")
  subnet_name = coalesce(var.standalone_network_config.subnet_name, "${var.prefix}-subnet-${var.region}")

  gke_pods_range_name     = local.is_standalone ? var.standalone_network_config.gke_pods_range_name : var.shared_vpc_config.gke_pods_range_name
  gke_services_range_name = local.is_standalone ? var.standalone_network_config.gke_services_range_name : var.shared_vpc_config.gke_services_range_name

  psa_ranges = concat(
    local.is_standalone && var.needs_psa ? [google_compute_global_address.psa_mysql[0].name] : [],
    local.is_standalone && var.needs_filestore_psa ? [google_compute_global_address.psa_filestore[0].name] : [],
  )
}

# ==============================================================================
# Mode A: Standalone VPC (dedicated VPC, subnet, Cloud NAT, PSA, IAP firewall)
# ==============================================================================

resource "google_compute_network" "vpc" {
  count                   = local.is_standalone ? 1 : 0
  project                 = var.project_id
  name                    = local.vpc_name
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"
  mtu                     = var.standalone_network_config.mtu
}

resource "google_compute_subnetwork" "gke" {
  count                    = local.is_standalone ? 1 : 0
  project                  = var.project_id
  name                     = local.subnet_name
  region                   = var.region
  network                  = google_compute_network.vpc[0].id
  ip_cidr_range            = var.standalone_network_config.subnet_cidr
  private_ip_google_access = true
  stack_type               = "IPV4_ONLY"

  secondary_ip_range {
    range_name    = var.standalone_network_config.gke_pods_range_name
    ip_cidr_range = var.standalone_network_config.gke_pods_cidr
  }

  secondary_ip_range {
    range_name    = var.standalone_network_config.gke_services_range_name
    ip_cidr_range = var.standalone_network_config.gke_services_cidr
  }
}

resource "google_compute_subnetwork" "redis_cluster_psc" {
  count                    = local.is_standalone && var.needs_redis_cluster ? 1 : 0
  project                  = var.project_id
  name                     = "${var.prefix}-psc-redis-${var.region}"
  region                   = var.region
  network                  = google_compute_network.vpc[0].id
  ip_cidr_range            = var.standalone_network_config.redis_cluster_psc_cidr
  private_ip_google_access = true
}

resource "google_compute_router" "nat_router" {
  count   = local.is_standalone && var.standalone_network_config.enable_cloud_nat ? 1 : 0
  project = var.project_id
  name    = "${var.prefix}-nat-router"
  region  = var.region
  network = google_compute_network.vpc[0].id

  bgp {
    asn = var.standalone_network_config.nat_router_asn
  }
}

resource "google_compute_router_nat" "nat" {
  count                              = local.is_standalone && var.standalone_network_config.enable_cloud_nat ? 1 : 0
  project                            = var.project_id
  name                               = "${var.prefix}-nat"
  router                             = google_compute_router.nat_router[0].name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

resource "google_compute_global_address" "psa_mysql" {
  count         = local.is_standalone && var.needs_psa ? 1 : 0
  project       = var.project_id
  name          = "${var.prefix}-managed-range-mysql"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  address       = var.standalone_network_config.psa_mysql_address
  prefix_length = var.standalone_network_config.psa_mysql_prefix_len
  network       = google_compute_network.vpc[0].id
  description   = "Private Service Access range for Moodle managed Cloud SQL and Memorystore services."
}

resource "google_compute_global_address" "psa_filestore" {
  count         = local.is_standalone && var.needs_filestore_psa ? 1 : 0
  project       = var.project_id
  name          = "${var.prefix}-managed-range-filestore"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  address       = var.standalone_network_config.psa_filestore_address
  prefix_length = var.standalone_network_config.psa_filestore_prefix_len
  network       = google_compute_network.vpc[0].id
  description   = "Private Service Access range for Moodle Cloud Filestore."
}

resource "google_service_networking_connection" "psa" {
  count                   = local.is_standalone && length(local.psa_ranges) > 0 ? 1 : 0
  network                 = google_compute_network.vpc[0].id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = local.psa_ranges
  # ABANDON prevents terraform destroy from blocking on GCP PSA peering release cooldowns.
  deletion_policy = "ABANDON"
}

resource "google_compute_firewall" "allow_iap_ssh" {
  count         = local.is_standalone && var.standalone_network_config.enable_iap_ssh_firewall ? 1 : 0
  project       = var.project_id
  name          = "${var.prefix}-allow-iap-ssh"
  network       = google_compute_network.vpc[0].id
  direction     = "INGRESS"
  source_ranges = ["35.235.240.0/20"]
  target_tags   = ["${var.prefix}-jumpbox"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

# ==============================================================================
# Mode B: Pre-Provisioned Shared VPC (zero Host Project mutations by default)
# ==============================================================================

data "google_compute_network" "shared" {
  count   = local.is_shared_vpc ? 1 : 0
  project = var.shared_vpc_config.host_project_id
  name    = var.shared_vpc_config.network_name
}

data "google_compute_subnetwork" "shared_gke" {
  count   = local.is_shared_vpc ? 1 : 0
  project = var.shared_vpc_config.host_project_id
  region  = var.region
  name    = var.shared_vpc_config.gke_subnet_name

  lifecycle {
    postcondition {
      condition     = contains([for r in self.secondary_ip_range : r.range_name], var.shared_vpc_config.gke_pods_range_name)
      error_message = "Shared VPC GKE subnetwork does not contain the configured shared_vpc_config.gke_pods_range_name."
    }
    postcondition {
      condition     = contains([for r in self.secondary_ip_range : r.range_name], var.shared_vpc_config.gke_services_range_name)
      error_message = "Shared VPC GKE subnetwork does not contain the configured shared_vpc_config.gke_services_range_name."
    }
  }
}

# Optional Host Project IAM bindings (opt-in only; preserves NetOps/AppOps separation by default)
resource "google_compute_subnetwork_iam_member" "shared_gke_agent_network_user" {
  count      = local.is_shared_vpc && var.shared_vpc_config.manage_shared_vpc_iam ? 1 : 0
  project    = var.shared_vpc_config.host_project_id
  region     = var.region
  subnetwork = data.google_compute_subnetwork.shared_gke[0].name
  role       = "roles/compute.networkUser"
  member     = "serviceAccount:service-${var.project_number}@container-engine-robot.iam.gserviceaccount.com"
}

resource "google_compute_subnetwork_iam_member" "shared_cloudservices_network_user" {
  count      = local.is_shared_vpc && var.shared_vpc_config.manage_shared_vpc_iam ? 1 : 0
  project    = var.shared_vpc_config.host_project_id
  region     = var.region
  subnetwork = data.google_compute_subnetwork.shared_gke[0].name
  role       = "roles/compute.networkUser"
  member     = "serviceAccount:${var.project_number}@cloudservices.gserviceaccount.com"
}

resource "google_project_iam_member" "shared_gke_host_service_agent_user" {
  count   = local.is_shared_vpc && var.shared_vpc_config.manage_shared_vpc_iam ? 1 : 0
  project = var.shared_vpc_config.host_project_id
  role    = "roles/container.hostServiceAgentUser"
  member  = "serviceAccount:service-${var.project_number}@container-engine-robot.iam.gserviceaccount.com"
}
