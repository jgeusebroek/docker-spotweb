[![](https://img.shields.io/docker/pulls/jgeusebroek/spotweb.svg)](https://hub.docker.com/r/jgeusebroek/spotweb/) [![Docker build](https://github.com/jgeusebroek/docker-spotweb/actions/workflows/docker.yml/badge.svg)](https://github.com/jgeusebroek/docker-spotweb/actions/workflows/docker.yml)

# Docker Spotweb image

An image running [Ubuntu/26.04](https://hub.docker.com/_/ubuntu/) Linux and [Spotweb](https://github.com/spotweb/spotweb).

## Requirements

You need a seperate MySQL / MariaDB server. This can of course be a (linked) docker container but also a dedicated database server.

If you would like to use docker-compose, a short guide can be found [below](#docker-compose). Thanks to [Daniel Jongepier](https://github.com/djongepier).

## Usage

### Initial Installation

First create a database on your database server, and make sure the container has access to the database, then run a temporary container.

	docker run -it --rm -p 80:80 \
		-e TZ='Europe/Amsterdam' \
		jgeusebroek/spotweb

Please NOTE that there is no database configuration here, this will enable the install process.

The run the Spotweb installer using the web interface: 'http://yourhost/install.php'.
This will create the necessary database tables and users. Ignore the warning when it tries to save the configuration.

When you are done, exit the container (CTRL/CMD-c) and configure the permanent running container.

### Permanent installation

	docker run --restart=always -d -p 80:80 \
		--hostname=spotweb \
		--name=spotweb \
		-v <hostdir_where_config_will_persistently_be_stored>:/config \
		-e 'TZ=Europe/Amsterdam' \
		-e 'SPOTWEB_DB_TYPE=pdo_mysql' \
		-e 'SPOTWEB_DB_HOST=<database_server_hostname>' \
		-e 'SPOTWEB_DB_PORT=<database_port>' \
		-e 'SPOTWEB_DB_NAME=spotweb' \
		-e 'SPOTWEB_DB_USER=spotweb' \
		-e 'SPOTWEB_DB_PASS=spotweb' \
		jgeusebroek/spotweb

Mounting `/config` persists `ownsettings.php`, `dbsettings.inc.php`, and Spotweb's on-disk file cache (`/config/cache`, linked to `/var/www/spotweb/cache` unless `/var/www/spotweb/cache` is mounted separately) so cached images, NZBs, and metadata files stay in sync with the `cache` database table across container updates.
The database port is also optional. If omitted it will use the standard port for MySQL / PostgreSQL.

Set `PUID` and `PGID` (for example, `-e PUID=1000 -e PGID=1000`) to match the host user and group that should own Spotweb's files. Apache and internal cron jobs use this identity. At every startup, existing files under `/config` and `/var/www/spotweb`, including the cache, are assigned to this user and group. Omitted or empty values use the image's default UID/GID (`33:33`), so removing the variables also restores ownership of existing files to these defaults.

Set `SPOTWEB_SKIP_CHOWN=true` (for example, `-e SPOTWEB_SKIP_CHOWN=true`) to skip this recursive ownership change and speed up startup with a large cache. It defaults to `false`, so recursive `chown` remains enabled. When skipping it, ensure existing files already have the correct ownership and permissions for the configured `PUID` and `PGID`. Disable this option when changing or removing `PUID` or `PGID` to apply the new ownership. Individual ownership changes for configuration files and the cache directory still run.

You should now be able to reach the spotweb interface on port 80.

### Automatic retrieval of new spots
To enable automatic retrieval, you need to setup a cronjob on either the docker host or within the container.
#### Automatic retrieval of new spots on the docker host
To enable automatic retrieval, you need to setup a cronjob on the docker host.

	*/15 * * * * docker exec spotweb su -l www-data -s /usr/bin/php /var/www/spotweb/retrieve.php >/dev/null 2>&1

This example will retrieve new spots every 15 minutes.
#### Automatic retrieval of new spots from within the container
To enable automatic retrieval from within the container, use the `SPOTWEB_CRON_RETRIEVE` variable to specify the cron timing for retrieval. For example as additional parameter to the `docker run` command:

    -e 'SPOTWEB_CRON_RETRIEVE=*/15 * * * *'

### Updates

The container will try to auto-update the database when a newer container is released and installed.

Database upgrades run when a database configuration is available. If an upgrade fails, the error is logged and the web interface remains available for setup or troubleshooting. View Apache errors and database upgrade output with `docker logs <container>`.

HTTP access logging is disabled by default; requests are discarded rather than written to log files. Set `APACHE_ACCESS_LOG=true` to include access logs in `docker logs`, for example with `-e APACHE_ACCESS_LOG=true` in `docker run`.

Apache runs in the foreground as the main container process. Internal cron jobs run in the background when enabled. Their output, including errors, is discarded by default. Set `SPOTWEB_CRON_LOG=true` to send scheduled job output and errors to `docker logs`. This setting does not affect whether the jobs run.

### Docker compose

An example `docker-compose.yml` is included. Create your base directory and edit the environment variables to suit your needs. After the initial run (`docker-compose up -d`) you will need to remove the `<base_dir>/spotweb/dbsettings.inc.php` because otherwise the install process won't proceed. Don't worry, your settings won't be lost.

After you deleted the file, point your browser to your install (ie. [http://localhost:81/install.php](http://localhost:81/install.php)) and follow the installation procedure.

It might give you an error saying it can't write the settings to file. You can ignore this.

When this all is finished, restart spotweb using `docker-compose restart`. You should now have a working spotweb installation. (please note the `<base_dir>/spotweb/dbsettings.inc.php` file will be automatically recreated during the restart). 

### Environment variables
| Variable | Function |
| --- | --- |
| `TZ` | Timezone for PHP and internal cron jobs. Defaults to `Europe/Amsterdam`. |
| `PUID` | Numeric UID for the `www-data` user. Defaults to `33`. |
| `PGID` | Numeric GID for the `www-data` group. Defaults to `33`. |
| `SPOTWEB_SKIP_CHOWN` | Set to `true` to skip recursive ownership changes at startup. Defaults to `false`. Existing files must already have the correct ownership and permissions. |
| `SPOTWEB_DB_TYPE` | Database type. Use `pdo_mysql` for MySQL. |
| `SPOTWEB_DB_HOST` | The database hostname / IP. |
| `SPOTWEB_DB_PORT` | The database port. Optional. |
| `SPOTWEB_DB_NAME` | The database used for spotweb. |
| `SPOTWEB_DB_USER` | The database server username. |
| `SPOTWEB_DB_PASS` | The database server password. |
| `SPOTWEB_CRON_RETRIEVE` | Cron schedule for article retrieval. E.g. `*/15 * * * *` for every fifteen minutes.|
| `SPOTWEB_CRON_CACHE_CHECK` | Cron schedule for article cache sanity check. E.g. `10 */1 * * *` for 10 minutes after every hour. |
| `SPOTWEB_CRON_LOG` | Set to `true` to send cron job output and errors to Docker. Defaults to `false`. |
| `WEBSERVER_PORT` | Change the webserver port (for when you can't use port mapping with host network for example)|
| `APACHE_ACCESS_LOG` | Set to `true` to send HTTP access logs to Docker. Defaults to `false`. Apache errors remain logged. |

## License

MIT / BSD

## Author Information

[Jeroen Geusebroek](https://jeroengeusebroek.nl/)
