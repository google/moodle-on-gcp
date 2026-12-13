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

# ==============================================================================
# Core Project & Naming Variables (CFF Conventions)
# ==============================================================================

variable "project_id" {
  description = "Target GCP Service/Workload Project ID where Moodle infrastructure is deployed."
  type        = string
  nullable    = false

  validation {
    condition     = length(trimspace(var.project_id)) > 0 && !startswith(var.project_id, "<")
    error_message = "project_id must be a real GCP Project ID (replace placeholder values)."
  }
}

variable "region" {
  description = "Primary GCP region for regional resources (GKE, Cloud NAT, Memorystore, Artifact Registry, Regional PD)."
  type        = string
  default     = "us-central1"
  nullable    = false

  validation {
    condition     = length(trimspace(var.region)) > 0 && !startswith(var.region, "<")
    error_message = "region must be a valid GCP region (for example, us-central1 or southamerica-east1)."
  }
}

variable "zone" {
  description = "Primary GCP zone in var.region (defaults to '<region>-a' when null)."
  type        = string
  default     = null
}

variable "replica_zone" {
  description = "Secondary GCP zone in var.region for Regional Replicated Persistent Disks (defaults to '<region>-b' when null)."
  type        = string
  default     = null
}

variable "prefix" {
  description = "Short lowercase prefix applied to generated resource names."
  type        = string
  default     = "moodle"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.prefix))
    error_message = "prefix must start with a lowercase letter and contain 2-21 lowercase letters, digits, or hyphens."
  }
}

variable "labels" {
  description = "Common GCP resource labels merged onto all label-supporting Moodle resources."
  type        = map(string)
  default = {
    workload   = "moodle"
    managed-by = "terraform"
  }
  nullable = false
}

variable "enable_apis" {
  description = "Enable required GCP APIs in var.project_id with disable_on_destroy = false for safe teardown."
  type        = bool
  default     = true
  nullable    = false
}

variable "enable_solution_attribution" {
  description = "Add the label goog-packaged-solution = solution_attribution_slug to every label-capable resource so Google can measure adoption of this solution. The label carries no personal or customer data. Set to false to opt out."
  type        = bool
  default     = true
  nullable    = false
}

variable "solution_attribution_slug" {
  description = "Value of the goog-packaged-solution usage attribution label. Keep the default unless you maintain a fork of this solution."
  type        = string
  default     = "moodle-on-gcp"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9_-]{0,62}$", var.solution_attribution_slug))
    error_message = "solution_attribution_slug must be 1-63 characters of lowercase letters, digits, underscores, or hyphens (GCP label value rules)."
  }
}

# ==============================================================================
# Networking Mode: Standalone VPC vs. Pre-Provisioned Shared VPC
# ==============================================================================

variable "network_mode" {
  description = "Networking topology: 'standalone' provisions a dedicated VPC, subnet, Cloud NAT, and PSA peering; 'shared_vpc' consumes a pre-provisioned Shared VPC from a Host Project."
  type        = string
  default     = "standalone"
  nullable    = false

  validation {
    condition     = contains(["standalone", "shared_vpc"], var.network_mode)
    error_message = "network_mode must be either 'standalone' or 'shared_vpc'."
  }
}

variable "standalone_network_config" {
  description = "Network configuration used when network_mode == 'standalone'."
  type = object({
    vpc_name                 = optional(string)
    subnet_name              = optional(string)
    mtu                      = optional(number, 1460)
    subnet_cidr              = optional(string, "10.10.0.0/24")
    gke_pods_range_name      = optional(string, "pod-range-gke-1")
    gke_pods_cidr            = optional(string, "10.168.0.0/14")
    gke_services_range_name  = optional(string, "svc-range-gke-1")
    gke_services_cidr        = optional(string, "10.172.0.0/19")
    enable_cloud_nat         = optional(bool, true)
    nat_router_asn           = optional(number, 64512)
    psa_mysql_address        = optional(string, "10.9.0.0")
    psa_mysql_prefix_len     = optional(number, 24)
    psa_filestore_address    = optional(string, "10.12.0.0")
    psa_filestore_prefix_len = optional(number, 24)
    redis_cluster_psc_cidr   = optional(string, "10.14.0.0/24")
    enable_iap_ssh_firewall  = optional(bool, true)
  })
  default  = {}
  nullable = false
}

