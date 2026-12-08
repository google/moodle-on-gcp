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

output "instance_name" {
  value = local.enabled ? google_sql_database_instance.primary[0].name : ""
}

output "private_ip_address" {
  value = local.enabled ? google_sql_database_instance.primary[0].private_ip_address : ""
}

output "read_replica_private_ip" {
  value = local.enabled && var.database_config.read_replica_enabled ? google_sql_database_instance.read_replica[0].private_ip_address : ""
}

output "password_secret_id" {
  value = local.enabled ? google_secret_manager_secret.db_password[0].id : ""
}
