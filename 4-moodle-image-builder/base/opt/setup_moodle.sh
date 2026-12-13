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
# cron pipeline in deterministic order. Uses a POSIX-atomic leader lock on
# MOODLE_DATAROOT_PATH during first-boot bootstrap so multi-pod RWX deployments
# (Filestore or NFS-Ganesha) never race on extraction or install_database.php.

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
LIB_DIR="$SCRIPT_DIR/lib"

. "$LIB_DIR/01_runtime_config.sh"
. "$LIB_DIR/02_moodle_install.sh"
. "$LIB_DIR/03_moodle_autoupgrade.sh"
. "$LIB_DIR/04_moosh_and_plugins.sh"
. "$LIB_DIR/05_redis_muc_and_cron.sh"

# 1. Runtime directories (idempotent mkdir -p on all pods)
moodle_init_directories

BOOT_LOCK_DIR="$MOODLE_DATAROOT_PATH/.moodle-bootstrap.lock"
BOOT_DONE_MARKER="$MOODLE_DATAROOT_PATH/.moodle-bootstrap-done"
BOOT_LOCK_MAX_AGE="${MOODLE_BOOTSTRAP_LOCK_MAX_AGE:-1200}"
BOOT_LOCK_POLL_SECS="${MOODLE_BOOTSTRAP_LOCK_POLL_SECS:-5}"
DID_LEADER_BOOTSTRAP="false"

# 2. First-boot RWX leader election: only one pod extracts Moodle, installs DB,
#    bootstraps Moosh/plugins, and maps Redis/Valkey MUC while followers wait.
if [ ! -f "$BOOT_DONE_MARKER" ]; then
  while true; do
    if [ -f "$BOOT_DONE_MARKER" ]; then
      echo "First-time Moodle bootstrap already completed by leader pod."
      break
    fi

    if mkdir "$BOOT_LOCK_DIR" 2>/dev/null || [ "$(cat "$BOOT_LOCK_DIR/owner" 2>/dev/null || true)" = "$(hostname)" ]; then
      mkdir -p "$BOOT_LOCK_DIR"
      hostname > "$BOOT_LOCK_DIR/owner"
      date +%s > "$BOOT_LOCK_DIR/started_at"
      trap 'rm -rfv "$BOOT_LOCK_DIR" 2>/dev/null || true' EXIT INT TERM
      echo "Acquired RWX bootstrap leader lock ($BOOT_LOCK_DIR, owner=$(hostname)) ..."

      if [ ! -f "$BOOT_DONE_MARKER" ]; then
        moodle_configure_nginx_and_php
        echo "Checking if Moodle is already setup ..."
        if [ ! -f "$MOODLE_DATAROOT_PATH/.moodle-installed" ]; then
          moodle_install_initial
        else
          echo "Yes! All set Moodle setup ..."
          moodle_reconcile_autoupgrade || exit 1
        fi
        moodle_align_nginx_public_webroot
        moodle_configure_cron
        moodle_setup_moosh
        moodle_install_plugins
        moodle_configure_redis_muc
        touch "$BOOT_DONE_MARKER"
        DID_LEADER_BOOTSTRAP="true"
      fi

      rm -rfv "$BOOT_LOCK_DIR" >/dev/null 2>&1 || true
      trap - EXIT INT TERM
      echo "Released RWX bootstrap leader lock."
      break
    fi

    if [ -f "$BOOT_LOCK_DIR/started_at" ]; then
      lock_started="$(cat "$BOOT_LOCK_DIR/started_at" 2>/dev/null || echo 0)"
      now_ts="$(date +%s)"
      case "$lock_started" in
        ''|*[!0-9]*) lock_started=0 ;;
      esac
      lock_age=$((now_ts - lock_started))
      if [ "$lock_age" -gt "$BOOT_LOCK_MAX_AGE" ]; then
        echo "WARNING: Removing stale Moodle bootstrap lock at $BOOT_LOCK_DIR (age ${lock_age}s > ${BOOT_LOCK_MAX_AGE}s) ..."
        rm -rfv "$BOOT_LOCK_DIR" >/dev/null 2>&1 || true
        continue
      fi
    fi

    echo "Another pod holds $BOOT_LOCK_DIR; waiting ${BOOT_LOCK_POLL_SECS}s for initial Moodle bootstrap ..."
    sleep "$BOOT_LOCK_POLL_SECS"
  done
fi

# 3. Steady-state pods (and followers after leader finishes) run idempotent config & upgrade check
if [ "$DID_LEADER_BOOTSTRAP" != "true" ]; then
  moodle_configure_nginx_and_php
  echo "Checking if Moodle is already setup ..."
  if [ ! -f "$MOODLE_DATAROOT_PATH/.moodle-installed" ]; then
    moodle_install_initial
  else
    echo "Yes! All set Moodle setup ..."
    moodle_reconcile_autoupgrade || exit 1
  fi
  moodle_align_nginx_public_webroot
  moodle_configure_cron
  moodle_setup_moosh
  moodle_install_plugins
  moodle_configure_redis_muc
fi

echo "All steps are done properly now! Moodle is properly installed ..."