variable "shared_vpc_config" {
  description = "Pre-provisioned Shared VPC coordinates used when network_mode == 'shared_vpc'. Host Project mutations are disabled by default (manage_shared_vpc_iam = false)."
  type = object({
    host_project_id             = optional(string, "")
    network_name                = optional(string, "")
    gke_subnet_name             = optional(string, "")
    gke_pods_range_name         = optional(string, "pod-range-gke-1")
    gke_services_range_name     = optional(string, "svc-range-gke-1")
    filestore_reserved_ip_range = optional(string)
    manage_shared_vpc_iam       = optional(bool, false)
  })
  default  = {}
  nullable = false

  validation {
    condition = (
      var.network_mode != "shared_vpc" || (
        length(trimspace(var.shared_vpc_config.host_project_id)) > 0 &&
        !startswith(var.shared_vpc_config.host_project_id, "<") &&
        length(trimspace(var.shared_vpc_config.network_name)) > 0 &&
        !startswith(var.shared_vpc_config.network_name, "<") &&
        length(trimspace(var.shared_vpc_config.gke_subnet_name)) > 0 &&
        !startswith(var.shared_vpc_config.gke_subnet_name, "<")
      )
    )
    error_message = "When network_mode == 'shared_vpc', shared_vpc_config.host_project_id, network_name, and gke_subnet_name must be populated with real values."
  }
}

# ==============================================================================
# GKE Cluster Configuration (Autopilot or Standard)
# ==============================================================================

variable "gke_config" {
  description = "GKE private cluster configuration (supports Autopilot and Standard modes)."
  type = object({
    cluster_name            = optional(string)
    mode                    = optional(string, "autopilot")
    release_channel         = optional(string, "STABLE")
    master_ipv4_cidr_block  = optional(string, "10.10.1.0/28")
    enable_private_endpoint = optional(bool, false)
    enable_global_access    = optional(bool, true)
    deletion_protection     = optional(bool, false)
    master_authorized_networks = optional(list(object({
      cidr_block   = string
      display_name = string
    })), [])
    standard_node_pool = optional(object({
      machine_type = optional(string, "e2-standard-2")
      min_nodes    = optional(number, 1)
      max_nodes    = optional(number, 3)
      disk_size_gb = optional(number, 50)
      disk_type    = optional(string, "pd-balanced")
    }), {})
  })
  default  = {}
  nullable = false

  validation {
    condition     = contains(["autopilot", "standard"], var.gke_config.mode)
    error_message = "gke_config.mode must be either 'autopilot' or 'standard'."
  }

  validation {
    condition     = contains(["RAPID", "REGULAR", "STABLE"], var.gke_config.release_channel)
    error_message = "gke_config.release_channel must be RAPID, REGULAR, or STABLE."
  }
}

# ==============================================================================
# Database Configuration (Cloud SQL MySQL 8.4 or PostgreSQL 16)
# ==============================================================================

variable "database_config" {
  description = "Cloud SQL private instance configuration (MySQL 8.4 default or PostgreSQL 16) with Secret Manager password storage."
  type = object({
    enabled                 = optional(bool, true)
    instance_name           = optional(string)
    engine                  = optional(string, "mysqli")
    mysql_version           = optional(string, "MYSQL_8_4")
    postgres_version        = optional(string, "POSTGRES_16")
    tier                    = optional(string, "db-custom-2-7680")
    edition                 = optional(string, "ENTERPRISE")
    availability_type       = optional(string, "ZONAL")
    disk_size_gb            = optional(number, 20)
    disk_type               = optional(string, "PD_SSD")
    disk_autoresize         = optional(bool, true)
    database_name           = optional(string, "moodle")
    db_user                 = optional(string, "moodle")
    mysql_charset           = optional(string, "utf8mb4")
    mysql_collation         = optional(string, "utf8mb4_unicode_ci")
    mysql_default_time_zone = optional(string, "-03:00")
    backup_start_time       = optional(string, "03:00")
    retained_backups        = optional(number, 7)
    transaction_log_days    = optional(number, 7)
    read_replica_enabled    = optional(bool, false)
    read_replica_tier       = optional(string)
    deletion_protection     = optional(bool, false)
  })
  default  = {}
  nullable = false

  validation {
    condition     = contains(["mysqli", "pgsql"], var.database_config.engine)
    error_message = "database_config.engine must be 'mysqli' (Cloud SQL MySQL) or 'pgsql' (Cloud SQL PostgreSQL)."
  }

  validation {
    condition     = contains(["ZONAL", "REGIONAL"], var.database_config.availability_type)
    error_message = "database_config.availability_type must be 'ZONAL' or 'REGIONAL'."
  }
}

