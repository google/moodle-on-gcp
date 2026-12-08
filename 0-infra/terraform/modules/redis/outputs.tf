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

output "endpoint_host" {
  value = (
    local.is_instance ? google_redis_instance.this[0].host : (
      local.is_cluster ? try(google_redis_cluster.this[0].discovery_endpoints[0].address, "") : ""
    )
  )
}

output "endpoint_port" {
  value = (
    local.is_instance ? google_redis_instance.this[0].port : (
      local.is_cluster ? try(google_redis_cluster.this[0].discovery_endpoints[0].port, 6379) : 0
    )
  )
}

output "auth_secret_id" {
  value = local.is_instance && var.redis_config.auth_enabled ? google_secret_manager_secret.redis_auth[0].id : ""
}
