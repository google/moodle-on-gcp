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

mock_provider "google" {}
mock_provider "google-beta" {}
mock_provider "random" {}

# ==============================================================================
# Root Integration Plan Tests (Standalone, HA/PGSQL/Redis Cluster/Regional PD, Shared VPC)
# ==============================================================================

run "standalone_autopilot_mysql_filestore_default" {
  command = plan

  override_data {
    target = data.google_project.current
    values = {
      number = "123456789012"
    }
  }

  variables {
    project_id   = "moodle-test-project"
    region       = "us-central1"
    prefix       = "moodle"
    network_mode = "standalone"
  }

  assert {
    condition     = output.network_mode == "standalone"
    error_message = "Expected network_mode output to equal 'standalone'."
  }

  assert {
    condition     = output.gke_mode == "autopilot" && output.gke_cluster_name == "moodle-gke"
    error_message = "Expected default GKE Autopilot cluster named 'moodle-gke'."
  }

  assert {
    condition     = output.database_instance_name == "moodle-sql"
    error_message = "Expected default Cloud SQL instance named 'moodle-sql'."
  }

  assert {
    condition     = output.redis_mode == "instance"
    error_message = "Expected default Redis mode to be 'instance'."
  }

  assert {
    condition     = output.storage_type == "filestore" && output.regional_pd_name == ""
    error_message = "Expected default storage_type to be 'filestore' with no Regional PD."
  }

  assert {
    condition     = output.jumpbox_name == ""
    error_message = "Expected jumpbox to be disabled by default."
  }
}

run "standalone_standard_pgsql_redis_cluster_regional_pd" {
  command = plan

  override_data {
    target = data.google_project.current
    values = {
      number = "123456789012"
    }
  }

  variables {
    project_id   = "moodle-test-project"
    region       = "southamerica-east1"
    prefix       = "moodle-ha"
    network_mode = "standalone"

    gke_config = {
      mode                = "standard"
      deletion_protection = false
    }

    database_config = {
      enabled              = true
      engine               = "pgsql"
      postgres_version     = "POSTGRES_16"
      availability_type    = "REGIONAL"
      read_replica_enabled = true
    }

    redis_config = {
      mode                  = "cluster"
      cluster_shard_count   = 3
      cluster_replica_count = 1
    }

    storage_config = {
      type            = "regional-pd"
      pd_disk_type    = "pd-balanced"
      pd_disk_size_gb = 200
    }

    platform_config = {
      create_jumpbox = true
    }
  }

  assert {
    condition     = output.gke_mode == "standard" && output.gke_cluster_name == "moodle-ha-gke"
    error_message = "Expected Standard GKE cluster named 'moodle-ha-gke'."
  }

  assert {
    condition     = output.redis_mode == "cluster"
    error_message = "Expected Memorystore Redis Cluster mode."
  }

  assert {
    condition     = output.storage_type == "regional-pd" && output.regional_pd_name == "moodle-ha-regional-pd" && output.filestore_ip_address == ""
    error_message = "Expected Regional PD storage named 'moodle-ha-regional-pd' with no Filestore."
  }

  assert {
    condition     = output.jumpbox_name == "vm-jumpbox-moodle-ha"
    error_message = "Expected private IAP jumpbox VM to be planned when create_jumpbox = true."
  }
}

