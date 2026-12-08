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

variable "database_config" {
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
  nullable = false
}