# ==============================================================================
# Redis Configuration (Memorystore Instance, Redis Cluster, or None)
# ==============================================================================

variable "redis_config" {
  description = "Memorystore caching and session/lock store configuration (Redis instance, Redis Cluster, Valkey Cluster, or none)."
  type = object({
    mode                            = optional(string, "instance")
    instance_name                   = optional(string)
    tier                            = optional(string, "BASIC")
    memory_size_gb                  = optional(number, 1)
    redis_version                   = optional(string, "REDIS_7_2")
    connect_mode                    = optional(string, "PRIVATE_SERVICE_ACCESS")
    auth_enabled                    = optional(bool, true)
    transit_encryption_mode         = optional(string, "DISABLED")
    cluster_name                    = optional(string)
    cluster_shard_count             = optional(number, 3)
    cluster_replica_count           = optional(number, 1)
    cluster_node_type               = optional(string, "REDIS_STANDARD_SMALL")
    cluster_transit_encryption_mode = optional(string, "TRANSIT_ENCRYPTION_MODE_DISABLED")
    cluster_authorization_mode      = optional(string, "AUTH_MODE_DISABLED")
    valkey_engine_version           = optional(string, "VALKEY_8_0")
    valkey_node_type                = optional(string, "STANDARD_SMALL")
    valkey_authorization_mode       = optional(string, "AUTH_DISABLED")
    valkey_transit_encryption_mode  = optional(string, "TRANSIT_ENCRYPTION_DISABLED")
    deletion_protection             = optional(bool, false)
  })
  default  = {}
  nullable = false

  validation {
    condition     = contains(["instance", "cluster", "valkey_cluster", "none"], var.redis_config.mode)
    error_message = "redis_config.mode must be 'instance', 'cluster', 'valkey_cluster', or 'none'."
  }

  validation {
    condition     = contains(["BASIC", "STANDARD_HA"], var.redis_config.tier)
    error_message = "redis_config.tier must be 'BASIC' or 'STANDARD_HA'."
  }
}

# ==============================================================================
# Shared Storage Configuration (Filestore NFS, Regional PD, or None)
# ==============================================================================

variable "storage_config" {
  description = "Moodle persistent storage configuration: 'filestore' (RWX NFS), 'regional-pd' (replicated block disk), or 'none'."
  type = object({
    type                  = optional(string, "filestore")
    filestore_name        = optional(string)
    filestore_tier        = optional(string, "BASIC_SSD")
    filestore_share_name  = optional(string, "moodleshare")
    filestore_capacity_gb = optional(number, 2560)
    pd_disk_name          = optional(string)
    pd_disk_type          = optional(string, "pd-balanced")
    pd_disk_size_gb       = optional(number, 200)
    deletion_protection   = optional(bool, false)
  })
  default  = {}
  nullable = false

  validation {
    condition     = contains(["filestore", "regional-pd", "none"], var.storage_config.type)
    error_message = "storage_config.type must be 'filestore', 'regional-pd', or 'none'."
  }

  validation {
    condition     = contains(["BASIC_HDD", "BASIC_SSD", "ZONAL", "REGIONAL", "ENTERPRISE"], var.storage_config.filestore_tier)
    error_message = "storage_config.filestore_tier must be one of BASIC_HDD, BASIC_SSD, ZONAL, REGIONAL, ENTERPRISE."
  }
}

# ==============================================================================
# Supporting Platform Resources (Artifact Registry, Static IP, Optional Jumpbox)
# ==============================================================================

variable "platform_config" {
  description = "Supporting Moodle platform resources (Artifact Registry, Global Static IP, optional private IAP Jumpbox)."
  type = object({
    create_artifact_registry = optional(bool, true)
    artifact_registry_name   = optional(string, "moodle-images")
    grant_cloudbuild_writer  = optional(bool, true)
    create_global_static_ip  = optional(bool, true)
    global_static_ip_name    = optional(string, "moodle-ingress-ip")
    create_jumpbox           = optional(bool, false)
    jumpbox_name             = optional(string)
    jumpbox_machine_type     = optional(string, "e2-micro")
    jumpbox_image            = optional(string, "projects/debian-cloud/global/images/family/debian-12")
  })
  default  = {}
  nullable = false
}