run "shared_vpc_root_plan" {
  command = plan

  override_data {
    target = data.google_project.current
    values = {
      number = "123456789012"
    }
  }

  override_data {
    target = module.network.data.google_compute_network.shared[0]
    values = {
      id        = "projects/netops-host-project/global/networks/shared-vpc"
      self_link = "https://www.googleapis.com/compute/v1/projects/netops-host-project/global/networks/shared-vpc"
    }
  }

  override_data {
    target = module.network.data.google_compute_subnetwork.shared_gke[0]
    values = {
      id   = "projects/netops-host-project/regions/southamerica-east1/subnetworks/gke-moodle-subnet"
      name = "gke-moodle-subnet"
      secondary_ip_range = [
        {
          range_name    = "pod-range-gke-1"
          ip_cidr_range = "10.168.0.0/14"
        },
        {
          range_name    = "svc-range-gke-1"
          ip_cidr_range = "10.172.0.0/19"
        },
      ]
    }
  }

  variables {
    project_id   = "moodle-service-project"
    region       = "southamerica-east1"
    enable_apis  = false
    network_mode = "shared_vpc"

    shared_vpc_config = {
      host_project_id         = "netops-host-project"
      network_name            = "shared-vpc"
      gke_subnet_name         = "gke-moodle-subnet"
      gke_pods_range_name     = "pod-range-gke-1"
      gke_services_range_name = "svc-range-gke-1"
      manage_shared_vpc_iam   = false
    }

    storage_config = {
      type = "regional-pd"
    }
  }

  assert {
    condition     = output.network_mode == "shared_vpc"
    error_message = "Expected network_mode output to equal 'shared_vpc'."
  }

  assert {
    condition     = output.network_id == "projects/netops-host-project/global/networks/shared-vpc"
    error_message = "Expected Shared VPC Host network_id to be resolved without creating a local VPC."
  }

  assert {
    condition     = output.gke_subnet_id == "projects/netops-host-project/regions/southamerica-east1/subnetworks/gke-moodle-subnet"
    error_message = "Expected Shared VPC Host subnetwork ID to be resolved."
  }
}

# ==============================================================================
# Direct Module Unit Tests (Network Standalone vs Shared VPC Isolation & Postconditions)
# ==============================================================================

run "network_module_standalone_teardown_abandon_psa" {
  command = plan

  module {
    source = "./modules/network"
  }

  variables {
    project_id                = "moodle-test-project"
    project_number            = "123456789012"
    region                    = "us-central1"
    prefix                    = "moodle"
    network_mode              = "standalone"
    standalone_network_config = {}
    shared_vpc_config         = {}
    needs_psa                 = true
    needs_filestore_psa       = true
    needs_redis_cluster       = true
  }

  assert {
    condition     = length(google_compute_network.vpc) == 1 && length(google_compute_subnetwork.gke) == 1
    error_message = "Standalone network module must create dedicated VPC and GKE subnetwork."
  }

  assert {
    condition     = length(google_compute_subnetwork.redis_cluster_psc) == 1
    error_message = "Standalone network module must create Redis Cluster PSC subnet when needs_redis_cluster = true."
  }

  assert {
    condition     = google_service_networking_connection.psa[0].deletion_policy == "ABANDON"
    error_message = "PSA peering must use deletion_policy = ABANDON for clean teardown."
  }
}

run "network_module_shared_vpc_zero_host_mutations" {
  command = plan

  module {
    source = "./modules/network"
  }

  override_data {
    target = data.google_compute_network.shared[0]
    values = {
      id        = "projects/netops-host-project/global/networks/shared-vpc"
      self_link = "https://www.googleapis.com/compute/v1/projects/netops-host-project/global/networks/shared-vpc"
    }
  }

  override_data {
    target = data.google_compute_subnetwork.shared_gke[0]
    values = {
      id   = "projects/netops-host-project/regions/southamerica-east1/subnetworks/gke-moodle-subnet"
      name = "gke-moodle-subnet"
      secondary_ip_range = [
        {
          range_name    = "pod-range-gke-1"
          ip_cidr_range = "10.168.0.0/14"
        },
        {
          range_name    = "svc-range-gke-1"
          ip_cidr_range = "10.172.0.0/19"
        },
      ]
    }
  }

  variables {
    project_id                = "moodle-service-project"
    project_number            = "123456789012"
    region                    = "southamerica-east1"
    prefix                    = "moodle"
    network_mode              = "shared_vpc"
    standalone_network_config = {}
    shared_vpc_config = {
      host_project_id         = "netops-host-project"
      network_name            = "shared-vpc"
      gke_subnet_name         = "gke-moodle-subnet"
      gke_pods_range_name     = "pod-range-gke-1"
      gke_services_range_name = "svc-range-gke-1"
      manage_shared_vpc_iam   = false
    }
    needs_psa           = true
    needs_filestore_psa = true
    needs_redis_cluster = false
  }

  assert {
    condition     = length(google_compute_network.vpc) == 0 && length(google_compute_subnetwork.gke) == 0 && length(google_compute_router_nat.nat) == 0 && length(google_service_networking_connection.psa) == 0
    error_message = "Shared VPC mode must create zero VPC, subnet, NAT, or PSA resources."
  }

  assert {
    condition     = length(google_compute_subnetwork_iam_member.shared_gke_agent_network_user) == 0 && length(google_project_iam_member.shared_gke_host_service_agent_user) == 0
    error_message = "manage_shared_vpc_iam = false must create zero Host Project IAM bindings."
  }
}

