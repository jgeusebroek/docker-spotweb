#!/bin/bash
set -eo pipefail

# Use the default identity when overrides are removed. Apache and cron
# both use www-data, so changing this account keeps their permissions aligned.
PUID=${PUID:-33}
PGID=${PGID:-33}

for variable in PUID PGID; do
    value=${!variable}
    if [[ -n $value && ! $value =~ ^[0-9]+$ ]]; then
        echo "ERROR: $variable must be a numeric UID/GID." >&2
        exit 1
    fi
done

if [[ -n ${PGID:-} && ${PGID} != "$(id -g www-data)" ]]; then
    groupmod -o -g "$PGID" www-data
fi

if [[ -n ${PUID:-} && ${PUID} != "$(id -u www-data)" ]]; then
    usermod -o -u "$PUID" www-data
fi

mkdir -p /config

# Also restore ownership when switching back to the default UID/GID.
# Include existing cache entries and files from earlier container versions.
chown -R www-data:www-data /var/www/spotweb /config

if [[ ! -e /config/ownsettings.php && -f /var/www/spotweb/ownsettings.php ]]; then
    cp /var/www/spotweb/ownsettings.php /config/ownsettings.php
fi
touch /config/ownsettings.php
chown www-data:www-data /config/ownsettings.php
ln -sfn /config/ownsettings.php /var/www/spotweb/ownsettings.php

# Persist Spotweb's on-disk cache in /config/cache unless /var/www/spotweb/cache is mounted separately.
if mountpoint -q /var/www/spotweb/cache 2>/dev/null; then
    chown www-data:www-data /var/www/spotweb/cache
else
    mkdir -p /config/cache
    chown www-data:www-data /config/cache
    if [[ -d /var/www/spotweb/cache && ! -L /var/www/spotweb/cache ]]; then
        cp -a /var/www/spotweb/cache/. /config/cache/
        rm -rf /var/www/spotweb/cache
    fi
    ln -sfn /config/cache /var/www/spotweb/cache
fi

## Create database configuration if all required environment variables are set.
if [[ -n ${SPOTWEB_DB_TYPE:-} && -n ${SPOTWEB_DB_HOST:-} && -n ${SPOTWEB_DB_NAME:-} && -n ${SPOTWEB_DB_USER:-} ]]; then
    echo "Creating database configuration"
    # PHP escapes values, including quotes and backslashes in passwords.
    (umask 077
    php > /config/dbsettings.inc.php <<'PHP'
<?php
$dbsettings = [];
foreach (['engine' => 'TYPE', 'host' => 'HOST', 'dbname' => 'NAME',
          'user' => 'USER', 'pass' => 'PASS', 'port' => 'PORT'] as $key => $suffix) {
    $value = getenv('SPOTWEB_DB_' . $suffix);
    if ($value !== false && ($value !== '' || $key === 'pass')) {
        $dbsettings[$key] = $value;
    }
}
echo "<?php\n\$dbsettings = ", var_export($dbsettings, true), ";\n";
PHP
    )
elif [[ -n ${SPOTWEB_DB_PORT:-} && -f /config/dbsettings.inc.php ]]; then
    # Also support a port override with a user-supplied configuration.
    php >> /config/dbsettings.inc.php <<'PHP'
<?php
$contents = file_get_contents('/config/dbsettings.inc.php');
if (str_ends_with(rtrim($contents), '?>')) {
    echo "\n<?php";
}
echo "\n\$dbsettings['port'] = ", var_export(getenv('SPOTWEB_DB_PORT'), true), ";\n";
PHP
fi

# Link the database configuration into the Spotweb directory if it exists, and set permissions.
if [[ -f /config/dbsettings.inc.php ]]; then
    chown www-data:www-data /config/dbsettings.inc.php
    chmod 640 /config/dbsettings.inc.php
    ln -sfn /config/dbsettings.inc.php /var/www/spotweb/dbsettings.inc.php
else
    echo "WARNING: No database configuration found. Configure Spotweb through the installer." >&2
fi

