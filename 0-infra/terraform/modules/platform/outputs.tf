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

output "artifact_registry_repository" {
  value = var.platform_config.create_artifact_registry ? "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.moodle[0].repository_id}" : ""
}

output "global_static_ip_name" {
  value = var.platform_config.create_global_static_ip ? google_compute_global_address.moodle_ingress[0].name : ""
}

output "global_static_ip_address" {
  value = var.platform_config.create_global_static_ip ? google_compute_global_address.moodle_ingress[0].address : ""
}

output "jumpbox_name" {
  value = var.platform_config.create_jumpbox ? google_compute_instance.jumpbox[0].name : ""
}
