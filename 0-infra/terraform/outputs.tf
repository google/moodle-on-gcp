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

output "network_mode" {
  description = "Active networking topology ('standalone' or 'shared_vpc')."
  value       = var.network_mode
}

output "resource_labels" {
  description = "Labels applied to every label-capable resource, including goog-packaged-solution unless enable_solution_attribution = false."
  value       = local.common_labels
}

output "network_id" {
  description = "Resolved VPC network ID (standalone or Shared VPC host network)."
  value       = module.network.network_id
}

output "gke_subnet_id" {
  description = "Resolved subnetwork ID hosting the GKE cluster."
  value       = module.network.gke_subnet_id
}

output "gke_cluster_name" {
  description = "Provisioned GKE cluster name."
  value       = module.gke.cluster_name
}

output "gke_mode" {
  description = "Provisioned GKE mode ('autopilot' or 'standard')."
  value       = var.gke_config.mode
}

output "gke_get_credentials_command" {
  description = "Ready-to-run gcloud command to configure kubectl for the provisioned GKE cluster."
  value       = "gcloud container clusters get-credentials ${module.gke.cluster_name} --region ${var.region} --project ${var.project_id}"
}

output "gke_node_service_account" {
  description = "Dedicated least-privilege Service Account attached to GKE nodes."
  value       = module.gke.node_service_account_email
}

output "database_instance_name" {
  description = "Cloud SQL primary instance name (empty when database_config.enabled == false)."
  value       = module.database.instance_name
}

output "database_private_ip" {
  description = "Cloud SQL primary private IPv4 address."
  value       = module.database.private_ip_address
}

output "database_read_replica_private_ip" {
  description = "Cloud SQL read replica private IPv4 address (empty when read_replica_enabled == false)."
  value       = module.database.read_replica_private_ip
}

output "database_password_secret_id" {
  description = "Secret Manager secret ID storing the generated Moodle database password."
  value       = module.database.password_secret_id
}

output "redis_mode" {
  description = "Active Memorystore mode ('instance', 'cluster', 'valkey_cluster', or 'none')."
  value       = var.redis_config.mode
}

output "redis_host" {
  description = "Memorystore Redis instance IP, Redis Cluster discovery endpoint, or Valkey Cluster discovery endpoint."
  value       = module.redis.endpoint_host
}

output "redis_port" {
  description = "Memorystore Redis or Valkey port."
  value       = module.redis.endpoint_port
}

output "redis_auth_secret_id" {
  description = "Secret Manager secret ID storing the Memorystore Redis AUTH string (when enabled)."
  value       = module.redis.auth_secret_id
}

output "storage_type" {
  description = "Provisioned Moodle storage backend ('filestore', 'regional-pd', or 'none')."
  value       = var.storage_config.type
}

output "filestore_ip_address" {
  description = "Cloud Filestore NFS IPv4 address (empty unless storage_config.type == 'filestore')."
  value       = module.storage.filestore_ip_address
}

output "regional_pd_name" {
  description = "Regional Replicated Persistent Disk name (empty unless storage_config.type == 'regional-pd')."
  value       = module.storage.regional_pd_name
}

output "regional_pd_volume_handle" {
  description = "CSI volumeHandle for k8s/components/storage-regional-pd."
  value       = module.storage.regional_pd_volume_handle
}

output "artifact_registry_repository" {
  description = "Artifact Registry Docker repository path for Moodle images."
  value       = module.platform.artifact_registry_repository
}

output "global_static_ip_name" {
  description = "Global static IP resource name for the GKE Ingress."
  value       = module.platform.global_static_ip_name
}

output "global_static_ip_address" {
  description = "Global static IPv4 address reserved for the Moodle Load Balancer."
  value       = module.platform.global_static_ip_address
}

output "jumpbox_name" {
  description = "Optional private Jumpbox VM name (empty when create_jumpbox == false)."
  value       = module.platform.jumpbox_name
}

output "k8s_overlay_env_snippet" {
  description = "Environment variables compatible with k8s/create-overlay.sh to generate a local Kustomize overlay."
  value = trimspace(<<-EOT
    export PROJECT_ID="${var.project_id}"
    export REGION="${var.region}"
    export ZONE="${local.primary_zone}"
    export REPLICA_ZONE="${local.replica_zone}"
    export STORAGE_TYPE="${var.storage_config.type}"
    export FILESTORE_IP_ADDRESS="${module.storage.filestore_ip_address}"
    export FILESTORE_SHARE_NAME="${var.storage_config.filestore_share_name}"
    export PD_DISK_NAME="${module.storage.regional_pd_name}"
    export PD_DISK_TYPE="${var.storage_config.pd_disk_type}"
    export PD_DISK_SIZE="${var.storage_config.pd_disk_size_gb}Gi"
  EOT
  )
}
