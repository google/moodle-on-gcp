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
  jumpbox_name = coalesce(var.platform_config.jumpbox_name, "vm-jumpbox-${var.prefix}")
}

resource "google_artifact_registry_repository" "moodle" {
  count         = var.platform_config.create_artifact_registry ? 1 : 0
  project       = var.project_id
  location      = var.region
  repository_id = var.platform_config.artifact_registry_name
  description   = "Docker container images for Moodle on GCP."
  format        = "DOCKER"
  labels        = var.labels
}

resource "google_artifact_registry_repository_iam_member" "cloudbuild_writer" {
  count      = var.platform_config.create_artifact_registry && var.platform_config.grant_cloudbuild_writer ? 1 : 0
  project    = var.project_id
  location   = var.region
  repository = google_artifact_registry_repository.moodle[0].name
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${var.project_number}@cloudbuild.gserviceaccount.com"
}

resource "google_compute_global_address" "moodle_ingress" {
  count       = var.platform_config.create_global_static_ip ? 1 : 0
  project     = var.project_id
  name        = var.platform_config.global_static_ip_name
  description = "Global static IPv4 address for the Moodle GKE Ingress Load Balancer."
}

resource "google_service_account" "jumpbox" {
  count        = var.platform_config.create_jumpbox ? 1 : 0
  project      = var.project_id
  account_id   = "${var.prefix}-jumpbox"
  display_name = "Moodle Private IAP Jumpbox Service Account"
}

resource "google_project_iam_member" "jumpbox_gke_viewer" {
  count   = var.platform_config.create_jumpbox ? 1 : 0
  project = var.project_id
  role    = "roles/container.developer"
  member  = "serviceAccount:${google_service_account.jumpbox[0].email}"
}

resource "google_compute_instance" "jumpbox" {
  count        = var.platform_config.create_jumpbox ? 1 : 0
  project      = var.project_id
  name         = local.jumpbox_name
  zone         = var.zone
  machine_type = var.platform_config.jumpbox_machine_type
  tags         = ["${var.prefix}-jumpbox"]
  labels       = var.labels

  boot_disk {
    auto_delete = true
    initialize_params {
      image = var.platform_config.jumpbox_image
      size  = 20
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = var.subnetwork_id
  }

  metadata = {
    enable-oslogin = "TRUE"
  }

  service_account {
    email  = google_service_account.jumpbox[0].email
    scopes = ["https://www.googleapis.com/auth/cloud-platform"]
  }

  shielded_instance_config {
    enable_secure_boot          = false
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }
}
