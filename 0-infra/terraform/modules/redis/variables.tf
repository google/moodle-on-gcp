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

variable "project_id" {
  type     = string
  nullable = false
}

variable "region" {
  type     = string
  nullable = false
}

variable "prefix" {
  type     = string
  nullable = false
}

variable "labels" {
  type     = map(string)
  nullable = false
}

variable "network_mode" {
  type     = string
  nullable = false
}

variable "network_id" {
  type     = string
  nullable = false
}

variable "psa_connection_id" {
  type     = string
  nullable = false
}

variable "redis_cluster_psc_subnet_id" {
  type     = string
  nullable = false
}

variable "redis_config" {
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
  nullable = false
}
