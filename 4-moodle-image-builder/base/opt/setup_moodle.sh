#!/bin/sh
# Copyright 2022 Google LLC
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
#
# Orchestrator for Moodle container startup. Sources modular POSIX sh libraries
# under /opt/lib/ and executes the bootstrap, reconciliation, plugin, cache, and
# cron pipeline in deterministic order.

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
LIB_DIR="$SCRIPT_DIR/lib"

. "$LIB_DIR/01_runtime_config.sh"
. "$LIB_DIR/02_moodle_install.sh"
. "$LIB_DIR/03_moodle_autoupgrade.sh"
. "$LIB_DIR/04_moosh_and_plugins.sh"
. "$LIB_DIR/05_redis_muc_and_cron.sh"

# 1. Runtime directories, NGINX/PHP-FPM config templates, dynamic overrides, and DB driver
moodle_init_directories
moodle_configure_nginx_and_php

# 2. First-boot Moodle installation OR declarative core auto-upgrade reconciliation
echo "Checking if Moodle is already setup ..."
if [ ! -f "$MOODLE_DATAROOT_PATH/.moodle-installed" ]; then
  moodle_install_initial
else
  echo "Yes! All set Moodle setup ..."
  moodle_reconcile_autoupgrade || exit 1
fi

# 3. Moodle 5.1+ /public webroot alignment (MDL-83424)
moodle_align_nginx_public_webroot

# 4. In-pod cron registration (can be disabled via MOODLE_ENABLE_IN_POD_CRON=false)
moodle_configure_cron

# 5. Moosh, standard + Redis locking plugins, and Redis MUC cache mappings
moodle_setup_moosh
moodle_install_plugins
moodle_configure_redis_muc

echo "All steps are done properly now! Moodle is properly installed ..."
