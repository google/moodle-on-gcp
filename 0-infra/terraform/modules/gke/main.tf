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
  is_autopilot = var.gke_config.mode == "autopilot"
  is_standard  = var.gke_config.mode == "standard"
  cluster_name = coalesce(var.gke_config.cluster_name, "${var.prefix}-gke")

  node_sa_roles = toset([
    "roles/artifactregistry.reader",
    "roles/logging.logWriter",
    "roles/monitoring.metricWriter",
    "roles/monitoring.viewer",
    "roles/stackdriver.resourceMetadata.writer",
  ])
}

resource "google_service_account" "gke_nodes" {
  project      = var.project_id
  account_id   = "${var.prefix}-gke-nodes"
  display_name = "Moodle GKE Node Service Account"
}

resource "google_project_iam_member" "gke_nodes" {
  for_each = local.node_sa_roles

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.gke_nodes.email}"
}

resource "google_container_cluster" "autopilot" {
  count               = local.is_autopilot ? 1 : 0
  project             = var.project_id
  name                = local.cluster_name
  location            = var.region
  enable_autopilot    = true
  network             = var.network_id
  subnetwork          = var.subnetwork_id
  deletion_protection = var.gke_config.deletion_protection
  resource_labels     = var.labels

  release_channel {
    channel = var.gke_config.release_channel
  }

  ip_allocation_policy {
    cluster_secondary_range_name  = var.gke_pods_range_name
    services_secondary_range_name = var.gke_services_range_name
  }

  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = var.gke_config.enable_private_endpoint
    master_ipv4_cidr_block  = var.gke_config.master_ipv4_cidr_block

    master_global_access_config {
      enabled = var.gke_config.enable_global_access
    }
  }

  cluster_autoscaling {
    auto_provisioning_defaults {
      service_account = google_service_account.gke_nodes.email
    }
  }

  dynamic "master_authorized_networks_config" {
    for_each = length(var.gke_config.master_authorized_networks) > 0 ? [1] : []
    content {
      dynamic "cidr_blocks" {
        for_each = var.gke_config.master_authorized_networks
        content {
          cidr_block   = cidr_blocks.value.cidr_block
          display_name = cidr_blocks.value.display_name
        }
      }
    }
  }

  depends_on = [google_project_iam_member.gke_nodes]
}

resource "google_container_cluster" "standard" {
  count                       = local.is_standard ? 1 : 0
  project                     = var.project_id
  name                        = local.cluster_name
  location                    = var.region
  network                     = var.network_id
  subnetwork                  = var.subnetwork_id
  remove_default_node_pool    = true
  initial_node_count          = 1
  datapath_provider           = "ADVANCED_DATAPATH"
  enable_intranode_visibility = true
  deletion_protection         = var.gke_config.deletion_protection
  resource_labels             = var.labels

  # Ensure the temporary default pool complies with constraints/compute.requireShieldedVm
  # and least-privilege node SA org policies before remove_default_node_pool deletes it.
  node_config {
    service_account = google_service_account.gke_nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    workload_metadata_config {
      mode = "GKE_METADATA"
    }
  }

  lifecycle {
    ignore_changes = [node_config]
  }

  release_channel {
    channel = var.gke_config.release_channel
  }

  ip_allocation_policy {
    cluster_secondary_range_name  = var.gke_pods_range_name
    services_secondary_range_name = var.gke_services_range_name
  }

  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = var.gke_config.enable_private_endpoint
    master_ipv4_cidr_block  = var.gke_config.master_ipv4_cidr_block

    master_global_access_config {
      enabled = var.gke_config.enable_global_access
    }
  }

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  addons_config {
    http_load_balancing {
      disabled = false
    }
    horizontal_pod_autoscaling {
      disabled = false
    }
    gcp_filestore_csi_driver_config {
      enabled = true
    }
    gce_persistent_disk_csi_driver_config {
      enabled = true
    }
  }

  logging_config {
    enable_components = ["SYSTEM_COMPONENTS", "WORKLOADS"]
  }

  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS"]
  }

  dynamic "master_authorized_networks_config" {
    for_each = length(var.gke_config.master_authorized_networks) > 0 ? [1] : []
    content {
      dynamic "cidr_blocks" {
        for_each = var.gke_config.master_authorized_networks
        content {
          cidr_block   = cidr_blocks.value.cidr_block
          display_name = cidr_blocks.value.display_name
        }
      }
    }
  }

  depends_on = [google_project_iam_member.gke_nodes]
}

resource "google_container_node_pool" "standard_primary" {
  count    = local.is_standard ? 1 : 0
  project  = var.project_id
  name     = "${var.prefix}-primary-pool"
  location = var.region
  cluster  = google_container_cluster.standard[0].name

  initial_node_count = var.gke_config.standard_node_pool.min_nodes

  autoscaling {
    min_node_count = var.gke_config.standard_node_pool.min_nodes
    max_node_count = var.gke_config.standard_node_pool.max_nodes
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  node_config {
    machine_type    = var.gke_config.standard_node_pool.machine_type
    disk_size_gb    = var.gke_config.standard_node_pool.disk_size_gb
    disk_type       = var.gke_config.standard_node_pool.disk_type
    service_account = google_service_account.gke_nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    labels          = var.labels
    resource_labels = var.labels

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    workload_metadata_config {
      mode = "GKE_METADATA"
    }
  }
}