run "network_module_shared_vpc_optional_host_iam" {
  command = plan

  module {
    source = "./modules/network"
  }

  override_data {
    target = data.google_compute_network.shared[0]
    values = {
      id        = "projects/netops-host-project/global/networks/shared-vpc"
      self_link = "https://www.googleapis.com/compute/v1/projects/netops-host-project/global/networks/shared-vpc"
    }
  }

  override_data {
    target = data.google_compute_subnetwork.shared_gke[0]
    values = {
      id   = "projects/netops-host-project/regions/southamerica-east1/subnetworks/gke-moodle-subnet"
      name = "gke-moodle-subnet"
      secondary_ip_range = [
        {
          range_name    = "pod-range-gke-1"
          ip_cidr_range = "10.168.0.0/14"
        },
        {
          range_name    = "svc-range-gke-1"
          ip_cidr_range = "10.172.0.0/19"
        },
      ]
    }
  }

  variables {
    project_id                = "moodle-service-project"
    project_number            = "123456789012"
    region                    = "southamerica-east1"
    prefix                    = "moodle"
    network_mode              = "shared_vpc"
    standalone_network_config = {}
    shared_vpc_config = {
      host_project_id         = "netops-host-project"
      network_name            = "shared-vpc"
      gke_subnet_name         = "gke-moodle-subnet"
      gke_pods_range_name     = "pod-range-gke-1"
      gke_services_range_name = "svc-range-gke-1"
      manage_shared_vpc_iam   = true
    }
    needs_psa           = true
    needs_filestore_psa = false
    needs_redis_cluster = false
  }

  assert {
    condition     = length(google_compute_subnetwork_iam_member.shared_gke_agent_network_user) == 1 && length(google_compute_subnetwork_iam_member.shared_cloudservices_network_user) == 1 && length(google_project_iam_member.shared_gke_host_service_agent_user) == 1
    error_message = "manage_shared_vpc_iam = true must plan all 3 Host Project IAM bindings."
  }
}

run "network_module_shared_vpc_fails_when_secondary_range_missing" {
  command = plan

  module {
    source = "./modules/network"
  }

  override_data {
    target = data.google_compute_network.shared[0]
    values = {
      id        = "projects/netops-host-project/global/networks/shared-vpc"
      self_link = "https://www.googleapis.com/compute/v1/projects/netops-host-project/global/networks/shared-vpc"
    }
  }

  override_data {
    target = data.google_compute_subnetwork.shared_gke[0]
    values = {
      id   = "projects/netops-host-project/regions/southamerica-east1/subnetworks/gke-moodle-subnet"
      name = "gke-moodle-subnet"
      secondary_ip_range = [
        {
          range_name    = "pod-range-gke-1"
          ip_cidr_range = "10.168.0.0/14"
        },
      ]
    }
  }

  variables {
    project_id                = "moodle-service-project"
    project_number            = "123456789012"
    region                    = "southamerica-east1"
    prefix                    = "moodle"
    network_mode              = "shared_vpc"
    standalone_network_config = {}
    shared_vpc_config = {
      host_project_id         = "netops-host-project"
      network_name            = "shared-vpc"
      gke_subnet_name         = "gke-moodle-subnet"
      gke_pods_range_name     = "pod-range-gke-1"
      gke_services_range_name = "svc-range-gke-1"
      manage_shared_vpc_iam   = false
    }
    needs_psa           = false
    needs_filestore_psa = false
    needs_redis_cluster = false
  }

  expect_failures = [
    data.google_compute_subnetwork.shared_gke,
  ]
}

