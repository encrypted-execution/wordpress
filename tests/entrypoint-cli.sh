#!/usr/bin/env bash
# Startup consistency and config-extra secrecy. Runs in CI on the exact image:
#   tests/entrypoint-cli.sh IMAGE
# No WP-CLI and no database are needed: the PHP fixture stops wp-config.php just
# before wp-settings.php, after all Docker environment/config-extra processing.
set -Eeuo pipefail
IMAGE=${1:?image}
HERE=$(cd "$(dirname "$0")" && pwd)
P="ee-wp-entrypoint-$$-$RANDOM"
TMP=$(mktemp -d)
PASS=0

cleanup() {
    docker rm -f "$P-inline" "$P-file" "$P-root-check" >/dev/null 2>&1 || true
    docker volume rm "$P-inline-vol" "$P-file-vol" "$P-root-vol" >/dev/null 2>&1 || true
    rm -rf "$TMP"
}
trap cleanup EXIT
pass() { echo "PASS  $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL  $1" >&2; exit 1; }

# The entrypoint's root requirement must be explicit for direct non-root starts.
if docker run --rm --name "$P-root-check" --user www-data \
    --mount "type=volume,source=$P-root-vol,destination=/var/www/html" \
    "$IMAGE" php /var/www/scrambled/wp-load.php >"$TMP/root.out" 2>"$TMP/root.err"; then
    fail "non-root fresh-volume startup unexpectedly succeeded"
fi
grep -q 'entrypoint must run as root' "$TMP/root.err" || { cat "$TMP/root.err" >&2; fail "non-root startup did not report the root requirement"; }
pass "fresh non-root startup fails explicitly before transforming/serving"

run_case() { # inline|file
    local kind=$1 name="$P-$1" vol="$P-$1-vol" secret="ee-$1-secret-$RANDOM"
    local expect="{\"mode\":\"$secret\",\"conditional\":\"if-ok\"}" out root_out www_out
    local -a config=()
    if [ "$kind" = inline ]; then
        config=(-e "WORDPRESS_CONFIG_EXTRA=if (!defined('EE_CONFIG_CHECK_IF')) { define('EE_CONFIG_CHECK_IF', 'if-ok'); } define('EE_CONFIG_CHECK', '$secret');")
    else
        printf "if (!defined('EE_CONFIG_CHECK_IF')) { define('EE_CONFIG_CHECK_IF', 'if-ok'); } define('EE_CONFIG_CHECK', '%s');\n" "$secret" > "$TMP/config-extra"
        chmod 0600 "$TMP/config-extra"
        config=(-e WORDPRESS_CONFIG_EXTRA_FILE=/run/secrets/wordpress-config-extra
                --mount "type=bind,source=$TMP/config-extra,target=/run/secrets/wordpress-config-extra,readonly")
    fi
    local -a mounts=(
        --mount "type=volume,source=$vol,destination=/var/www/html"
        --mount "type=bind,source=$HERE/entrypoint-config-check.php,target=/var/www/html/ee-entrypoint-check.php,readonly"
    )

    # Fresh-volume NON-APACHE startup must install/populate WordPress, then
    # transform it and translate both forms of config before running scrambled php.
    out=$(docker run --rm --name "$name-fresh" \
        -e WORDPRESS_DB_HOST=db -e WORDPRESS_DB_USER=wordpress \
        -e WORDPRESS_DB_PASSWORD=wordpress -e WORDPRESS_DB_NAME=wordpress \
        "${config[@]}" "${mounts[@]}" "$IMAGE" \
        php /var/www/scrambled/ee-entrypoint-check.php 2>"$TMP/$kind-fresh.log")
    [ "$out" = "$expect" ] || { cat "$TMP/$kind-fresh.log" >&2; fail "fresh $kind non-Apache result '$out' != '$expect'"; }
    pass "fresh volume: docker run IMAGE php installs, transforms and executes $kind config-extra as root"

    # Reuse that populated volume under Apache. Later docker exec processes do
    # NOT inherit entrypoint exports, so these are the persistence regression tests.
    docker run -d --name "$name" \
        -e WORDPRESS_DB_HOST=db -e WORDPRESS_DB_USER=wordpress \
        -e WORDPRESS_DB_PASSWORD=wordpress -e WORDPRESS_DB_NAME=wordpress \
        "${config[@]}" "${mounts[@]}" "$IMAGE" >/dev/null
    local i running
    for i in $(seq 1 180); do
        running=$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null || true)
        [ "$running" = false ] && { docker logs "$name" >&2; fail "existing-volume $kind container exited"; }
        if docker exec "$name" test -s /var/lib/encrypted-execution-wordpress/config-extra.php >/dev/null 2>&1; then
            break
        fi
        [ "$i" = 180 ] && { docker logs "$name" >&2; fail "existing-volume $kind startup timed out"; }
        sleep 1
    done
    root_out=$(docker exec "$name" php /var/www/scrambled/ee-entrypoint-check.php)
    www_out=$(docker exec --user www-data "$name" php /var/www/scrambled/ee-entrypoint-check.php)
    [ "$root_out" = "$expect" ] || fail "existing $kind root docker exec result '$root_out'"
    [ "$www_out" = "$expect" ] || fail "existing $kind www-data docker exec result '$www_out'"
    pass "existing volume: $kind config-extra survives docker exec as root and www-data"

    [ "$(docker exec "$name" stat -c '%U:%G:%a' /var/lib/encrypted-execution-wordpress)" = root:www-data:750 ] \
        || fail "$kind translated config parent is not root:www-data 0750"
    [ "$(docker exec "$name" stat -c '%U:%G:%a' /var/lib/encrypted-execution-wordpress/config-extra.php)" = root:www-data:640 ] \
        || fail "$kind translated config is not root:www-data 0640"
    docker exec --user www-data "$name" cat /var/lib/encrypted-execution-wordpress/config-extra.php >/dev/null
    docker exec --user nobody "$name" sh -c \
        '! test -x /var/lib/encrypted-execution-wordpress && ! test -r /var/lib/encrypted-execution-wordpress/config-extra.php' \
        || fail "$kind translated config is accessible to nobody"
    pass "$kind translated config is PHP-readable, exact 0750/0640, and not accessible to other users"

    # These checks guard the mandatory security invariants independently of the
    # larger tests/test.sh suite (exec has no entrypoint chance to repair them).
    [ "$(docker exec "$name" readlink /var/www/scrambled/wp-content/uploads)" = /var/www/html/wp-content/uploads ] \
        || fail "$kind mandatory uploads exclusion is missing"
    [ "$(docker exec "$name" readlink /var/www/scrambled/wp-content/cache)" = /var/www/html/wp-content/cache ] \
        || fail "$kind default cache exclusion is missing"
    local bad
    bad=$(docker exec "$name" sh -c "find -P /var/www/scrambled ! -type l \
        \( ! -user root -o ! -group root -o \( -type d ! -perm 0755 \) -o \
        \( -type f -perm /0111 ! -perm 0755 \) -o \( -type f ! -perm /0111 ! -perm 0644 \) \) -print -quit")
    [ -z "$bad" ] || fail "$kind served tree hardening regression: $bad"
    pass "$kind fresh/existing startup preserves mandatory links and root:root 0755/0644 served hardening"

    docker logs "$name" >"$TMP/$kind.log" 2>&1
    ! grep -Fq "$secret" "$TMP/$kind-fresh.log" "$TMP/$kind.log" || fail "$kind config secret appeared in startup logs"
    pass "$kind config secret is not emitted in startup logs"
}

run_case inline
run_case file

echo "RESULT: $PASS entrypoint/security checks passed"
