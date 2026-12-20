# syntax=docker/dockerfile:1
#
# Scrambled WordPress: the official php:8.3-apache image with a per-build
# scrambled PHP dialect compiled into mod_php, plus WordPress core. At runtime
# the entrypoint either serves WordPress unscrambled (vanilla) or deep-copies +
# scrambles it and serves with the scrambled interpreter.
#
# Reuses the scrambled-php Rust scrambler and PHP transformer verbatim.

ARG PHP_BASE=php:8.3-apache-bookworm

# --------------------------------------------------------------------------
FROM rust:1.83-slim-bookworm AS rustc
WORKDIR /src
COPY scrambler/Cargo.toml ./
COPY scrambler/src ./src
RUN cargo build --release && cp target/release/php-scrambler /php-scrambler

# --------------------------------------------------------------------------
FROM ${PHP_BASE} AS vanilla
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        re2c bison gcc g++ make autoconf pkg-config file xz-utils \
        apache2-dev \
        libxml2-dev libsqlite3-dev libssl-dev zlib1g-dev \
        libcurl4-openssl-dev libonig-dev libreadline-dev \
        libargon2-dev libsodium-dev \
    ; \
    rm -rf /var/lib/apt/lists/*
RUN docker-php-source extract
WORKDIR /usr/src/php
# Full vanilla build with the official apache flags, plus the extensions
# WordPress needs (mysqli/pdo_mysql via the bundled mysqlnd, exif). Built
# statically into php/libphp so no ini wiring is required. Extensions are ABI
# compatible with the scrambled interpreter (only the lexer changes), so they
# need not be rebuilt after scrambling.
RUN set -eux; \
    eval "$(php -i | grep 'Configure Command =>' | sed 's/.*=> //') \
        --with-mysqli=mysqlnd --with-pdo-mysql=mysqlnd --enable-exif"; \
    make -j"$(nproc)"; \
    # Install the vanilla build (incl. mysqli) so the *.vanilla snapshots taken
    # below are WordPress-capable; otherwise SCRAMBLE_ON_START=false serves the
    # upstream libphp.so, which lacks mysqli, and WordPress refuses to run.
    make install-sapi install-cli; \
    php -m | grep -qx mysqli; \
    cp Zend/zend_language_scanner.l Zend/zend_language_scanner.l.orig

# --------------------------------------------------------------------------
FROM vanilla AS scrambled
ARG SCRAMBLE_FACTORS=keywords
ARG SCRAMBLE_SEED=
COPY --from=rustc /php-scrambler /usr/local/bin/php-scrambler
COPY transformer/transform.php /usr/local/bin/ee-transform.php

# Snapshot the vanilla CLI (for the transformer) and the vanilla apache module
# (for the "scrambling disabled" serving path) BEFORE recompiling.
RUN set -eux; \
    cp -p /usr/local/bin/php /usr/local/bin/php.vanilla; \
    MOD="$(ls /usr/lib/apache2/modules/libphp*.so | head -1)"; \
    cp -p "$MOD" "${MOD}.vanilla"

RUN set -eux; \
    cd /usr/src/php; \
    cp Zend/zend_language_scanner.l.orig Zend/zend_language_scanner.l; \
    mkdir -p /var/lib/encrypted-execution; \
    php-scrambler \
        --php-src /usr/src/php \
        --factors "${SCRAMBLE_FACTORS}" \
        ${SCRAMBLE_SEED:+--seed "${SCRAMBLE_SEED}"} \
        --out /var/lib/encrypted-execution/token-map.json; \
    re2c --no-generation-date --case-inverted -cbdFt Zend/zend_language_scanner_defs.h \
        -oZend/zend_language_scanner.c Zend/zend_language_scanner.l; \
    make -j"$(nproc)"; \
    # Targeted install targets only: install-pear would run the vanilla PEAR
    # installer under the freshly-scrambled php and fail (chicken-and-egg).
    make install-sapi install-cli install-programs install-build install-headers; \
    MOD="$(ls /usr/lib/apache2/modules/libphp*.so | grep -v '\.vanilla$' | head -1)"; \
    cp -p "$MOD" "${MOD}.scrambled"; \
    php --version

# --------------------------------------------------------------------------
FROM scrambled AS wordpress
# WordPress core, baked in (source of truth copied to /wordpress at runtime).
ENV WORDPRESS_VERSION=6.7.1
RUN set -eux; \
    curl -fsSL -o wp.tar.gz "https://wordpress.org/wordpress-${WORDPRESS_VERSION}.tar.gz"; \
    tar -xzf wp.tar.gz -C /usr/src/; \
    rm wp.tar.gz; \
    chown -R www-data:www-data /usr/src/wordpress

COPY wp-config-docker.php /usr/src/wordpress/wp-config-docker.php
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh; \
    a2enmod rewrite

# Secure by default: a plain `docker run` serves the scrambled dialect.
# Set SCRAMBLE_ON_START=false explicitly for an unprotected vanilla passthrough.
ENV SCRAMBLE_ON_START=true
WORKDIR /var/www/html
EXPOSE 80
ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["apache2-foreground"]
