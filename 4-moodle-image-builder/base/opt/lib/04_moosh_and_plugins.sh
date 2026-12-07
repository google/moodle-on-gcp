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
# Moosh installation, plugin catalog refresh, and automated plugin provisioning
# (report_benchmark, tool_opcache, and local_redislock with GitHub fallback).
# Sourced by /opt/setup_moodle.sh.

moodle_setup_moosh() {
  filename="$MOODLE_DATAROOT_PATH/moosh/.installed"
  echo "Checking if Moosh is already setup ..."
  if [ ! -f "$filename" ] || [ ! -f "$MOODLE_DATAROOT_PATH/moosh/vendor/autoload.php" ]; then
    echo "Downloading Moosh ..."
    curl --silent --location "$MOOSH_URL" --output /tmp/moosh.tar.gz
    if [ -n "$MOOSH_SHA256" ]; then
      echo "Verifying Moosh checksum ..."
      if ! echo "$MOOSH_SHA256  /tmp/moosh.tar.gz" | sha256sum -c -; then
        echo "ERROR: Moosh checksum verification failed!" >&2
        rm -fv /tmp/moosh.tar.gz
        exit 1
      fi
      echo "Moosh checksum verified."
    else
      echo "WARNING: MOOSH_SHA256 is not set. Skipping checksum verification."
    fi

    echo "Extracting Moosh ..."
    tar -xzf /tmp/moosh.tar.gz --totals=USR1 --strip-components=1 -C "$MOODLE_DATAROOT_PATH/moosh"
    rm -fv /tmp/moosh.tar.gz
    chown -R www:www "$MOODLE_DATAROOT_PATH/moosh"
    cd "$MOODLE_DATAROOT_PATH/moosh" && (sudo -u www composer --quiet --no-interaction --no-cache install --no-dev || sudo -u www composer --quiet --no-interaction --no-cache update) && cd /
    chown -R www:www "$MOODLE_DATAROOT_PATH/moosh"
    sudo -u www sed -i 's/\$arg, \$v);/\$arg, \$v \? \$v \: \"\");/g' "$MOODLE_DATAROOT_PATH/moosh/Moosh/MooshCommand.php" 2>/dev/null || true
    if [ -f "$MOODLE_DATAROOT_PATH/moosh/vendor/autoload.php" ]; then
      touch "$filename"
    fi
    printf 'Done downloading and setting up Moosh ...\n\n'
  else
    echo "Moosh is already setup, skipping ..."
  fi

  # Create symlink for moosh within the image itself
  ln -sf "$MOODLE_DATAROOT_PATH/moosh/moosh.php" /bin/moosh

  # Refresh available plugins list
  echo "Updating Moosh plugins list for www user ..."
  sudo -u www moosh --moodle-path="$MOODLE_PATH" plugin-list > /dev/null 2>&1
  echo "Done updating Moosh plugins list for www user ..."
}

moodle_install_plugins() {
  # report_benchmark
  filename="$MOODLE_DATAROOT_PATH/moosh/.plugin-report-benchmark-installed"
  if [ ! -f "$filename" ]; then
    echo "Installing the plugin report_benchmark via Moosh ..."
    sudo -u www moosh --moodle-path="$MOODLE_PATH" plugin-install -f -d report_benchmark
    touch "$filename"
    echo "Done installing the plugin report_benchmark via Moosh ..."
  fi

  # tool_opcache
  filename="$MOODLE_DATAROOT_PATH/moosh/.plugin-tool_opcache-installed"
  if [ ! -f "$filename" ]; then
    echo "Installing the plugin tool_opcache via Moosh ..."
    sudo -u www moosh --moodle-path="$MOODLE_PATH" plugin-install -f -d tool_opcache
    touch "$filename"
    echo "Done installing the plugin tool_opcache via Moosh ..."
  fi

  # local_redislock when Redis locking is configured (addresses Issue #13)
  if [ -n "$REDIS_LOCK_HOST_AND_PORT" ]; then
    filename="$MOODLE_DATAROOT_PATH/moosh/.plugin-local_redislock-installed"
    if [ ! -f "$filename" ]; then
      echo "Installing the plugin local_redislock (Issue #13) ..."
      sudo -u www moosh --moodle-path="$MOODLE_PATH" plugin-install -f -d local_redislock || true
      if [ ! -f "$MOODLE_PATH/local/redislock/version.php" ] && [ ! -f "$MOODLE_PATH/public/local/redislock/version.php" ]; then
        echo "Downloading local_redislock directly from GitHub (open-lms-open-source/moodle-local_redislock) ..."
        REDISLOCK_URL="${REDISLOCK_PLUGIN_URL:-https://github.com/open-lms-open-source/moodle-local_redislock/archive/refs/heads/master.tar.gz}"
        if [ -d "$MOODLE_PATH/public/local" ]; then
          REDISLOCK_TARGET_DIR="$MOODLE_PATH/public/local/redislock"
        else
          REDISLOCK_TARGET_DIR="$MOODLE_PATH/local/redislock"
        fi
        mkdir -p "$REDISLOCK_TARGET_DIR"
        if curl --silent --location --fail "$REDISLOCK_URL" | tar -xz --strip-components=1 -C "$REDISLOCK_TARGET_DIR"; then
          chown -R www:www "$REDISLOCK_TARGET_DIR"
          if [ "$REDISLOCK_TARGET_DIR" = "$MOODLE_PATH/public/local/redislock" ] && [ ! -e "$MOODLE_PATH/local/redislock" ]; then
            mkdir -p "$MOODLE_PATH/local"
            cp -a "$REDISLOCK_TARGET_DIR" "$MOODLE_PATH/local/redislock"
            chown -R www:www "$MOODLE_PATH/local/redislock"
          fi
          sudo -u www php83 -d max_input_vars=10000 "$MOODLE_PATH/admin/cli/upgrade.php" --non-interactive --allow-unstable || true
        fi
      fi
      touch "$filename"
      echo "Done installing the plugin local_redislock ..."
    fi
  fi
}
