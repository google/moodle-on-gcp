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
# First-boot Moodle download, checksum verification, Composer dependency
# installation, database bootstrap, config.php hardening, ClamAV DB init,
# publicpaths port-8080 adjustment, and Boost CSS precompilation.
# Runs fully rootless as user `www` (UID 1000). Sourced by /opt/setup_moodle.sh.

MOODLE_TEMPLATES_DIR="${MOODLE_TEMPLATES_DIR:-/usr/share/moodle/templates}"

moodle_apply_read_replica_config() {
  cfg_file="$1"
  if [ "${DB_PERSIST:-false}" = "true" ]; then
    sed -i "s/'dbpersist' => 0,/'dbpersist' => true,/" "$cfg_file"
  fi
  case "${DB_READ_REPLICA_HOST:-}" in
    ''|\<*) return 0 ;;
  esac
  if [ -n "${DB_PROXY_READ_HOST:-}" ]; then
    sed -i '/\$CFG->dboptions/a \ \ '\''readonly'\'' => [ '\''instance'\'' => [ '\''dbhost'\'' => getenv('\''DB_PROXY_READ_HOST'\''), '\''dbport'\'' => (int)(getenv('\''DB_PROXY_READ_PORT'\'') ?: 6034) ], '\''connecttimeout'\'' => 2, '\''latency'\'' => 0.5 ],' "$cfg_file"
  elif [ -n "$DB_READ_REPLICA_USER" ] && [ -n "$DB_READ_REPLICA_PASSWORD" ] && [ -n "$DB_READ_REPLICA_PORT" ]; then
    sed -i '/\$CFG->dboptions/a \ \ '\''readonly'\'' => [ '\''instance'\'' => [ '\''dbhost'\'' => getenv('\''DB_READ_REPLICA_HOST'\''), '\''dbport'\'' => getenv('\''DB_READ_REPLICA_PORT'\''), '\''dbuser'\'' => getenv('\''DB_READ_REPLICA_USER'\''), '\''dbpass'\'' => getenv('\''DB_READ_REPLICA_PASSWORD'\'') ] ],' "$cfg_file"
  else
    sed -i '/\$CFG->dboptions/a \ \ '\''readonly'\'' => [ '\''instance'\'' => [ getenv('\''DB_READ_REPLICA_HOST'\'') ] ],' "$cfg_file"
  fi
}

moodle_generate_tls_config_php() {
  cfg_file="$1"
  php83 -r '
    $cfg_file = $argv[1];
    $dbtype = (string)getenv("DB_TYPE");
    $dbssl = (string)getenv("DB_SSL_MODE");
    $dbport = getenv("DB_HOST_PORT");
    $dboptions = [
      "dbpersist" => 0,
      "dbport" => ($dbport !== false && $dbport !== "") ? (int)$dbport : "",
      "dbsocket" => "",
    ];
    if ($dbtype === "mysqli" || $dbtype === "mariadb") {
      $dboptions["dbcollation"] = "utf8mb4_unicode_ci";
    }
    if ($dbssl !== "") {
      $dboptions["ssl"] = $dbssl;
    }
    $out  = "<?php  // Moodle configuration file\n\n";
    $out .= "unset(\$CFG);\nglobal \$CFG;\n\$CFG = new stdClass();\n\n";
    $out .= "\$CFG->dbtype    = " . var_export($dbtype, true) . ";\n";
    $out .= "\$CFG->dblibrary = '\''native'\'';\n";
    $out .= "\$CFG->dbhost    = " . var_export((string)getenv("DB_HOST"), true) . ";\n";
    $out .= "\$CFG->dbname    = " . var_export((string)getenv("DB_NAME"), true) . ";\n";
    $out .= "\$CFG->dbuser    = " . var_export((string)getenv("DB_USER"), true) . ";\n";
    $out .= "\$CFG->dbpass    = " . var_export((string)getenv("DB_PASS"), true) . ";\n";
    $out .= "\$CFG->prefix    = " . var_export((string)getenv("DB_PREFIX"), true) . ";\n";
    $out .= "\$CFG->dboptions = " . var_export($dboptions, true) . ";\n\n";
    $out .= "\$CFG->wwwroot   = " . var_export((string)getenv("SITE_URL"), true) . ";\n";
    $out .= "\$CFG->dataroot  = " . var_export((string)getenv("MOODLE_DATAROOT_PATH"), true) . ";\n";
    $out .= "\$CFG->admin     = '\''admin'\'';\n\n";
    $out .= "\$CFG->directorypermissions = 0750;\n\n";
    $out .= "require_once(__DIR__ . '\''/lib/setup.php'\'');\n\n";
    $out .= "// There is no php closing tag in this file,\n";
    $out .= "// it is intentional because it prevents trailing whitespace problems!\n";
    if (file_put_contents($cfg_file, $out) === false) {
      fwrite(STDERR, "ERROR: Failed to write $cfg_file\n");
      exit(1);
    }
  ' "$cfg_file"
}

