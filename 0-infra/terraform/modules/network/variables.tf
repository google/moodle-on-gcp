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

variable "project_number" {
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

variable "network_mode" {
  type     = string
  nullable = false
}

variable "standalone_network_config" {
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
  nullable = false
}

variable "shared_vpc_config" {
  type = object({
    host_project_id             = optional(string, "")
    network_name                = optional(string, "")
    gke_subnet_name             = optional(string, "")
    gke_pods_range_name         = optional(string, "pod-range-gke-1")
    gke_services_range_name     = optional(string, "svc-range-gke-1")
    filestore_reserved_ip_range = optional(string)
    manage_shared_vpc_iam       = optional(bool, false)
  })
  nullable = false
}

variable "needs_psa" {
  type     = bool
  nullable = false
}

variable "needs_filestore_psa" {
  type     = bool
  nullable = false
}

variable "needs_redis_cluster" {
  type     = bool
  nullable = false
}