# ==============================================================================
# Usage Attribution Label Tests
# ==============================================================================

run "usage_attribution_label_enabled_by_default" {
  command = plan

  override_data {
    target = data.google_project.current
    values = {
      number = "123456789012"
    }
  }

  variables {
    project_id = "moodle-test-project"
    region     = "us-central1"
  }

  assert {
    condition     = output.resource_labels["goog-packaged-solution"] == "moodle-on-gcp"
    error_message = "Expected goog-packaged-solution = moodle-on-gcp on all resources by default."
  }

  assert {
    condition     = output.resource_labels["workload"] == "moodle" && output.resource_labels["managed-by"] == "terraform"
    error_message = "Expected the default workload and managed-by labels to be preserved alongside the attribution label."
  }
}

run "usage_attribution_opt_out_removes_label" {
  command = plan

  override_data {
    target = data.google_project.current
    values = {
      number = "123456789012"
    }
  }

  variables {
    project_id                  = "moodle-test-project"
    region                      = "us-central1"
    enable_solution_attribution = false
  }

  assert {
    condition     = !contains(keys(output.resource_labels), "goog-packaged-solution")
    error_message = "enable_solution_attribution = false must remove the goog-packaged-solution label."
  }

  assert {
    condition     = output.resource_labels["workload"] == "moodle"
    error_message = "Opting out of attribution must keep the remaining labels."
  }
}

run "standalone_autopilot_valkey_cluster_regional_pd" {
  command = plan

  override_data {
    target = data.google_project.current
    values = {
      number = "123456789012"
    }
  }

  variables {
    project_id   = "moodle-test-project"
    region       = "us-central1"
    prefix       = "moodle-valkey"
    network_mode = "standalone"

    gke_config = {
      mode                = "autopilot"
      deletion_protection = false
    }

    redis_config = {
      mode                  = "valkey_cluster"
      cluster_shard_count   = 3
      cluster_replica_count = 1
      valkey_engine_version = "VALKEY_8_0"
      valkey_node_type      = "STANDARD_SMALL"
    }

    storage_config = {
      type            = "regional-pd"
      pd_disk_type    = "pd-balanced"
      pd_disk_size_gb = 200
    }
  }

  assert {
    condition     = output.redis_mode == "valkey_cluster"
    error_message = "Expected Memorystore for Valkey Cluster mode."
  }

  assert {
    condition     = output.storage_type == "regional-pd" && output.regional_pd_name == "moodle-valkey-regional-pd"
    error_message = "Expected Regional PD storage alongside Valkey Cluster."
  }

  assert {
    condition     = output.resource_labels["goog-packaged-solution"] == "moodle-on-gcp"
    error_message = "Expected usage attribution label on Valkey Cluster deployment."
  }
}

run "redis_module_valkey_cluster_standalone_vs_shared_vpc" {
  command = plan

  module {
    source = "./modules/redis"
  }

  variables {
    project_id                  = "moodle-service-project"
    region                      = "us-central1"
    prefix                      = "moodle-valkey"
    labels                      = { "goog-packaged-solution" = "moodle-on-gcp", workload = "moodle" }
    network_mode                = "shared_vpc"
    network_id                  = "projects/netops-host-project/global/networks/shared-vpc"
    psa_connection_id           = ""
    redis_cluster_psc_subnet_id = ""

    redis_config = {
      mode                  = "valkey_cluster"
      cluster_shard_count   = 3
      cluster_replica_count = 1
      valkey_engine_version = "VALKEY_8_0"
      valkey_node_type      = "STANDARD_SMALL"
    }
  }

  assert {
    condition     = length(google_memorystore_instance.valkey_cluster) == 1 && google_memorystore_instance.valkey_cluster[0].mode == "CLUSTER" && google_memorystore_instance.valkey_cluster[0].engine_version == "VALKEY_8_0"
    error_message = "Expected Valkey 8.0 Cluster instance to be planned."
  }

  assert {
    condition     = google_memorystore_instance.valkey_cluster[0].labels["goog-packaged-solution"] == "moodle-on-gcp"
    error_message = "Expected goog-packaged-solution label on google_memorystore_instance.valkey_cluster."
  }

  assert {
    condition     = length(google_network_connectivity_service_connection_policy.valkey_cluster) == 0
    error_message = "Shared VPC mode must not create a Service Connection Policy inside the Service Project."
  }
}

