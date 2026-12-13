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
  is_instance         = var.redis_config.mode == "instance"
  is_cluster          = var.redis_config.mode == "cluster"
  is_valkey_cluster   = var.redis_config.mode == "valkey_cluster"
  instance_name       = coalesce(var.redis_config.instance_name, "${var.prefix}-redis")
  cluster_name        = coalesce(var.redis_config.cluster_name, "${var.prefix}-redis-cluster")
  valkey_cluster_name = coalesce(var.redis_config.cluster_name, "${var.prefix}-valkey-cluster")
}

resource "google_redis_instance" "this" {
  count                   = local.is_instance ? 1 : 0
  project                 = var.project_id
  name                    = local.instance_name
  region                  = var.region
  tier                    = var.redis_config.tier
  memory_size_gb          = var.redis_config.memory_size_gb
  redis_version           = var.redis_config.redis_version
  authorized_network      = var.network_id
  connect_mode            = var.redis_config.connect_mode
  auth_enabled            = var.redis_config.auth_enabled
  transit_encryption_mode = var.redis_config.transit_encryption_mode
  labels                  = var.labels

  redis_configs = {
    "maxmemory-policy" = "allkeys-lru"
  }

  maintenance_policy {
    weekly_maintenance_window {
      day = "SUNDAY"
      start_time {
        hours   = 8
        minutes = 0
        seconds = 0
        nanos   = 0
      }
    }
  }
}

resource "google_secret_manager_secret" "redis_auth" {
  count     = local.is_instance && var.redis_config.auth_enabled ? 1 : 0
  project   = var.project_id
  secret_id = "${var.prefix}-redis-auth"
  labels    = var.labels

  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "redis_auth" {
  count       = local.is_instance && var.redis_config.auth_enabled ? 1 : 0
  secret      = google_secret_manager_secret.redis_auth[0].id
  secret_data = google_redis_instance.this[0].auth_string
}

# In standalone VPC mode, create the Service Connection Policy needed for Memorystore Redis Cluster PSC.
# In Shared VPC mode, NetOps pre-provisions this policy on the Host Project VPC.
resource "google_network_connectivity_service_connection_policy" "redis_cluster" {
  count         = local.is_cluster && var.network_mode == "standalone" ? 1 : 0
  project       = var.project_id
  name          = "${var.prefix}-redis-cluster-scp"
  location      = var.region
  service_class = "gcp-memorystore-redis"
  network       = var.network_id
  description   = "PSC Service Connection Policy for Moodle Memorystore for Redis Cluster."

  psc_config {
    subnetworks = [var.redis_cluster_psc_subnet_id]
  }
}

resource "google_redis_cluster" "this" {
  count                       = local.is_cluster ? 1 : 0
  project                     = var.project_id
  name                        = local.cluster_name
  region                      = var.region
  shard_count                 = var.redis_config.cluster_shard_count
  replica_count               = var.redis_config.cluster_replica_count
  node_type                   = var.redis_config.cluster_node_type
  transit_encryption_mode     = var.redis_config.cluster_transit_encryption_mode
  authorization_mode          = var.redis_config.cluster_authorization_mode
  deletion_protection_enabled = var.redis_config.deletion_protection
  labels                      = var.labels

  psc_configs {
    network = var.network_id
  }

  depends_on = [google_network_connectivity_service_connection_policy.redis_cluster]
}

# In standalone VPC mode, create the Service Connection Policy needed for Memorystore for Valkey Cluster PSC.
# In Shared VPC mode, NetOps pre-provisions this policy (service_class = "gcp-memorystore") on the Host Project VPC.
resource "google_network_connectivity_service_connection_policy" "valkey_cluster" {
  count         = local.is_valkey_cluster && var.network_mode == "standalone" ? 1 : 0
  project       = var.project_id
  name          = "${var.prefix}-valkey-cluster-scp"
  location      = var.region
  service_class = "gcp-memorystore"
  network       = var.network_id
  description   = "PSC Service Connection Policy for Moodle Memorystore for Valkey Cluster."

  psc_config {
    subnetworks = [var.redis_cluster_psc_subnet_id]
  }
}

resource "google_memorystore_instance" "valkey_cluster" {
  count                       = local.is_valkey_cluster ? 1 : 0
  project                     = var.project_id
  instance_id                 = local.valkey_cluster_name
  location                    = var.region
  mode                        = "CLUSTER"
  engine_version              = var.redis_config.valkey_engine_version
  shard_count                 = var.redis_config.cluster_shard_count
  replica_count               = var.redis_config.cluster_replica_count
  node_type                   = var.redis_config.valkey_node_type
  authorization_mode          = var.redis_config.valkey_authorization_mode
  transit_encryption_mode     = var.redis_config.valkey_transit_encryption_mode
  deletion_protection_enabled = var.redis_config.deletion_protection
  labels                      = var.labels

  desired_auto_created_endpoints {
    network    = var.network_id
    project_id = var.project_id
  }

  depends_on = [google_network_connectivity_service_connection_policy.valkey_cluster]
}
