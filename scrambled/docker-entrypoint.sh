#!/usr/bin/env bash
# Scrambled WordPress entrypoint.
#
#   SCRAMBLE_ON_START=false  -> load vanilla mod_php, serve /wordpress directly.
#   SCRAMBLE_ON_START=true   -> load scrambled mod_php, deep-copy /wordpress to
#                               /var/www/html, transform every .php into the
#                               build dialect, serve the copy. The mount is never
#                               modified.
set -Eeuo pipefail

SRC=/wordpress
DOCROOT=/var/www/html
DICT=/var/lib/encrypted-execution/token-map.json
VANILLA_PHP=/usr/local/bin/php.vanilla
TRANSFORMER=/usr/local/bin/ee-transform.php
MODDIR=/usr/lib/apache2/modules
LIVE_MOD="$(ls "$MODDIR"/libphp*.so 2>/dev/null | grep -vE '\.(vanilla|scrambled)$' | head -1 || true)"
if [[ "${1:-}" == apache2* ]] && { [ -z "$LIVE_MOD" ] || [ ! -f "${LIVE_MOD}.scrambled" ] || [ ! -f "${LIVE_MOD}.vanilla" ]; }; then
    echo "[scrambled-wp] FATAL: apache php module or its .scrambled/.vanilla snapshot not found in $MODDIR" >&2
    exit 1
fi

is_true() { case "${1:-}" in 1|true|TRUE|yes|on) return 0;; *) return 1;; esac; }

if [[ "${1:-}" == apache2* ]]; then
    # 1. Populate the mount with WordPress core on first boot.
    if [ ! -e "$SRC/wp-includes/version.php" ]; then
        echo "[scrambled-wp] populating $SRC from /usr/src/wordpress ..."
        mkdir -p "$SRC"
        cp -a /usr/src/wordpress/. "$SRC/"
        chown -R www-data:www-data "$SRC"
    fi

    # 2. wp-config.php from the docker template.
    if [ ! -e "$SRC/wp-config.php" ]; then
        echo "[scrambled-wp] generating wp-config.php"
        cp "$SRC/wp-config-docker.php" "$SRC/wp-config.php"
        chown www-data:www-data "$SRC/wp-config.php"
    fi
    # Random salts (inherited by apache -> getenv_docker) unless already set.
    for k in AUTH_KEY SECURE_AUTH_KEY LOGGED_IN_KEY NONCE_KEY \
             AUTH_SALT SECURE_AUTH_SALT LOGGED_IN_SALT NONCE_SALT; do
        v="WORDPRESS_$k"
        if [ -z "${!v:-}" ]; then
            export "$v=$(head -c 48 /dev/urandom | base64 | tr -d '\n=/+')"
        fi
    done

    # 3. Select interpreter + docroot for the mode.
    if is_true "${SCRAMBLE_ON_START:-true}"; then
        echo "[scrambled-wp] SCRAMBLE_ON_START=true: loading scrambled mod_php"
        cp -f "${LIVE_MOD}.scrambled" "$LIVE_MOD"
        echo "[scrambled-wp] deep-copying $SRC -> $DOCROOT"
        rm -rf "$DOCROOT"; mkdir -p "$DOCROOT"
        cp -a "$SRC/." "$DOCROOT/"
        echo "[scrambled-wp] transforming PHP into the build dialect ..."
        "$VANILLA_PHP" "$TRANSFORMER" --dir "$DOCROOT" "$DICT"
        chown -R www-data:www-data "$DOCROOT"
        # WORDPRESS_CONFIG_EXTRA (official-image feature) is eval()'d by
        # wp-config.php at request time, i.e. parsed by the SCRAMBLED
        # interpreter. It is operator-supplied configuration, so translate it
        # into the dialect here (Apache inherits the exported value).
        if [ -n "${WORDPRESS_CONFIG_EXTRA:-}" ]; then
            tmp_in="$(mktemp)"; tmp_out="$(mktemp)"
            printf '<?php\n%s' "$WORDPRESS_CONFIG_EXTRA" > "$tmp_in"
            "$VANILLA_PHP" "$TRANSFORMER" "$tmp_in" "$tmp_out" "$DICT" >/dev/null
            WORDPRESS_CONFIG_EXTRA="$(tail -c +7 "$tmp_out")"
            export WORDPRESS_CONFIG_EXTRA
            rm -f "$tmp_in" "$tmp_out"
            echo "[scrambled-wp] WORDPRESS_CONFIG_EXTRA translated into the build dialect"
        fi
        echo "[scrambled-wp] scrambled docroot ready"
    else
        echo "[scrambled-wp] SCRAMBLE_ON_START=false: loading vanilla mod_php"
        echo "[scrambled-wp] WARNING: serving UNPROTECTED vanilla PHP (injected code will run)" >&2
        cp -f "${LIVE_MOD}.vanilla" "$LIVE_MOD"
        rm -rf "$DOCROOT"; ln -sfT "$SRC" "$DOCROOT"
    fi
fi

exec "$@"
