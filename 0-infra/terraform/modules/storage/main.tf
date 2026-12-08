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
  is_filestore   = var.storage_config.type == "filestore"
  is_regional_pd = var.storage_config.type == "regional-pd"

  filestore_name        = coalesce(var.storage_config.filestore_name, "${var.prefix}-filestore")
  filestore_is_regional = contains(["REGIONAL", "ENTERPRISE"], var.storage_config.filestore_tier)
  filestore_location    = local.filestore_is_regional ? var.region : var.zone

  pd_disk_name = coalesce(var.storage_config.pd_disk_name, "${var.prefix}-regional-pd")
}

resource "google_filestore_instance" "this" {
  count                       = local.is_filestore ? 1 : 0
  project                     = var.project_id
  name                        = local.filestore_name
  location                    = local.filestore_location
  tier                        = var.storage_config.filestore_tier
  description                 = "NFS shared storage for Moodle application and moodledata."
  labels                      = var.labels
  deletion_protection_enabled = var.storage_config.deletion_protection
  deletion_protection_reason  = var.storage_config.deletion_protection ? "Protected by Terraform storage_config.deletion_protection" : null

  file_shares {
    name        = var.storage_config.filestore_share_name
    capacity_gb = var.storage_config.filestore_capacity_gb
  }

  networks {
    network           = var.network_id
    modes             = ["MODE_IPV4"]
    connect_mode      = "PRIVATE_SERVICE_ACCESS"
    reserved_ip_range = var.filestore_reserved_ip_range
  }
}

resource "google_compute_region_disk" "this" {
  count       = local.is_regional_pd ? 1 : 0
  project     = var.project_id
  name        = local.pd_disk_name
  region      = var.region
  type        = var.storage_config.pd_disk_type
  size        = var.storage_config.pd_disk_size_gb
  description = "Regional Replicated Persistent Disk for Moodle storage."
  labels      = var.labels

  replica_zones = [
    "projects/${var.project_id}/zones/${var.zone}",
    "projects/${var.project_id}/zones/${var.replica_zone}",
  ]
}
