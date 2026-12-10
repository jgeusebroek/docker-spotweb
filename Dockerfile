# syntax=docker/dockerfile:1

FROM --platform=$BUILDPLATFORM ubuntu:26.04 AS source

ARG SPOTWEB_REF=develop

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates \
        git \
    && rm -rf /var/lib/apt/lists/*

# Keep Git and its dependencies out of the runtime image.
RUN git clone --no-checkout --depth 1 --single-branch \
        --branch "$SPOTWEB_REF" https://github.com/spotweb/spotweb.git /src/spotweb \
    && git -C /src/spotweb config core.symlinks false \
    && git -C /src/spotweb checkout \
    && rm -rf /src/spotweb/.git \
    && chmod -R 775 /src/spotweb

FROM ubuntu:26.04 AS runtime

LABEL org.opencontainers.image.authors="Jeroen Geusebroek <me@jeroengeusebroek.nl>" \
      org.opencontainers.image.title="Spotweb" \
      org.opencontainers.image.description="Spotweb with Apache and PHP on Ubuntu 26.04"

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        apache2 \
        ca-certificates \
        cron \
        jq \
        libapache2-mod-php8.5 \
        locales \
        patch \
        php8.5-cli \
        php8.5-curl \
        php8.5-gd \
        php8.5-gmp \
        php8.5-intl \
        php8.5-mbstring \
        php8.5-mysql \
        php8.5-pgsql \
        php8.5-xml \
        php8.5-xmlrpc \
        php8.5-zip \
        tzdata \
        wget \
    && a2enmod headers rewrite expires deflate \
    && locale-gen --no-purge nl_NL.UTF-8 en_US.UTF-8 \
    && mkdir -p /config \
    && rm -rf /var/lib/apt/lists/* /var/www/html

COPY --from=source --chown=www-data:www-data /src/spotweb/ /var/www/spotweb/
COPY --chmod=755 entrypoint.sh /entrypoint.sh
COPY files/000-default.conf /etc/apache2/sites-enabled/000-default.conf

RUN --mount=type=bind,source=files/001-htaccess.conf,target=/tmp/001-htaccess.conf \
    cat /tmp/001-htaccess.conf >> /var/www/spotweb/.htaccess

VOLUME ["/config"]

EXPOSE 80

ENTRYPOINT ["/entrypoint.sh"]
