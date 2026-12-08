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

output "network_id" {
  value = local.is_standalone ? google_compute_network.vpc[0].id : data.google_compute_network.shared[0].id
}

output "network_self_link" {
  value = local.is_standalone ? google_compute_network.vpc[0].self_link : data.google_compute_network.shared[0].self_link
}

output "gke_subnet_id" {
  value = local.is_standalone ? google_compute_subnetwork.gke[0].id : data.google_compute_subnetwork.shared_gke[0].id
}

output "gke_pods_range_name" {
  value = local.gke_pods_range_name
}

output "gke_services_range_name" {
  value = local.gke_services_range_name
}

output "psa_connection_id" {
  value = local.is_standalone && length(local.psa_ranges) > 0 ? google_service_networking_connection.psa[0].id : ""
}

output "filestore_reserved_ip_range" {
  value = local.is_standalone && var.needs_filestore_psa ? google_compute_global_address.psa_filestore[0].name : var.shared_vpc_config.filestore_reserved_ip_range
}

output "redis_cluster_psc_subnet_id" {
  value = local.is_standalone && var.needs_redis_cluster ? google_compute_subnetwork.redis_cluster_psc[0].id : ""
}
