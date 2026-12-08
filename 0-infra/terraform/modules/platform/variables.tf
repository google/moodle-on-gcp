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

variable "subnetwork_id" {
  type     = string
  nullable = false
}

variable "platform_config" {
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
  nullable = false
}