# Set timezone for PHP and Apache. The default is Europe/Amsterdam, but it can be overridden by the TZ environment variable.
export TZ=${TZ:-Europe/Amsterdam}
if [[ ! -f /usr/share/zoneinfo/$TZ || $TZ == *..* || $TZ == /* ]]; then
    echo "ERROR: Invalid time zone: $TZ" >&2
    exit 1
fi

echo "Setting time zone to $TZ"
ln -snf "/usr/share/zoneinfo/$TZ" /etc/localtime

# The host may mount /etc/timezone read-only.
if [[ -w /etc/timezone ]]; then
    printf '%s\n' "$TZ" > /etc/timezone
fi

for conf_dir in /etc/php/8.*/*/conf.d; do
    printf 'date.timezone = "%s"\n' "$TZ" > "$conf_dir/99-spotweb.ini"
done

# Set the web server port. The default is 80, but it can be overridden by the WEBSERVER_PORT environment variable.
export WEBSERVER_PORT=${WEBSERVER_PORT:-80}

# Validate the number before using it in Apache's configuration.
if [[ ! $WEBSERVER_PORT =~ ^[0-9]{1,5}$ ]]; then
    echo "ERROR: WEBSERVER_PORT must be a number between 1 and 65535." >&2
    exit 1
fi
WEBSERVER_PORT=$((10#$WEBSERVER_PORT))
if (( WEBSERVER_PORT < 1 || WEBSERVER_PORT > 65535 )); then
    echo "ERROR: WEBSERVER_PORT must be between 1 and 65535." >&2
    exit 1
fi

printf 'Listen %s\n' "$WEBSERVER_PORT" > /etc/apache2/ports.conf

# Apply optional user-supplied patches from /patches/*.patch before running upgrades or starting Apache.
shopt -s nullglob
patch_files=(/patches/*.patch)
shopt -u nullglob
if (( ${#patch_files[@]} > 0 )); then
    for patch_file in "${patch_files[@]}"; do
        patch_name=$(basename "$patch_file")
        stage_dir=$(mktemp -d)
        chmod 755 "$stage_dir"
        mkdir -p "$stage_dir/rev" "$stage_dir/fwd"
        tar -C /var/www/spotweb --exclude='./cache' --exclude='./ownsettings.php' --exclude='./dbsettings.inc.php' -cf - . | tar -C "$stage_dir/rev" -xf -
        cp -a "$stage_dir/rev/." "$stage_dir/fwd/"
        chown -R www-data:www-data "$stage_dir/rev" "$stage_dir/fwd"
        php -r '
            $raw = str_replace("\r\n", "\n", (string) file_get_contents($argv[1]));
            if (preg_match("/^diff --git /m", $raw)) {
                $parts = preg_split("/(?=^diff --git )/m", $raw, -1, PREG_SPLIT_NO_EMPTY);
                $diffs = [];
                foreach ($parts as $p) {
                    if (str_starts_with($p, "diff --git ")) {
                        $diffs[] = preg_replace("/\n(?:-- \n|\n*From [0-9a-f]{40} )[\s\S]*\z/", "\n", $p);
                    }
                }
            } else {
                $parts = preg_split("/(?=^--- [^\n]+\n\+\+\+ )/m", $raw, -1, PREG_SPLIT_NO_EMPTY);
                $diffs = [];
                foreach ($parts as $p) {
                    if (str_starts_with($p, "--- ")) {
                        $diffs[] = $p;
                    }
                }
            }
            file_put_contents($argv[2], $raw);
            file_put_contents($argv[3], $diffs ? implode("", array_reverse($diffs)) : $raw);
        ' -- "$patch_file" "$stage_dir/forward.patch" "$stage_dir/reversed.patch"

        if [[ -s "$stage_dir/reversed.patch" ]] && runuser -u www-data -- patch -d "$stage_dir/rev" -p1 -R -s -f -r /dev/null --no-backup-if-mismatch < "$stage_dir/reversed.patch" >/dev/null 2>&1; then
            echo "Patch $patch_name: already applied"
        elif [[ -s "$stage_dir/forward.patch" ]] && runuser -u www-data -- patch -d "$stage_dir/fwd" -p1 -s -f -r /dev/null --no-backup-if-mismatch < "$stage_dir/forward.patch" >/dev/null 2>&1; then
            runuser -u www-data -- patch -d /var/www/spotweb -p1 -s -f -r /dev/null --no-backup-if-mismatch < "$stage_dir/forward.patch"
            echo "Patch $patch_name: applied"
        else
            echo "WARNING: Patch $patch_name does not apply cleanly to this Spotweb version, skipping." >&2
        fi
        rm -rf "$stage_dir"
    done
fi

# Run
if [[ -f /config/dbsettings.inc.php ]]; then
    echo "Running database upgrade"
    if ! php /var/www/spotweb/bin/upgrade-db.php; then
        # A new database may still need the web installer; keep it accessible.
        echo "WARNING: Database upgrade failed; check the output above and the database configuration." >&2
    fi
fi

# Discard access logs by default, including Apache's global fallback log.
access_log=/dev/null
if [[ ${APACHE_ACCESS_LOG:-false} == true ]]; then
    access_log=/proc/self/fd/1
fi
ln -sf "$access_log" /var/log/apache2/access.log
ln -sf "$access_log" /var/log/apache2/other_vhosts_access.log
ln -sf /proc/self/fd/2 /var/log/apache2/error.log
rm -f /run/apache2/apache2.pid

source /etc/apache2/envvars
mkdir -p "$APACHE_RUN_DIR" "$APACHE_LOCK_DIR"
apache2 -t

# Configure cron jobs for Spotweb. The cron jobs are run as the www-data user, but the crontab is installed by root to avoid permission issues.

# Install only our own root crontab; do not overwrite /etc/crontab.
# Redirection is performed by root before su drops privileges.
cron_output=/dev/null
cron_errors=/dev/null
if [[ ${SPOTWEB_CRON_LOG:-false} == true ]]; then
    cron_output=/proc/1/fd/1
    cron_errors=/proc/1/fd/2
fi
{
    printf 'SHELL=/bin/sh\nPATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n'
    if [[ -n ${SPOTWEB_CRON_RETRIEVE:-} ]]; then
        printf '%s su -l www-data -s /usr/bin/php /var/www/spotweb/retrieve.php >%s 2>%s\n' "$SPOTWEB_CRON_RETRIEVE" "$cron_output" "$cron_errors"
    fi
    if [[ -n ${SPOTWEB_CRON_CACHE_CHECK:-} ]]; then
        printf '%s su -l www-data -s /usr/bin/php /var/www/spotweb/bin/check-cache.php >%s 2>%s\n' "$SPOTWEB_CRON_CACHE_CHECK" "$cron_output" "$cron_errors"
    fi
} | crontab -

# Start cron if any of the Spotweb cron jobs are configured.
if [[ -n ${SPOTWEB_CRON_RETRIEVE:-} || -n ${SPOTWEB_CRON_CACHE_CHECK:-} ]]; then
    /usr/sbin/cron
fi

# Start Apache in the foreground, as required by Docker.
exec /usr/sbin/apache2 -D FOREGROUND
