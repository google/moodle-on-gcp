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

variable "network_id" {
  type     = string
  nullable = false
}

variable "subnetwork_id" {
  type     = string
  nullable = false
}

variable "gke_pods_range_name" {
  type     = string
  nullable = false
}

variable "gke_services_range_name" {
  type     = string
  nullable = false
}

variable "gke_config" {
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
  nullable = false
}
