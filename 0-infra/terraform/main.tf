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

data "google_project" "current" {
  project_id = var.project_id
}

locals {
  primary_zone = coalesce(var.zone, "${var.region}-a")
  replica_zone = coalesce(var.replica_zone, "${var.region}-b")

  # Non-PII usage attribution label (opt out with enable_solution_attribution = false).
  attribution_labels = var.enable_solution_attribution ? {
    "goog-packaged-solution" = var.solution_attribution_slug
  } : {}

  common_labels = merge(var.labels, local.attribution_labels)

  needs_psa = (
    var.database_config.enabled ||
    var.storage_config.type == "filestore" ||
    (var.redis_config.mode == "instance" && var.redis_config.connect_mode == "PRIVATE_SERVICE_ACCESS")
  )

  needs_filestore_psa = var.storage_config.type == "filestore"
  needs_redis_cluster = contains(["cluster", "valkey_cluster"], var.redis_config.mode)

  required_apis = var.enable_apis ? toset(distinct(concat(
    [
      "compute.googleapis.com",
      "container.googleapis.com",
      "iam.googleapis.com",
      "logging.googleapis.com",
      "monitoring.googleapis.com",
      "secretmanager.googleapis.com",
      "servicenetworking.googleapis.com",
    ],
    var.database_config.enabled ? ["sqladmin.googleapis.com"] : [],
    contains(["instance", "cluster"], var.redis_config.mode) ? ["redis.googleapis.com"] : [],
    var.redis_config.mode == "valkey_cluster" ? ["memorystore.googleapis.com", "serviceconsumermanagement.googleapis.com"] : [],
    local.needs_redis_cluster ? ["networkconnectivity.googleapis.com"] : [],
    var.storage_config.type == "filestore" ? ["file.googleapis.com"] : [],
    var.platform_config.create_artifact_registry ? ["artifactregistry.googleapis.com"] : [],
    var.platform_config.create_artifact_registry && var.platform_config.grant_cloudbuild_writer ? ["cloudbuild.googleapis.com"] : [],
  ))) : toset([])
}

resource "google_project_service" "required" {
  for_each = local.required_apis

  project                    = var.project_id
  service                    = each.value
  disable_dependent_services = false
  disable_on_destroy         = false
}

module "network" {
  source = "./modules/network"

  project_id                = var.project_id
  project_number            = data.google_project.current.number
  region                    = var.region
  prefix                    = var.prefix
  network_mode              = var.network_mode
  standalone_network_config = var.standalone_network_config
  shared_vpc_config         = var.shared_vpc_config
  needs_psa                 = local.needs_psa
  needs_filestore_psa       = local.needs_filestore_psa
  needs_redis_cluster       = local.needs_redis_cluster

  depends_on = [google_project_service.required]
}

module "gke" {
  source = "./modules/gke"

  project_id              = var.project_id
  region                  = var.region
  prefix                  = var.prefix
  labels                  = local.common_labels
  network_id              = module.network.network_id
  subnetwork_id           = module.network.gke_subnet_id
  gke_pods_range_name     = module.network.gke_pods_range_name
  gke_services_range_name = module.network.gke_services_range_name
  gke_config              = var.gke_config

  depends_on = [
    google_project_service.required,
    module.network,
  ]
}

module "database" {
  source = "./modules/database"

  project_id        = var.project_id
  region            = var.region
  zone              = local.primary_zone
  prefix            = var.prefix
  labels            = local.common_labels
  network_id        = module.network.network_id
  psa_connection_id = module.network.psa_connection_id
  database_config   = var.database_config

  depends_on = [
    google_project_service.required,
    module.network,
  ]
}

module "redis" {
  source = "./modules/redis"

  project_id                  = var.project_id
  region                      = var.region
  prefix                      = var.prefix
  labels                      = local.common_labels
  network_mode                = var.network_mode
  network_id                  = module.network.network_id
  psa_connection_id           = module.network.psa_connection_id
  redis_cluster_psc_subnet_id = module.network.redis_cluster_psc_subnet_id
  redis_config                = var.redis_config

  depends_on = [
    google_project_service.required,
    module.network,
  ]
}

module "storage" {
  source = "./modules/storage"

  project_id                  = var.project_id
  region                      = var.region
  zone                        = local.primary_zone
  replica_zone                = local.replica_zone
  prefix                      = var.prefix
  labels                      = local.common_labels
  network_id                  = module.network.network_id
  psa_connection_id           = module.network.psa_connection_id
  filestore_reserved_ip_range = module.network.filestore_reserved_ip_range
  storage_config              = var.storage_config

  depends_on = [
    google_project_service.required,
    module.network,
  ]
}

module "platform" {
  source = "./modules/platform"

  project_id      = var.project_id
  project_number  = data.google_project.current.number
  region          = var.region
  zone            = local.primary_zone
  prefix          = var.prefix
  labels          = local.common_labels
  subnetwork_id   = module.network.gke_subnet_id
  platform_config = var.platform_config

  depends_on = [
    google_project_service.required,
    module.network,
  ]
}
