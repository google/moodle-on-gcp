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

locals {
  enabled       = var.database_config.enabled
  is_mysql      = var.database_config.engine == "mysqli"
  is_pgsql      = var.database_config.engine == "pgsql"
  instance_name = coalesce(var.database_config.instance_name, "${var.prefix}-sql")
  replica_tier  = coalesce(var.database_config.read_replica_tier, var.database_config.tier)
  db_version    = local.is_pgsql ? var.database_config.postgres_version : var.database_config.mysql_version

  mysql_flags = local.is_mysql ? [
    {
      name  = "character_set_server"
      value = var.database_config.mysql_charset
    },
    {
      name  = "default_time_zone"
      value = var.database_config.mysql_default_time_zone
    },
  ] : []
}

resource "random_password" "db_password" {
  count            = local.enabled ? 1 : 0
  length           = 28
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "google_secret_manager_secret" "db_password" {
  count     = local.enabled ? 1 : 0
  project   = var.project_id
  secret_id = "${var.prefix}-db-password"
  labels    = var.labels

  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "db_password" {
  count       = local.enabled ? 1 : 0
  secret      = google_secret_manager_secret.db_password[0].id
  secret_data = random_password.db_password[0].result
}

resource "google_sql_database_instance" "primary" {
  count               = local.enabled ? 1 : 0
  project             = var.project_id
  name                = local.instance_name
  region              = var.region
  database_version    = local.db_version
  deletion_protection = var.database_config.deletion_protection

  settings {
    tier              = var.database_config.tier
    edition           = var.database_config.edition
    availability_type = var.database_config.availability_type
    disk_size         = var.database_config.disk_size_gb
    disk_type         = var.database_config.disk_type
    disk_autoresize   = var.database_config.disk_autoresize
    user_labels       = var.labels

    location_preference {
      zone = var.zone
    }

    ip_configuration {
      ipv4_enabled    = false
      private_network = var.network_id
      ssl_mode        = "ENCRYPTED_ONLY"
    }

    backup_configuration {
      enabled                        = true
      start_time                     = var.database_config.backup_start_time
      binary_log_enabled             = local.is_mysql
      point_in_time_recovery_enabled = local.is_pgsql
      transaction_log_retention_days = var.database_config.transaction_log_days

      backup_retention_settings {
        retained_backups = var.database_config.retained_backups
        retention_unit   = "COUNT"
      }
    }

    maintenance_window {
      day          = 7
      hour         = 8
      update_track = "stable"
    }

    dynamic "database_flags" {
      for_each = local.mysql_flags
      content {
        name  = database_flags.value.name
        value = database_flags.value.value
      }
    }
  }
}

resource "google_sql_database" "moodle" {
  count     = local.enabled ? 1 : 0
  project   = var.project_id
  instance  = google_sql_database_instance.primary[0].name
  name      = var.database_config.database_name
  charset   = local.is_mysql ? var.database_config.mysql_charset : "UTF8"
  collation = local.is_mysql ? var.database_config.mysql_collation : null
}

resource "google_sql_user" "moodle" {
  count    = local.enabled ? 1 : 0
  project  = var.project_id
  instance = google_sql_database_instance.primary[0].name
  name     = var.database_config.db_user
  host     = local.is_mysql ? "%" : null
  password = random_password.db_password[0].result
}

resource "google_sql_database_instance" "read_replica" {
  count                = local.enabled && var.database_config.read_replica_enabled ? 1 : 0
  project              = var.project_id
  name                 = "${local.instance_name}-replica"
  region               = var.region
  database_version     = local.db_version
  master_instance_name = google_sql_database_instance.primary[0].name
  deletion_protection  = var.database_config.deletion_protection

  replica_configuration {
    failover_target = false
  }

  settings {
    tier              = local.replica_tier
    edition           = var.database_config.edition
    availability_type = "ZONAL"
    disk_size         = var.database_config.disk_size_gb
    disk_type         = var.database_config.disk_type
    disk_autoresize   = var.database_config.disk_autoresize
    user_labels       = var.labels

    ip_configuration {
      ipv4_enabled    = false
      private_network = var.network_id
      ssl_mode        = "ENCRYPTED_ONLY"
    }
  }

  depends_on = [
    google_sql_database.moodle,
    google_sql_user.moodle,
  ]
}