run "redis_module_valkey_cluster_standalone_creates_scp" {
  command = plan

  module {
    source = "./modules/redis"
  }

  variables {
    project_id                  = "moodle-standalone-project"
    region                      = "us-central1"
    prefix                      = "moodle-valkey"
    labels                      = { "goog-packaged-solution" = "moodle-on-gcp", workload = "moodle" }
    network_mode                = "standalone"
    network_id                  = "projects/moodle-standalone-project/global/networks/moodle-vpc"
    psa_connection_id           = ""
    redis_cluster_psc_subnet_id = "projects/moodle-standalone-project/regions/us-central1/subnetworks/moodle-psc"

    redis_config = {
      mode                  = "valkey_cluster"
      cluster_shard_count   = 3
      cluster_replica_count = 1
    }
  }

  assert {
    condition     = length(google_network_connectivity_service_connection_policy.valkey_cluster) == 1 && google_network_connectivity_service_connection_policy.valkey_cluster[0].service_class == "gcp-memorystore"
    error_message = "Standalone mode must create a gcp-memorystore Service Connection Policy for Valkey Cluster."
  }
}

run "rejects_invalid_solution_attribution_slug" {
  command = plan

  variables {
    project_id                = "moodle-test-project"
    region                    = "us-central1"
    solution_attribution_slug = "Moodle On GCP"
  }

  expect_failures = [
    var.solution_attribution_slug,
  ]
}

run "gke_module_standard_removes_default_node_pool" {
  command = plan

  module {
    source = "./modules/gke"
  }

  variables {
    project_id              = "moodle-test-project"
    region                  = "us-central1"
    prefix                  = "moodle-std"
    labels                  = { "goog-packaged-solution" = "moodle-on-gcp", workload = "moodle" }
    network_id              = "projects/moodle-test-project/global/networks/moodle-vpc"
    subnetwork_id           = "projects/moodle-test-project/regions/us-central1/subnetworks/moodle-subnet"
    gke_pods_range_name     = "pod-range-gke-1"
    gke_services_range_name = "svc-range-gke-1"

    gke_config = {
      mode                = "standard"
      deletion_protection = false
    }
  }

  assert {
    condition     = length(google_container_cluster.standard) == 1 && google_container_cluster.standard[0].remove_default_node_pool == true && google_container_cluster.standard[0].initial_node_count == 1
    error_message = "Standard GKE cluster must set remove_default_node_pool = true and initial_node_count = 1 for STABLE channel API compatibility."
  }

  assert {
    condition     = google_container_cluster.standard[0].node_config[0].shielded_instance_config[0].enable_secure_boot == true
    error_message = "Standard GKE cluster bootstrap node_config must enable Shielded VM Secure Boot to comply with constraints/compute.requireShieldedVm."
  }

  assert {
    condition     = length(google_container_node_pool.standard_primary) == 1
    error_message = "Standard GKE mode must plan the dedicated standard_primary node pool."
  }
}

# ==============================================================================
# Variable Validation Negative Tests
# ==============================================================================

run "rejects_placeholder_project_id" {
  command = plan

  variables {
    project_id = "<YOUR-PROJECT-ID>"
    region     = "us-central1"
  }

  expect_failures = [
    var.project_id,
  ]
}

run "rejects_shared_vpc_without_host_project" {
  command = plan

  variables {
    project_id   = "moodle-service-project"
    region       = "us-central1"
    network_mode = "shared_vpc"
    shared_vpc_config = {
      host_project_id = ""
      network_name    = ""
      gke_subnet_name = ""
    }
  }

  expect_failures = [
    var.shared_vpc_config,
  ]
}
