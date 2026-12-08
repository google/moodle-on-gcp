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

variable "zone" {
  type     = string
  nullable = false
}

variable "replica_zone" {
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

variable "psa_connection_id" {
  type     = string
  nullable = false
}

variable "filestore_reserved_ip_range" {
  type    = string
  default = null
}

variable "storage_config" {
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
  nullable = false
}
