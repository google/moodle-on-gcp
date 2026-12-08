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

output "cluster_name" {
  value = local.is_autopilot ? google_container_cluster.autopilot[0].name : google_container_cluster.standard[0].name
}

output "cluster_endpoint" {
  value     = local.is_autopilot ? google_container_cluster.autopilot[0].endpoint : google_container_cluster.standard[0].endpoint
  sensitive = true
}

output "node_service_account_email" {
  value = google_service_account.gke_nodes.email
}