moodle_install_initial() {
  if [ ! -f "$MOODLE_PATH/config.php" ]; then
    printf 'Nope, not installed, so, I am setting up Moodle from MOODLE_URL ENV VAR:\n\n'
    printf '%s ...\n\n' "$MOODLE_URL"
    echo "Hang tight, this will take a while !"

    if [ ! -f "$MOODLE_PATH/.moodle-extracted" ]; then
      echo "Downloading MOODLE files ..."
      curl --silent --location "$MOODLE_URL" --output /tmp/moodle.tar.gz
      if [ -n "$MOODLE_SHA256" ]; then
        echo "Verifying MOODLE files checksum ..."
        if ! echo "$MOODLE_SHA256  /tmp/moodle.tar.gz" | sha256sum -c -; then
          echo "ERROR: MOODLE checksum verification failed!" >&2
          rm -fv /tmp/moodle.tar.gz
          exit 1
        fi
        echo "MOODLE checksum verified."
      else
        echo "WARNING: MOODLE_SHA256 is not set. Skipping checksum verification."
      fi

      echo "Extracting MOODLE files ..."
      tar -xzf /tmp/moodle.tar.gz --totals=USR1 --strip-components=1 -C "$MOODLE_PATH/"
      rm -fv /tmp/moodle.tar.gz
      touch "$MOODLE_PATH/.moodle-extracted"
      printf 'Done downloading and extracting MOODLE files ...\n\n'
    else
      echo "Moodle source tree already extracted ($MOODLE_PATH/.moodle-extracted); resuming bootstrap ..."
    fi

    if [ "$(id -u)" -eq 0 ]; then
      echo "Setting proper ownership on moodle root and data directories ..."
      chown -R www:www "$MOODLE_PATH" && chown -R www:www "$MOODLE_DATAROOT_PATH"
    fi

    if [ -f "$MOODLE_PATH/composer.json" ] && [ ! -f "$MOODLE_PATH/vendor/autoload.php" ]; then
      echo "Installing Moodle Composer dependencies (required for Moodle 5.1+) ..."
      composer install --no-dev --classmap-authoritative --no-interaction --working-dir="$MOODLE_PATH"
      echo "Done installing Moodle Composer dependencies ..."
    fi

    echo "Setting permissions on moodle and moodledata directories ..."
    find "$MOODLE_PATH" -type d -exec chmod 0755 {} +
    find "$MOODLE_DATAROOT_PATH" -type d -exec chmod 0750 {} +
    echo "Setting permissions on files in moodle and moodledata directories ..."
    find "$MOODLE_PATH" -type f -exec chmod 0644 {} +
    find "$MOODLE_DATAROOT_PATH" -type f -exec chmod 0640 {} +

    echo "Generating config.php file ..."
    if [ -n "${DB_SSL_MODE:-}" ]; then
      echo "Configuring encrypted database transport (DB_SSL_MODE=${DB_SSL_MODE}) in config.php ..."
      moodle_generate_tls_config_php "$MOODLE_PATH/config.php"
    else
      php83 -d max_input_vars=10000 \
        "$MOODLE_PATH/admin/cli/install.php" \
        --lang="$MOODLE_LANGUAGE" \
        --wwwroot="$SITE_URL" \
        --dataroot="$MOODLE_DATAROOT_PATH" \
        --dbtype="$DB_TYPE" \
        --dbhost="$DB_HOST" \
        --dbport="$DB_HOST_PORT" \
        --dbname="$DB_NAME" \
        --dbuser="$DB_USER" \
        --dbpass="$DB_PASS" \
        --prefix="$DB_PREFIX" \
        --fullname="$MOODLE_SITENAME" \
        --shortname="$MOODLE_SITENAME" \
        --summary="$MOODLE_SITESUMMARY" \
        --adminuser="$MOODLE_USERNAME" \
        --adminpass="$MOODLE_PASSWORD" \
        --adminemail="$MOODLE_EMAIL" \
        --non-interactive \
        --agree-license \
        --skip-database \
        --allow-unstable
    fi
    if [ ! -f "$MOODLE_PATH/config.php" ]; then
      echo "ERROR: Moodle config.php was not generated; verify DB_HOST, DB_USER, DB_PASS, and DB_SSL_MODE." >&2
      exit 1
    fi
    echo "Done generating config.php file ..."

    echo "Installing database ..."
    if ! php83 -d max_input_vars=10000 \
      "$MOODLE_PATH/admin/cli/install_database.php" \
      --lang="$MOODLE_LANGUAGE" \
      --fullname="$MOODLE_SITENAME" \
      --shortname="$MOODLE_SITENAME" \
      --summary="$MOODLE_SITESUMMARY" \
      --adminuser="$MOODLE_USERNAME" \
      --adminpass="$MOODLE_PASSWORD" \
      --adminemail="$MOODLE_EMAIL" \
      --agree-license; then
      echo "ERROR: Moodle install_database.php failed; removing incomplete config.php so next boot can retry cleanly." >&2
      rm -fv "$MOODLE_PATH/config.php"
      exit 1
    fi
    echo "Done installing database ..."

    echo "Adding read replica settings if needed ..."
    moodle_apply_read_replica_config "$MOODLE_PATH/config.php"

    echo "Setting ssl proxy setting ..."
    if [ "$SSLPROXY" = 'true' ]; then
      sed -i '/require_once/i $CFG->sslproxy = true;' "$MOODLE_PATH/config.php"
    fi

    echo "Setting no email ever if true ..."
    if [ "$NOEMAIL_EVER" = 'true' ]; then
      sed -i '/require_once/i $CFG->noemailever = true;' "$MOODLE_PATH/config.php"
    fi

    echo "Prevent executable paths to be set via Admin GUI ..."
    sed -i '/require_once/i $CFG->preventexecpath = true;' "$MOODLE_PATH/config.php"

    echo "Forcing clam av executable path in config.php file ..."
    sed -i '/require_once/i $CFG->forced_plugin_settings = array("antivirus_clamav" => array("pathtoclam" => "/usr/bin/clamscan"));' "$MOODLE_PATH/config.php"

    echo "Configuring other specific settings ..."
    MOODLE_PATH="$MOODLE_PATH" \
      SMTP_HOST="$SMTP_HOST" \
      SMTP_PORT="$SMTP_PORT" \
      SMTP_USER="$SMTP_USER" \
      SMTP_PASSWORD="$SMTP_PASSWORD" \
      SMTP_PROTOCOL="$SMTP_PROTOCOL" \
      MOODLE_MAIL_NOREPLY_ADDRESS="$MOODLE_MAIL_NOREPLY_ADDRESS" \
      MOODLE_MAIL_PREFIX="$MOODLE_MAIL_PREFIX" \
      php83 -d max_input_vars=10000 -r '
        define("CLI_SCRIPT", true);
        require(getenv("MOODLE_PATH") . "/config.php");
        $smtp_host = (string)getenv("SMTP_HOST");
        $smtp_port = (string)getenv("SMTP_PORT");
        $settings = [
          "pathtophp" => "/usr/bin/php83",
          "pathtodu" => "/usr/bin/du",
          "aspellpath" => "/usr/bin/aspell",
          "pathtodot" => "/usr/bin/dot",
          "pathtogs" => "/usr/bin/gs",
          "pathtopython" => "/usr/bin/python3",
          "enableblogs" => "0",
          "smtphosts" => ($smtp_host !== "" && $smtp_port !== "") ? ($smtp_host . ":" . $smtp_port) : $smtp_host,
          "smtpuser" => (string)getenv("SMTP_USER"),
          "smtppass" => (string)getenv("SMTP_PASSWORD"),
          "smtpsecure" => (string)getenv("SMTP_PROTOCOL"),
          "noreplyaddress" => (string)getenv("MOODLE_MAIL_NOREPLY_ADDRESS"),
          "emailsubjectprefix" => (string)getenv("MOODLE_MAIL_PREFIX"),
        ];
        foreach ($settings as $name => $value) {
          set_config($name, $value);
        }
      '

    cp "$MOODLE_PATH/config.php" "$MOODLE_PATH/config.php.bak"
    envsubst '$REDIS_LOCK_HOST_AND_PORT $REDIS_LOCK_AUTH_STRING $REDIS_SESSION_ID_HOST $REDIS_SESSION_ID_PORT $REDIS_SESSION_ID_AUTH_STRING' \
      < "${MOODLE_TEMPLATES_DIR}/config.php.template" > /tmp/config.php.rendered
    awk -v tmpl=/tmp/config.php.rendered '
      /require_once/ && !inserted {
        while ((getline line < tmpl) > 0) print line
        close(tmpl)
        inserted = 1
      }
      { print }
    ' "$MOODLE_PATH/config.php.bak" > "$MOODLE_PATH/config.php"
    rm -fv "$MOODLE_PATH/config.php.bak" /tmp/config.php.rendered
  fi

  # Avoid writing the config file
  echo "Protecting config.php file ..."
  chmod 0444 "$MOODLE_PATH/config.php"

  echo "Obtaining latest and initial clamav virus databases ..."
  if [ -x /usr/bin/freshclam ] && [ -f /etc/clamav/freshclam.conf ]; then
    /usr/bin/freshclam --config-file=/etc/clamav/freshclam.conf --datadir=/tmp/clamav || true
  fi
  echo "Done obtaining latest and initial clamav virus databases ..."

  # Fix publicpaths check to point to the internal container on port 8080
  PUBLICPATHS_DIR="$MOODLE_PATH/lib/classes/check/environment"
  if [ -d "$MOODLE_PATH/public/lib/classes/check/environment" ]; then
    PUBLICPATHS_DIR="$MOODLE_PATH/public/lib/classes/check/environment"
  fi
  if [ -d "$PUBLICPATHS_DIR" ] && [ ! -f "$PUBLICPATHS_DIR/publicpaths.modified" ]; then
    echo "Adjusting publicpaths.php check to internal container on port 8080 ..."
    if [ -f "$PUBLICPATHS_DIR/publicpaths.php" ]; then
      sed -i 's/\$CFG->wwwroot/"http:\/\/localhost:8080"/g' "$PUBLICPATHS_DIR/publicpaths.php"
    fi
    touch "$PUBLICPATHS_DIR/publicpaths.modified"
  fi

  # Precompile CSS cache for this pod
  echo "Precompiling boost's css theme ..."
  php83 -d max_input_vars=10000 "$MOODLE_PATH/admin/cli/build_theme_css.php" --themes=boost

  # Persist setup and declarative version state
  touch "$MOODLE_DATAROOT_PATH/.moodle-installed"
  moodle_write_version_state
  printf 'Done with setting up Moodle ...\n\n'
}
